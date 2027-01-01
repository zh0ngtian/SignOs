import IDeviceSwift
import Network
import UIKit

@MainActor
final class DirectInstallation: ObservableObject {
    static let shared = DirectInstallation()
    @Published private(set) var waiting: UUID?
    @Published private(set) var status = ""
    @Published var remind = false
    @Published private(set) var installing = false
    @Published private(set) var installedApplications = DeviceInstallationSnapshot()
    var locked = false
    private var callback: HotspotLink.Callback?
    private var installationQuery = UUID()
    private var monitor = NWPathMonitor()
    private var scheme: String {
        Bundle.main.bundleIdentifier?.hasPrefix("com.signos.personal.") == true ? "signospersonal" : "signos"
    }

    private init() {
        // A previous process may have been killed during USB transfer.
        try? FileManager.default.removeItem(at: MacPairingRequest.directory)
        monitor.start(queue: DispatchQueue(label: "SignOs.personal.network"))
    }

    private var pairingFromMac = false
    private var pairingRevision = UUID()

    func handle(_ url: URL) -> Bool {
        if let request = MacPairingRequest(url) {
            Task { await pairFromMac(request) }
            return true
        }
        guard let waiting, url.host?.lowercased() == "hotspot", url.scheme?.lowercased() == scheme,
            let parsed = HotspotLink.callback(url, token: waiting, scheme: scheme)
        else { return false }
        if callback == nil { callback = parsed }
        return true
    }

    func shortcut(_ action: HotspotLink.Action) async throws {
        let token = UUID()
        guard !locked, waiting == nil, UIApplication.shared.applicationState == .active,
            let link = HotspotLink.url(action, token: token, scheme: scheme)
        else {
            throw PersonalFailure("请解锁并在前台操作连接助手")
        }
        guard UIApplication.shared.canOpenURL(HotspotLink.appSchemeURL) else {
            throw PersonalFailure("未检测到“快捷指令”App，请先从 App Store 安装“快捷指令”后再重试。")
        }
        waiting = token
        defer {
            waiting = nil
            callback = nil
        }
        guard await UIApplication.shared.open(link) else { throw PersonalFailure("无法打开快捷指令 App") }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(120))
        while callback == nil || locked || UIApplication.shared.applicationState != .active, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard let callback else {
            throw PersonalFailure("未收到连接助手的运行结果。请确认快捷指令已安装且名称为“\(HotspotLink.name)”，然后重试。")
        }
        try callback.checkSuccess()
        guard !locked, UIApplication.shared.applicationState == .active else {
            throw PersonalFailure("已收到连接助手结果。请返回 SignOs 并解锁后重试。")
        }
        remind = action != .off && UserDefaults.standard.object(forKey: "personal.reminder") as? Bool != false
    }

    private func addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var result: [String] = []
        var cursor = list
        while let item = cursor?.pointee {
            cursor = item.ifa_next
            let name = String(cString: item.ifa_name)
            guard name == "en0" || name.hasPrefix("bridge"),
                let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET,
                item.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard
                getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST)
                    == 0
            else { continue }
            result.insert(String(cString: buf), at: name == "en0" ? 0 : result.count)
        }
        return result
    }

    static func pair() throws -> Data {
        if let data = try PersonalKeychain.read("lockdown") { return data }
        let url = URL(fileURLWithPath: HeartbeatManager.pairingFile())
        guard let data = try? Data(contentsOf: url) else { throw PersonalFailure("请先导入电脑生成的 Lockdown 配对文件") }
        return data
    }

    @Published private(set) var hasImportedPair = (try? PersonalKeychain.read("lockdown")) != nil

    func removePair() throws {
        try PersonalKeychain.write(nil, "lockdown")
        pairingRevision = UUID()
        hasImportedPair = false
        installationQuery = UUID()
        installedApplications = .init()
    }

    func importPairCopy(_ url: URL) async throws {
        let bytes = try await Task.detached(priority: .userInitiated) {
            try LockdownImport.readPickerCopy(url)
        }.value
        // Use the same parser as a real connection, without opening a session.
        _ = try await PersonalBridge.request("validatePair", ["pair": bytes.base64EncodedString()])
        try savePair(bytes)
        status = "已导入，请测试直连"
    }

    private func savePair(_ bytes: Data) throws {
        try PersonalKeychain.write(bytes, "lockdown")
        pairingRevision = UUID()
        hasImportedPair = true
        installationQuery = UUID()
        installedApplications = .init()
    }

    private func pairFromMac(_ request: MacPairingRequest) async {
        guard !pairingFromMac else {
            try? request.respond("busy")
            return
        }
        pairingFromMac = true
        var result = "busy"
        defer {
            pairingFromMac = false
            try? request.respond(result)
        }
        let revision = pairingRevision
        func available() -> Bool {
            !locked && UIApplication.shared.applicationState == .active && revision == pairingRevision
                && !installing && waiting == nil && !PersonalSigning.shared.busy
                && AutoSignManager.shared.currentJob == nil
        }
        for _ in 0..<180 {
            if available() { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard available() else { return }
        guard !addresses().isEmpty else {
            result = "network"
            return
        }
        do {
            result = "transfer"
            status = "正在接收 Mac 配对…"
            let bytes = try await request.receive()
            result = "busy"
            guard available() else {
                status = "配对已中断，请解锁并在 Mac 上重试"
                return
            }
            result = "verify"
            status = "正在验证 Mac 配对…"
            _ = try await probe(pair: bytes.base64EncodedString(), hosts: addresses())
            guard available() else {
                result = "busy"
                status = "配对状态已变化，请在 Mac 上重试"
                return
            }
            result = "keychain"
            try savePair(bytes)
            result = "ok"
            status = "Mac 配对完成，直连测试通过"
        } catch {
            status = "Mac 配对失败。\(error.localizedDescription)"
        }
    }

    struct Connection {
        let host: String
        let udid: String

        @MainActor func send(_ op: String, bundle: String? = nil, fields: [String: String] = [:],
                             bundles: [String]? = nil) async throws -> PersonalReply {
            guard DirectInstallation.shared.addresses().contains(host) else { throw PersonalFailure("网络已变化，请重试") }
            var request = fields
            request["pair"] = try DirectInstallation.pair().base64EncodedString()
            request["host"] = host
            if let bundle { request["bundle"] = bundle }
            request["device"] = udid
            return try await PersonalBridge.request(op, request, bundles: bundles)
        }
    }

    func refreshInstalledApplications(for identifiers: Set<String>) async {
        guard !Task.isCancelled else { return }
        let query = UUID()
        installationQuery = query
        let method = UserDefaults.standard.integer(forKey: "Feather.installationMethod")
        guard method != 0, !identifiers.isEmpty else {
            installedApplications = .init()
            return
        }

        let snapshot: DeviceInstallationSnapshot
        if method == 1 {
            if let applications = await RemotePairingInstallation.shared.queryInstalledApplications(for: identifiers) {
                snapshot = DeviceInstallationSnapshot(queriedIdentifiers: identifiers, applications: applications)
            } else {
                snapshot = .init()
            }
        } else {
            do {
                let link = try await connect(interactive: false)
                let reply = try await link.send("installedApps", bundles: identifiers.sorted())
                guard let applications = reply.installedApps else { throw PersonalFailure("无法确认安装状态") }
                snapshot = DeviceInstallationSnapshot(queriedIdentifiers: identifiers, applications: applications)
            } catch {
                snapshot = .init()
            }
        }
        guard !Task.isCancelled, installationQuery == query else { return }
        installedApplications = snapshot
    }

    func connect(interactive: Bool, afterHotspot: Bool = false) async throws -> Connection {
        let pair = try Self.pair().base64EncodedString()
        var hosts = addresses()
        var waitingForHotspot = afterHotspot
        if hosts.isEmpty, interactive, monitor.currentPath.usesInterfaceType(.cellular),
            UserDefaults.standard.bool(forKey: "personal.hotspot")
        {
            try await shortcut(.on)
            waitingForHotspot = true
        }
        if hosts.isEmpty, waitingForHotspot {
            for _ in 0..<24 {
                try await Task.sleep(for: .milliseconds(500))
                hosts = addresses()
                if !hosts.isEmpty { break }
            }
            if hosts.isEmpty {
                throw PersonalFailure("连接助手已运行，但本机还没有直连地址。请确认已打开“允许其他人加入”，并保持无线局域网开关开启。")
            }
        }
        return try await probe(pair: pair, hosts: hosts)
    }

    private func probe(pair: String, hosts: [String]) async throws -> Connection {
        var failure: Error = PersonalFailure("请接入 Wi-Fi 或打开个人热点，并保持无线局域网开关开启")
        for host in hosts {
            try Task.checkCancellation()
            do {
                let response = try await PersonalBridge.request("probe", ["host": host, "pair": pair])
                if let udid = response.udid {
                    status = "直连测试通过"
                    return Connection(host: host, udid: udid)
                }
            } catch { failure = error }
        }
        status = failure.localizedDescription
        throw failure
    }

    func install(_ package: URL, app: any AppInfoPresentable, interactive: Bool) async throws {
        guard !installing else { throw PersonalFailure("正在直连安装，请稍后重试") }
        installing = true
        defer { installing = false }
        let link = try await connect(interactive: interactive)
        guard AppOperations.isAllowed(app), !SourceAccessManager.shared.wasSuppressed(app.uuid), let id = app.identifier
        else { throw PersonalFailure("来源不可用") }
        _ = try await link.send("install", bundle: id, fields: ["archive": package.path, "job": UUID().uuidString])
    }
}

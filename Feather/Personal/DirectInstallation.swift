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
    var locked = false
    private var reply: HotspotLink.Reply?
    private var monitor = NWPathMonitor()
    private var scheme: String {
        Bundle.main.bundleIdentifier?.hasPrefix("com.signos.personal.") == true ? "signospersonal" : "signos"
    }

    private init() {
        monitor.start(queue: DispatchQueue(label: "SignOs.personal.network"))
    }

    func handle(_ url: URL) -> Bool {
        guard url.host == "hotspot", url.scheme == scheme else { return false }
        if let waiting, reply == nil { reply = HotspotLink.reply(url, token: waiting, scheme: scheme) }
        return true
    }

    func shortcut(_ action: HotspotLink.Action) async throws {
        let token = UUID()
        guard !locked, waiting == nil, UIApplication.shared.applicationState == .active,
            let link = HotspotLink.url(action, token: token, scheme: scheme)
        else {
            throw PersonalFailure("请解锁并在前台操作热点助手")
        }
        waiting = token
        defer {
            waiting = nil
            reply = nil
        }
        guard await UIApplication.shared.open(link) else { throw PersonalFailure("无法打开快捷指令，请先安装热点助手") }
        let deadline = Date().addingTimeInterval(120)
        while reply == nil || locked || UIApplication.shared.applicationState != .active, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard reply == .success, !locked, UIApplication.shared.applicationState == .active else {
            throw PersonalFailure(reply == .cancel ? "已取消热点操作" : "热点助手未完成，请检查名称和快捷指令权限")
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
        hasImportedPair = false
    }

    func importPair(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bytes = try Data(contentsOf: url)
        guard bytes.count < 1_048_576,
            let dict = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
            ["HostID", "HostPrivateKey", "HostCertificate", "DeviceCertificate", "RootCertificate", "SystemBUID"]
                .allSatisfy({ dict[$0] != nil })
        else { throw PersonalFailure("需要此设备的 Lockdown 配对文件") }
        try PersonalKeychain.write(bytes, "lockdown")
        hasImportedPair = true
        status = "已导入，请测试直连"
    }

    struct Connection {
        let host: String
        let udid: String

        @MainActor func send(_ op: String, bundle: String, fields: [String: String] = [:]) async throws -> PersonalReply
        {
            guard DirectInstallation.shared.addresses().contains(host) else { throw PersonalFailure("网络已变化，请重试") }
            var request = fields
            request["pair"] = try DirectInstallation.pair().base64EncodedString()
            request["host"] = host
            request["bundle"] = bundle
            request["device"] = udid
            return try await PersonalBridge.request(op, request)
        }
    }

    func connect(interactive: Bool) async throws -> Connection {
        let pair = try Self.pair().base64EncodedString()
        var hosts = addresses()
        if hosts.isEmpty, interactive, monitor.currentPath.usesInterfaceType(.cellular),
            UserDefaults.standard.bool(forKey: "personal.hotspot")
        {
            try await shortcut(.on)
            for _ in 0..<24 {
                hosts = addresses()
                if !hosts.isEmpty { break }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        var failure: Error = PersonalFailure("请接入 Wi-Fi 或打开个人热点，并保持无线局域网开关开启")
        for host in hosts {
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

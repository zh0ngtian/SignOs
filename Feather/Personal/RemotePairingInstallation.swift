import Network
import UIKit

@MainActor
final class RemotePairingInstallation: ObservableObject {
    static let shared = RemotePairingInstallation()

    enum NetworkKind: String {
        case checking = "检查网络中"
        case offline = "离线"
        case wifi = "Wi-Fi"
        case cellular = "蜂窝网络"
        case switching = "切换中"
    }

    private static let pairedDeviceNameKey = "SignOs.remotePairing.deviceName"

    struct Event: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    @Published private(set) var hasImportedPair: Bool
    @Published private(set) var pairedDeviceName: String?
    @Published private(set) var waiting: UUID?
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var installing = false
    @Published private(set) var network: NetworkKind = .checking
    @Published private(set) var status: String
    @Published private(set) var detail: String
    @Published private(set) var serviceCount: Int?
    @Published private(set) var udid: String?
    @Published private(set) var events: [Event] = []
    @Published var missingShortcutPrompt = false
    var locked = false
    var isPairingOnDevice = false

    private var callback: HotspotLink.Callback?
    private let monitor = NWPathMonitor()
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var silentConnecting = false
    private var manuallyDisconnected = false
    private var lastSilentAttempt: Date?
    private var lastCellularAutoAttempt: Date?
    private var scheme: String {
        Bundle.main.bundleIdentifier?.hasPrefix("com.signos.personal.") == true ? "signospersonal" : "signos"
    }

    private init() {
        let imported = (try? PersonalKeychain.read("remote_pairing")) != nil
        self.hasImportedPair = imported
        self.pairedDeviceName = imported ? UserDefaults.standard.string(forKey: Self.pairedDeviceNameKey) : nil
        if imported {
            self.status = "未连接"
            self.detail = "开启 Quantumult X 或 LocalDevVPN 等回环 VPN 后，点击下方按钮连接。"
        } else {
            self.status = "尚未配对"
            self.detail = RemotePairingOnDevicePolicy.missingPairDetail(
                majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            )
        }
        let initialWiFi = Self.hasActiveWiFiInterface()
        if initialWiFi {
            network = .wifi
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let hasWiFi = path.usesInterfaceType(.wifi)
                || path.availableInterfaces.contains { $0.type == .wifi }
                || Self.hasActiveWiFiInterface()
            let cell = path.usesInterfaceType(.cellular)
            let wired = path.usesInterfaceType(.wiredEthernet)
            let offline = !cell && !hasWiFi && !wired && path.status == .unsatisfied
            let kind: NetworkKind =
                offline ? .offline : hasWiFi ? .wifi : (cell && path.status == .satisfied) ? .cellular : .switching
            Task { @MainActor [weak self] in
                self?.updateNetwork(kind)
            }
        }
        monitor.start(queue: DispatchQueue(label: "SignOs.remotepairing.network"))
    }

    nonisolated private static func hasActiveWiFiInterface() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var cursor = list
        while let item = cursor?.pointee {
            cursor = item.ifa_next
            let name = String(cString: item.ifa_name)
            guard name == "en0",
                let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET,
                item.ifa_flags & UInt32(IFF_UP) != 0,
                item.ifa_flags & UInt32(IFF_RUNNING) != 0
            else { continue }
            return true
        }
        return false
    }

    private func updateNetwork(_ kind: NetworkKind) {
        guard kind != network else { return }
        network = kind
        if busy { record(kind.rawValue) }
        if kind == .wifi || kind == .offline {
            lastSilentAttempt = nil
            if UIApplication.shared.applicationState != .background, !connected, hasImportedPair, !busy, !installing, !locked, !isPairingOnDevice {
                Task { await self.autoConnectIfNeeded(allowCellular: false) }
            }
        } else if kind == .cellular {
            if UIApplication.shared.applicationState == .active, !connected, hasImportedPair, !busy, !installing, !locked, !isPairingOnDevice {
                Task { await self.autoConnectIfNeeded(allowCellular: true) }
            }
        }
    }

    func handleDidEnterBackground() {
        manuallyDisconnected = false
    }

    private func record(_ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        events.append(Event(text: "\(stamp)  \(message)"))
        if events.count > 40 { events.removeFirst() }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    func handle(_ url: URL) -> Bool {
        guard let waiting, url.host?.lowercased() == "hotspot", url.scheme?.lowercased() == scheme,
            let parsed = HotspotLink.callback(url, token: waiting, scheme: scheme)
        else { return false }
        if callback == nil { callback = parsed }
        return true
    }

    static func pair() throws -> Data {
        guard let data = try PersonalKeychain.read("remote_pairing"), !data.isEmpty else {
            throw PersonalFailure("请先在「设置 → 安装与设备连接 → 本地回环」中完成本机配对或导入 Remote Pairing 配对文件")
        }
        return data
    }

    static func presentPairExportSheet(
        for pairData: Data,
        fileName: String = RemotePairingOnDevicePolicy.defaultExportFileName,
        onComplete: ((Bool) -> Void)? = nil
    ) throws {
        guard let presenter = topViewController() else {
            throw PersonalFailure("当前无法打开系统分享界面，请稍后重试。")
        }
        let tempURL = try RemotePairingExport.writeTemporaryFile(pairData, fileName: fileName)
        let controller = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        controller.completionWithItemsHandler = { activityType, completed, _, _ in
            if activityType == .airDrop {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
                    RemotePairingExport.cleanup(fileURL: tempURL)
                }
            } else {
                RemotePairingExport.cleanup(fileURL: tempURL)
            }
            Task { @MainActor in
                onComplete?(completed)
            }
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        var cursor = window?.rootViewController
        while let presented = cursor?.presentedViewController {
            cursor = presented
        }
        return cursor
    }

    func importPairCopy(_ url: URL) async throws {
        let bytes = try await Task.detached(priority: .userInitiated) {
            try LockdownImport.readPickerCopy(url)
        }.value
        try await storeValidatedPair(
            bytes,
            deviceName: nil,
            statusText: "已导入配对文件",
            detailText: "请确认已开启回环 VPN 后点击一键重连。",
            eventNote: "已导入 Remote Pairing 配对文件"
        )
    }

    func saveOnDevicePairing(_ bytes: Data, deviceName: String?) async throws {
        let cleanedName = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (cleanedName?.isEmpty == false) ? cleanedName : nil
        let suffix = resolvedName.map { "（\($0)）" } ?? ""
        try await storeValidatedPair(
            bytes,
            deviceName: resolvedName,
            statusText: "已完成本机配对",
            detailText: "配对文件已安全保存。开启回环 VPN 后即可一键重连。",
            eventNote: "本机配对完成\(suffix)"
        )
    }

    private func storeValidatedPair(
        _ bytes: Data,
        deviceName: String?,
        statusText: String,
        detailText: String,
        eventNote: String
    ) async throws {
        _ = try await PersonalBridge.request("validateRemotePair", ["pair": bytes.base64EncodedString()])
        _ = try? await PersonalBridge.request("rpDisconnect", [:])
        try PersonalKeychain.write(bytes, "remote_pairing")
        if let deviceName {
            UserDefaults.standard.set(deviceName, forKey: Self.pairedDeviceNameKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.pairedDeviceNameKey)
        }
        pairedDeviceName = deviceName
        hasImportedPair = true
        manuallyDisconnected = false
        lastSilentAttempt = nil
        lastCellularAutoAttempt = nil
        connected = false
        serviceCount = nil
        udid = nil
        status = statusText
        detail = detailText
        record(eventNote)
        if network == .wifi {
            Task { await self.autoConnectIfNeeded(allowCellular: false) }
        }
    }

    func removePair() async throws {
        await disconnect(reason: "已移除 Remote Pairing 配对文件。")
        try PersonalKeychain.write(nil, "remote_pairing")
        UserDefaults.standard.removeObject(forKey: Self.pairedDeviceNameKey)
        pairedDeviceName = nil
        hasImportedPair = false
        status = "尚未配对"
        detail = RemotePairingOnDevicePolicy.missingPairDetail(
            majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        )
    }

    func disconnect(reason: String = "已手动断开。") async {
        manuallyDisconnected = true
        _ = try? await PersonalBridge.request("rpDisconnect", [:])
        connected = false
        serviceCount = nil
        udid = nil
        status = "未连接"
        detail = reason
        record(reason)
    }

    @discardableResult
    func probe() async -> Bool {
        guard let reply = try? await PersonalBridge.request("rpProbe", [:]), reply.connected == true else {
            connected = false
            serviceCount = nil
            udid = nil
            status = "未连接"
            return false
        }
        connected = true
        serviceCount = reply.services
        if let value = reply.udid, !value.isEmpty { udid = value }
        status = "已连接"
        let time = Date().formatted(date: .omitted, time: .standard)
        if let count = reply.services {
            detail = "RSD · \(count) 项服务（最近应答 \(time)）"
        } else {
            detail = "最近应答 \(time)"
        }
        return true
    }

    @discardableResult
    func autoConnectIfNeeded(allowCellular: Bool = true) async -> Bool {
        if connected {
            if await probe() { return true }
        }

        let method = UserDefaults.standard.integer(forKey: "Feather.installationMethod")
        let isWiFiOrOffline = network == .wifi || network == .offline || (network == .checking && Self.hasActiveWiFiInterface())
        let isCellular = allowCellular && network == .cellular
        let isAppActive = UIApplication.shared.applicationState == .active
        let isBusyOrInstalling = busy || installing || silentConnecting || waiting != nil || isPairingOnDevice
        let inCooldown: Bool = {
            if isWiFiOrOffline {
                return lastSilentAttempt.map { Date().timeIntervalSince($0) < 15 } ?? false
            }
            if isCellular {
                return lastCellularAutoAttempt.map { Date().timeIntervalSince($0) < 60 } ?? false
            }
            return false
        }()
        let action = RemotePairingAutoConnectPolicy.action(
            installationMethod: method,
            hasImportedPair: hasImportedPair,
            isCellular: isCellular,
            isWiFiOrOffline: isWiFiOrOffline,
            isAppActive: isAppActive,
            isLocked: locked,
            isBusyOrInstalling: isBusyOrInstalling,
            manuallyDisconnected: manuallyDisconnected,
            inCooldown: inCooldown
        )

        switch action {
        case .none:
            return connected
        case .silentDirect:
            guard let pairBase64 = try? Self.pair().base64EncodedString() else { return false }
            silentConnecting = true
            lastSilentAttempt = Date()
            defer { silentConnecting = false }
            do {
                let reply = try await PersonalBridge.request("rpConnect", ["pair": pairBase64])
                guard reply.connected == true else { return false }
                connected = true
                serviceCount = reply.services
                if let value = reply.udid, !value.isEmpty { udid = value }
                status = "已连接"
                if let count = reply.services {
                    detail = "RSD · \(count) 项服务（自动连接）"
                    record("启动/Wi-Fi 自动连接成功，RSD · \(count) 项服务")
                } else {
                    detail = "自动连接成功"
                    record("启动/Wi-Fi 自动连接成功")
                }
                return true
            } catch {
                connected = false
                serviceCount = nil
                udid = nil
                status = "未连接"
                record("自动连接未建立：\(error.localizedDescription)")
                return false
            }
        case .cellularShortcut:
            lastCellularAutoAttempt = Date()
            do {
                try await reconnect(interactive: true, automatic: true)
                lastCellularAutoAttempt = nil
                return connected
            } catch {
                return false
            }
        }
    }

    @discardableResult
    func connectSilentlyOnWiFiIfNeeded() async -> Bool {
        await autoConnectIfNeeded(allowCellular: false)
    }

    func queryInstalledApplications(for identifiers: Set<String>) async -> [String: DeviceInstalledApplication]? {
        guard !busy, !installing else { return nil }
        if !connected {
            guard await autoConnectIfNeeded(allowCellular: false) else { return nil }
        }
        guard connected else { return nil }
        guard !identifiers.isEmpty else { return [:] }
        do {
            let reply = try await PersonalBridge.request(
                "rpInstalledApps",
                [:],
                bundles: identifiers.sorted()
            )
            guard reply.connected == true, let applications = reply.installedApps else {
                connected = false
                serviceCount = nil
                udid = nil
                status = "未连接"
                return nil
            }
            connected = true
            if let count = reply.services { serviceCount = count }
            if let value = reply.udid, !value.isEmpty { udid = value }
            return applications
        } catch {
            record("状态查询失败：\(error.localizedDescription)")
            return nil
        }
    }

    func reconnect(interactive: Bool, automatic: Bool = false) async throws {
        let pairBase64 = try Self.pair().base64EncodedString()
        guard !busy else { throw PersonalFailure("正在建立配对连接，请稍候") }
        manuallyDisconnected = false
        if !automatic {
            lastCellularAutoAttempt = nil
        }
        busy = true
        events.removeAll()
        defer {
            busy = false
            waiting = nil
            callback = nil
            endBackgroundTask()
        }

        if network == .wifi || network == .offline {
            status = "正在连接"
            detail = "正在验证 Remote Pairing 配对并建立隧道…"
            record("当前网络：\(network.rawValue)，直接连接本机回环 VPN")
            try await establishTunnel(pairBase64: pairBase64)
            return
        }

        guard interactive, !locked, UIApplication.shared.applicationState == .active else {
            status = "未连接"
            detail = "蜂窝网络下需在前台点击一键重连。"
            throw PersonalFailure("当前为蜂窝网络且配对隧道未连接，请打开 SignOs 并在前台点击一键重连。")
        }

        guard UIApplication.shared.canOpenURL(HotspotLink.appSchemeURL) else {
            throw PersonalFailure("未检测到“快捷指令”App，请先从 App Store 安装“快捷指令”后再重试。")
        }

        let token = UUID()
        guard let link = HotspotLink.url(.reconnect, token: token, scheme: scheme) else {
            throw PersonalFailure("无法构造快捷指令链接")
        }

        missingShortcutPrompt = false
        status = "正在调用连接助手"
        detail = "等待关闭蜂窝数据以建立配对隧道…"
        record("调用 \(HotspotLink.name)（开关蜂窝数据重连）")
        waiting = token
        callback = nil
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "SignOsRemotePairingReconnect") {
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }

        guard await UIApplication.shared.open(link) else {
            throw PersonalFailure("无法打开快捷指令 App，请确认已安装“\(HotspotLink.name)”。")
        }

        let clock = ContinuousClock()
        let offlineDeadline = clock.now.advanced(by: .seconds(18))
        while network != .offline && callback == nil && clock.now < offlineDeadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        if let callback {
            if callback.isMissingShortcut { missingShortcutPrompt = true }
            try callback.checkSuccess()
            if network != .offline {
                throw PersonalFailure("快捷指令已返回但未检测到离线窗口，请确认“\(HotspotLink.name)”已更新并包含开关蜂窝数据动作。")
            }
        }
        guard network == .offline else {
            throw PersonalFailure("等待关闭蜂窝数据超时。请确认已安装新版“\(HotspotLink.name)”，并检查蜂窝数据状态。")
        }

        status = "正在建立配对隧道"
        detail = "已进入离线窗口，正在验证本机配对…"
        let attemptDeadline = clock.now.advanced(by: .seconds(4))
        var lastEstablishError: Error?
        var established = false
        while network == .offline && clock.now < attemptDeadline {
            do {
                try await establishTunnel(pairBase64: pairBase64, markConnected: false)
                established = true
                break
            } catch {
                lastEstablishError = error
                if error.localizedDescription.contains("配对验证失败") {
                    break
                }
                guard network == .offline else { break }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        if !established {
            if lastEstablishError?.localizedDescription.contains("配对验证失败") == true,
               let authError = lastEstablishError
            {
                throw authError
            }
            if network != .offline {
                let reason = lastEstablishError?.localizedDescription ?? "隧道未能及时建立"
                throw PersonalFailure("离线窗口过短（\(reason)），请确认“\(HotspotLink.name)”中的等待时间不少于 2 秒。")
            }
            throw lastEstablishError ?? PersonalFailure("配对隧道未能建立，请检查回环 VPN 与配对文件。")
        }
        detail = "隧道已建立，等待恢复蜂窝数据…"

        let returnDeadline = clock.now.advanced(by: .seconds(25))
        while (callback == nil || locked || UIApplication.shared.applicationState != .active) && clock.now < returnDeadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard let callback else {
            throw PersonalFailure("未收到连接助手返回结果，请确认蜂窝数据已重新开启后重试。")
        }
        if callback.isMissingShortcut { missingShortcutPrompt = true }
        try callback.checkSuccess()
        record("连接助手已返回")

        let networkDeadline = clock.now.advanced(by: .seconds(12))
        while (network == .offline || network == .switching) && clock.now < networkDeadline {
            try await Task.sleep(for: .milliseconds(250))
        }

        guard await probe() else {
            throw PersonalFailure("网络恢复后配对隧道无应答，请确认回环 VPN 保持开启后重试。")
        }
        record("\(network.rawValue)已恢复，原隧道应答正常")
    }

    private func establishTunnel(pairBase64: String, markConnected: Bool = true) async throws {
        do {
            let reply = try await PersonalBridge.request("rpConnect", ["pair": pairBase64])
            guard reply.connected == true else {
                throw PersonalFailure("配对隧道未能建立，请检查回环 VPN 与配对文件。")
            }
            serviceCount = reply.services
            if let value = reply.udid, !value.isEmpty { udid = value }
            if markConnected {
                connected = true
                status = "已连接"
            }
            if let count = reply.services {
                detail = "RSD · \(count) 项服务"
                record("配对验证通过，RSD · \(count) 项服务")
            } else {
                detail = "隧道已建立"
                record("配对验证通过")
            }
        } catch {
            connected = false
            serviceCount = nil
            udid = nil
            status = "未连接"
            detail = error.localizedDescription
            record(error.localizedDescription)
            throw error
        }
    }

    func connectForPersonal(interactive: Bool) async throws -> String {
        guard !installing else { throw PersonalFailure("正在通过配对隧道安装，请稍后重试") }
        if !(await probe()) || udid == nil {
            try await reconnect(interactive: interactive)
        }
        guard let udid, !udid.isEmpty else {
            throw PersonalFailure("无法确认设备标识，请重新连接配对隧道")
        }
        return udid
    }

    func sendPersonal(
        _ op: String,
        bundle: String? = nil,
        udid: String,
        fields: [String: String] = [:],
        interactive: Bool
    ) async throws -> PersonalReply {
        let remoteOp: String
        switch op {
        case "inspect": remoteOp = "rpInspect"
        case "refresh": remoteOp = "rpRefresh"
        case "install": remoteOp = "rpInstall"
        default: throw PersonalFailure("不支持的设备操作")
        }

        if remoteOp == "rpInstall" {
            guard !installing else { throw PersonalFailure("正在通过配对隧道安装，请稍后重试") }
            installing = true
        }
        defer {
            if remoteOp == "rpInstall" { installing = false }
        }

        if !(await probe()) {
            try await reconnect(interactive: interactive)
        }
        var request = fields
        request["device"] = udid
        if let bundle { request["bundle"] = bundle }
        do {
            let reply = try await PersonalBridge.request(remoteOp, request)
            connected = reply.connected ?? true
            if let count = reply.services { serviceCount = count }
            if let value = reply.udid, !value.isEmpty { self.udid = value }
            return reply
        } catch {
            _ = await probe()
            throw error
        }
    }

    func install(_ package: URL, app: any AppInfoPresentable, interactive: Bool) async throws {
        guard !installing else { throw PersonalFailure("正在通过配对隧道安装，请稍后重试") }
        installing = true
        defer { installing = false }

        if !(await probe()) {
            try await reconnect(interactive: interactive)
        }
        guard AppOperations.isAllowed(app), !SourceAccessManager.shared.wasSuppressed(app.uuid) else {
            throw PersonalFailure("来源不可用")
        }
        do {
            let reply = try await PersonalBridge.request(
                "rpInstall",
                ["archive": package.path, "job": UUID().uuidString]
            )
            connected = reply.connected ?? true
            if let count = reply.services { serviceCount = count }
            if let value = reply.udid, !value.isEmpty { udid = value }
        } catch {
            _ = await probe()
            throw error
        }
    }
}

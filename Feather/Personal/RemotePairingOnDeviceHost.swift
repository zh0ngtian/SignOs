import Foundation
import UIKit
import UserNotifications

@MainActor
final class RemotePairingOnDeviceHost: NSObject, ObservableObject {
    enum Mode: Equatable {
        case saveToSignOs
        case exportOnly(hostName: String = RemotePairingOnDevicePolicy.exportHostName)

        var hostName: String {
            switch self {
            case .saveToSignOs:
                return RemotePairingOnDevicePolicy.defaultHostName
            case .exportOnly(let hostName):
                let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? RemotePairingOnDevicePolicy.exportHostName : trimmed
            }
        }

        var savesToKeychain: Bool {
            if case .saveToSignOs = self { return true }
            return false
        }
    }

    enum Phase: Equatable {
        case idle
        case starting
        case listening(hostName: String, port: Int, advertising: Bool)
        case handshaking
        case pinReady(pin: String)
        case succeeded(deviceName: String?, model: String?)
        case failed(String)
    }

    private static let keepAliveReason = "onDevicePairing"
    private static let pinNotificationPrefix = "signos.remotepairing.pin."
    private static let statusNotificationPrefix = "signos.remotepairing.status."

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var retryHint: String?
    @Published private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var exportedPairData: Data?

    var isActive: Bool {
        switch phase {
        case .starting, .listening, .handshaking, .pinReady:
            return true
        case .idle, .succeeded, .failed:
            return false
        }
    }

    private var netService: NetService?
    private var pollTask: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var currentSessionID: String?
    private var currentMode: Mode = .saveToSignOs
    private var currentHostName = RemotePairingOnDevicePolicy.defaultHostName
    private var currentPort = 0
    private var isAdvertising = false
    private var lastHandledPinGeneration = 0
    private var lastHandledErrorGeneration = 0
    private var deliveredPinNotificationIDs: [String] = []

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
    }

    func start(mode: Mode = .saveToSignOs) async {
        await stopRuntime(resetPhase: false)

        let hostName = mode.hostName
        currentMode = mode
        currentHostName = hostName
        currentPort = 0
        isAdvertising = false
        retryHint = nil
        exportedPairData = nil
        lastHandledPinGeneration = 0
        lastHandledErrorGeneration = 0
        phase = .starting
        RemotePairingInstallation.shared.isPairingOnDevice = true

        await ensureNotificationAuthorization()
        beginKeepAlive()

        do {
            let reply = try await PersonalBridge.request("rpPairHostStart", ["name": hostName])
            guard
                let sessionId = reply.sessionId,
                let port = reply.port, port > 0,
                let serviceIdentifier = reply.serviceIdentifier, !serviceIdentifier.isEmpty,
                let txtRecords = reply.txtRecords
            else {
                throw PersonalFailure("无法初始化本机配对广播参数，请重试。")
            }

            currentSessionID = sessionId
            currentPort = port
            phase = .listening(hostName: hostName, port: port, advertising: false)
            publishBonjour(serviceIdentifier: serviceIdentifier, port: port, txtRecords: txtRecords)
            startPolling(sessionID: sessionId)
        } catch {
            await stopRuntime(resetPhase: false)
            phase = .failed(error.localizedDescription)
        }
    }

    func cancel() async {
        await stopRuntime(resetPhase: true)
    }

    func cleanupAfterDismiss() async {
        exportedPairData = nil
        RemotePairingExport.cleanupAll()
        if isActive {
            await stopRuntime(resetPhase: true)
        } else {
            clearPinNotification()
        }
    }

    private func ensureNotificationAuthorization() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            let updated = await center.notificationSettings()
            notificationStatus = updated.authorizationStatus
        } else {
            notificationStatus = settings.authorizationStatus
        }
    }

    private func beginKeepAlive() {
        #if !targetEnvironment(macCatalyst)
        BackgroundAudioManager.shared.start(reason: Self.keepAliveReason)
        #endif
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "SignOsOnDevicePairing") {
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endKeepAlive() {
        #if !targetEnvironment(macCatalyst)
        BackgroundAudioManager.shared.stop(reason: Self.keepAliveReason)
        #endif
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func publishBonjour(serviceIdentifier: String, port: Int, txtRecords: [String: String]) {
        stopBonjour()
        let service = NetService(
            domain: RemotePairingOnDevicePolicy.bonjourDomain,
            type: RemotePairingOnDevicePolicy.bonjourServiceType,
            name: serviceIdentifier,
            port: Int32(port)
        )
        service.delegate = self
        service.includesPeerToPeer = true
        let txtDict = txtRecords.mapValues { Data($0.utf8) }
        service.setTXTRecord(NetService.data(fromTXTRecord: txtDict))
        service.schedule(in: .main, forMode: .common)
        service.publish(options: .noAutoRename)
        netService = service
    }

    private func stopBonjour() {
        if let service = netService {
            service.delegate = nil
            service.stop()
            service.remove(from: .main, forMode: .common)
            netService = nil
        }
        isAdvertising = false
    }

    private func startPolling(sessionID: String) {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.currentSessionID == sessionID else { return }
                await self.pollOnce(expectedSessionID: sessionID)
                guard self.isActive else { return }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func pollOnce(expectedSessionID: String) async {
        guard let reply = try? await PersonalBridge.request("rpPairHostStatus", [:]) else { return }
        guard currentSessionID == expectedSessionID else { return }
        if let replySession = reply.sessionId, replySession != expectedSessionID { return }

        switch reply.phase {
        case "listening":
            if case .listening = phase {
                // Keep advertising state up to date.
            } else {
                phase = .listening(hostName: currentHostName, port: currentPort, advertising: isAdvertising)
            }
            if let errorGen = reply.errorGeneration, errorGen > lastHandledErrorGeneration {
                lastHandledErrorGeneration = errorGen
                clearPinNotification()
                if let message = reply.lastError, !message.isEmpty {
                    retryHint = message
                    if UIApplication.shared.applicationState != .active {
                        let title = message.contains("配对码") ? "配对码校验未通过" : "本机配对未完成"
                        postLocalNotification(
                            id: Self.statusNotificationPrefix + UUID().uuidString,
                            title: title,
                            body: message
                        )
                    }
                }
            }

        case "handshaking":
            retryHint = nil
            phase = .handshaking

        case "pin_ready":
            retryHint = nil
            if let pin = reply.pin, !pin.isEmpty {
                phase = .pinReady(pin: pin)
                let gen = reply.pinGeneration ?? (lastHandledPinGeneration + 1)
                if gen > lastHandledPinGeneration {
                    lastHandledPinGeneration = gen
                    clearPinNotification()
                    let formatted = RemotePairingOnDevicePolicy.formatPin(pin)
                    let pinNotifID = Self.pinNotificationPrefix + UUID().uuidString
                    deliveredPinNotificationIDs.append(pinNotifID)
                    postLocalNotification(
                        id: pinNotifID,
                        title: "\(currentHostName) 配对码：\(formatted)",
                        body: "请在系统「设置」中输入 \(pin) 完成本机配对。"
                    )
                    if UIApplication.shared.applicationState == .active {
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    }
                }
            }

        case "succeeded":
            guard let pairData = reply.pair, !pairData.isEmpty else {
                await stopRuntime(resetPhase: false, cancelPollTask: false)
                phase = .failed("本机配对已完成但未收到有效的配对数据，请重试。")
                return
            }
            // Do NOT cancel `pollTask` here because `pollOnce` is executing inside `pollTask`;
            // cancelling the current task would make `saveOnDevicePairing` fail with CancellationError.
            currentSessionID = nil
            stopBonjour()
            clearPinNotification()
            RemotePairingInstallation.shared.isPairingOnDevice = false
            _ = try? await PersonalBridge.request("rpPairHostStop", [:])
            do {
                if currentMode.savesToKeychain {
                    try await RemotePairingInstallation.shared.saveOnDevicePairing(
                        pairData,
                        deviceName: reply.peerName
                    )
                } else {
                    _ = try await PersonalBridge.request(
                        "validateRemotePair",
                        ["pair": pairData.base64EncodedString()]
                    )
                    exportedPairData = pairData
                }
                endKeepAlive()
                pollTask = nil
                phase = .succeeded(deviceName: reply.peerName, model: reply.peerModel)
                if UIApplication.shared.applicationState == .active {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } else if currentMode.savesToKeychain {
                    postLocalNotification(
                        id: Self.statusNotificationPrefix + UUID().uuidString,
                        title: "SignOs 本机配对成功",
                        body: "已保存设备配对文件，轻点返回 SignOs 即可使用。"
                    )
                } else {
                    postLocalNotification(
                        id: Self.statusNotificationPrefix + UUID().uuidString,
                        title: "独立配对成功，可导出文件",
                        body: "未覆盖 SignOs 当前配对，轻点返回 SignOs 导出 pairing.plist。"
                    )
                }
            } catch {
                endKeepAlive()
                pollTask = nil
                phase = .failed(
                    currentMode.savesToKeychain
                        ? "配对文件保存失败：\(error.localizedDescription)"
                        : "配对文件校验失败：\(error.localizedDescription)"
                )
            }

        case "timeout", "failed":
            let message = reply.lastError ?? "本机配对未完成，请重试。"
            await stopRuntime(resetPhase: false, cancelPollTask: false)
            phase = .failed(message)

        default:
            break
        }
    }

    private func stopRuntime(resetPhase: Bool, cancelPollTask: Bool = true) async {
        if cancelPollTask {
            pollTask?.cancel()
        }
        pollTask = nil
        currentSessionID = nil
        stopBonjour()
        endKeepAlive()
        clearPinNotification()
        RemotePairingInstallation.shared.isPairingOnDevice = false
        _ = try? await PersonalBridge.request("rpPairHostStop", [:])
        if resetPhase {
            retryHint = nil
            exportedPairData = nil
            phase = .idle
        }
    }

    private func postLocalNotification(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .active
        }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func clearPinNotification() {
        let ids = deliveredPinNotificationIDs
        deliveredPinNotificationIDs.removeAll()
        guard !ids.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }
}

extension RemotePairingOnDeviceHost: NetServiceDelegate {
    nonisolated func netServiceDidPublish(_ sender: NetService) {
        Task { @MainActor [weak self] in
            guard let self, self.netService === sender else { return }
            self.isAdvertising = true
            if case .listening(let hostName, let port, _) = self.phase {
                self.phase = .listening(hostName: hostName, port: port, advertising: true)
            }
        }
    }

    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        Task { @MainActor [weak self] in
            guard let self, self.netService === sender else { return }
            await self.stopRuntime(resetPhase: false)
            self.phase = .failed("无法在本地网络广播「\(self.currentHostName)」。请在系统设置中允许 SignOs 访问「本地网络」后重试。")
        }
    }
}

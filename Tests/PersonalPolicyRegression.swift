import Foundation

@main enum PersonalPolicyRegression {
    private static func checkPickerCopies() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let original = folder.appendingPathComponent("original.plist")
        let copy = folder.appendingPathComponent("pair.mobiledevicepairing")
        let bytes = Data("test payload".utf8)
        try bytes.write(to: original)
        try files.copyItem(at: original, to: copy)
        let imported = try LockdownImport.readPickerCopy(copy)
        precondition(imported == bytes && !files.fileExists(atPath: copy.path))
        precondition(files.fileExists(atPath: original.path))

        func reject(_ url: URL, _ expected: String) {
            do {
                _ = try LockdownImport.readPickerCopy(url)
                preconditionFailure("Unexpectedly imported invalid input")
            } catch {
                precondition(error.localizedDescription.contains(expected))
            }
        }
        reject(copy, "无法读取")
        reject(folder, "无法读取")
        precondition(files.fileExists(atPath: original.path))
        try Data().write(to: copy)
        reject(copy, "为空")
        precondition(!files.fileExists(atPath: copy.path))
        try Data(count: 1_048_576).write(to: copy)
        reject(copy, "小于")
        precondition(!files.fileExists(atPath: copy.path))
    }

    private static func checkRemotePairingExport() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("ExportTest-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }

        precondition(RemotePairingOnDevicePolicy.exportHostName == "SignOs Export")
        precondition(RemotePairingOnDevicePolicy.defaultExportFileName == "pairing.plist")
        precondition(RemotePairingExport.sanitizedFileName(nil) == "pairing.plist")
        precondition(RemotePairingExport.sanitizedFileName("   ") == "pairing.plist")
        precondition(RemotePairingExport.sanitizedFileName("openminis") == "openminis.plist")
        precondition(RemotePairingExport.sanitizedFileName("custom.plist") == "custom.plist")
        precondition(RemotePairingExport.sanitizedFileName("../evil/sub:name") == "sub-name.plist")
        precondition(RemotePairingExport.sanitizedFileName("...") == "pairing.plist")

        do {
            _ = try RemotePairingExport.writeTemporaryFile(Data(), baseDirectory: base)
            preconditionFailure("Empty pairing data must fail to export")
        } catch let failure as PersonalFailure {
            precondition(failure.localizedDescription.contains("为空"))
        }

        let payload = Data("remote-pairing-bytes".utf8)
        let firstURL = try RemotePairingExport.writeTemporaryFile(payload, baseDirectory: base)
        let secondURL = try RemotePairingExport.writeTemporaryFile(payload, fileName: "openminis", baseDirectory: base)
        precondition(firstURL.lastPathComponent == "pairing.plist")
        precondition(secondURL.lastPathComponent == "openminis.plist")
        precondition(firstURL.deletingLastPathComponent() != secondURL.deletingLastPathComponent())
        let firstData = try Data(contentsOf: firstURL)
        let secondData = try Data(contentsOf: secondURL)
        precondition(firstData == payload)
        precondition(secondData == payload)
        let attrs = try files.attributesOfItem(atPath: firstURL.path)
        precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Cleaning one export session must not disturb another concurrent export session.
        RemotePairingExport.cleanup(fileURL: firstURL, baseDirectory: base)
        precondition(!files.fileExists(atPath: firstURL.deletingLastPathComponent().path))
        precondition(files.fileExists(atPath: secondURL.path))

        // Cleaning outside RemotePairingExport root must be ignored.
        let outside = base.appendingPathComponent("keep.plist")
        try payload.write(to: outside)
        RemotePairingExport.cleanup(fileURL: outside, baseDirectory: base)
        precondition(files.fileExists(atPath: outside.path))

        RemotePairingExport.cleanupAll(baseDirectory: base)
        precondition(!files.fileExists(atPath: secondURL.path))
        precondition(files.fileExists(atPath: outside.path))
    }

    private static func checkMacPairing() async throws {
        let id = UUID().uuidString.lowercased()
        let path = "signos://pair-mac/\(id)"
        for invalid in ["https://pair-mac/\(id)/10", "signos://pair-mac/bad/10",
                        path, path + "/0", path + "/1048576", path + "/20/extra"] {
            precondition(MacPairingRequest(URL(string: invalid)!) == nil)
        }
        let request = MacPairingRequest(URL(string: path + "/4")!)!
        precondition(request.file.path.hasSuffix("/SignOsMacPairing/\(id).plist"))
        precondition(request.receipt.path.hasSuffix("/SignOsMacPairing/\(id).status"))
        try FileManager.default.createDirectory(at: MacPairingRequest.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: request.receipt) }
        try Data("ab".utf8).write(to: request.file)
        let pending = Task { try await request.receive() }
        try await Task.sleep(for: .milliseconds(150))
        let status = try String(contentsOf: request.receipt, encoding: .utf8)
        precondition(status == "ready")
        try Data("abcd".utf8).write(to: request.file)
        let bytes = try await pending.value
        precondition(bytes == Data("abcd".utf8))
        precondition(!FileManager.default.fileExists(atPath: request.file.path))
        try Data("ab".utf8).write(to: request.file)
        let interrupted = Task { try await request.receive() }
        interrupted.cancel()
        do {
            _ = try await interrupted.value
            preconditionFailure("Cancelled pairing should not import incomplete data")
        } catch is CancellationError {}
        precondition(!FileManager.default.fileExists(atPath: request.file.path))
    }

    static func main() async throws {
        try await checkMacPairing()
        try checkPickerCopies()
        try checkRemotePairingExport()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let grants: [String: Any] = [
            "com.apple.developer.team-identifier": "TEAM",
            "application-identifier": "TEAM.example.app",
            "keychain-access-groups": ["TEAM.*"],
            "com.apple.security.application-groups": ["group.alpha"],
            "get-task-allow": true,
        ]
        func profile(_ id: String, _ delta: Double, _ certs: [String] = ["cert"], team: String = "TEAM") throws
            -> PersonalProfile
        {
            let fields: [String: Any] = [
                "UUID": id, "TeamIdentifier": [team], "Entitlements": grants,
                "DeveloperCertificates": certs.map { Data($0.utf8) },
                "ExpirationDate": now.addingTimeInterval(delta), "ProvisionedDevices": ["device"],
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
            let parsed = PersonalProfile(Data([0, 3]) + data + Data([255, 11]))
            return parsed!
        }
        let old = try profile("a", 100)
        let new = try profile("b", 200)
        var installed = grants
        installed["keychain-access-groups"] = ["TEAM.example.app"]
        precondition(new.matches(team: "TEAM", bundle: "example.app", device: "DEVICE"))
        precondition(!new.matches(team: "TEAM", bundle: "other", device: "device"))
        precondition(!new.matches(team: "TEAM", bundle: "example.app", device: "other"))
        precondition(new.canExtend(old, installed: installed, now: now))
        for invalid in try [
            profile("a", 200), profile("b", 99), profile("b", 100), profile("b", -20),
            profile("b", 200, ["other"]), profile("b", 200, team: "OTHER"),
        ] {
            precondition(!invalid.canExtend(old, installed: installed, now: now))
        }
        for key in ["com.apple.security.application-groups", "keychain-access-groups", "com.apple.developer.unknown"] {
            var changed = installed
            changed[key] = ["ungranted"]
            precondition(!new.canExtend(old, installed: changed, now: now))
        }
        precondition(!new.permits([:]) && PersonalProfile(Data("not a profile".utf8)) == nil)

        for scheme in ["signos", "signospersonal"] {
            for action: HotspotLink.Action in [.on, .off, .restart, .reconnect] {
                let token = UUID()
                let link = HotspotLink.url(action, token: token, scheme: scheme)!
                let items = URLComponents(url: link, resolvingAgainstBaseURL: false)!.queryItems!
                func value(_ name: String) -> String { items.first { $0.name == name }!.value! }
                precondition(
                    link.scheme == "shortcuts" && value("text") == action.rawValue && value("name") == HotspotLink.name)
                for reply in HotspotLink.Reply.allCases {
                    var parts = URLComponents(string: value("x-" + reply.rawValue))!
                    let error = "无法设置个人热点 & 蜂窝网络不可用"
                    parts.queryItems = [URLQueryItem(
                        name: reply == .error ? "errorMessage" : "result",
                        value: reply == .error ? error : "已完成")]
                    let url = parts.url!
                    let callback = HotspotLink.callback(url, token: token, scheme: scheme)!
                    precondition(callback.reply == reply)
                    precondition(callback.errorMessage == (reply == .error ? error : nil))
                    precondition(HotspotLink.callback(url, token: UUID(), scheme: scheme) == nil)
                    precondition(HotspotLink.callback(url, token: token, scheme: "other") == nil)
                    switch reply {
                    case .success:
                        try callback.checkSuccess()
                    case .cancel, .error:
                        do {
                            try callback.checkSuccess()
                            preconditionFailure("Unsuccessful shortcut must not proceed")
                        } catch let failure as PersonalFailure {
                            precondition(failure.localizedDescription.contains(reply == .error ? error : "已取消"))
                        }
                    }
                    parts.path = parts.path.lowercased()
                    precondition(HotspotLink.callback(parts.url!, token: token, scheme: scheme)?.reply == reply)
                    parts.queryItems = nil
                    precondition(HotspotLink.callback(parts.url!, token: token, scheme: scheme)?.errorMessage == nil)
                    parts.host = "other"
                    precondition(HotspotLink.callback(parts.url!, token: token, scheme: scheme) == nil)
                }
            }
        }
        let missingZh = HotspotLink.Callback(reply: .error, errorMessage: "找不到“SignOs 连接助手”")
        precondition(missingZh.isMissingShortcut)
        do {
            try missingZh.checkSuccess()
            preconditionFailure("Missing shortcut must fail")
        } catch let failure as PersonalFailure {
            precondition(failure.localizedDescription.contains("未找到快捷指令") && failure.localizedDescription.contains(HotspotLink.name))
        }
        let missingEn = HotspotLink.Callback(reply: .error, errorMessage: "Could not run SignOs 连接助手 because the shortcut could not be found.")
        precondition(missingEn.isMissingShortcut)
        precondition(!HotspotLink.Callback(reply: .error, errorMessage: "蜂窝网络不可用").isMissingShortcut)

        precondition(PersonalTransportPolicy.preferred(installationMethod: 1, hasRemotePair: false, hasLockdownPair: true) == .remotePairing)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 1, hasRemotePair: true, hasLockdownPair: true) == .remotePairing)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 2, hasRemotePair: true, hasLockdownPair: false, remoteConnected: true) == .directLockdown)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 0, hasRemotePair: false, hasLockdownPair: true) == .directLockdown)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 0, hasRemotePair: true, hasLockdownPair: false) == .remotePairing)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 0, hasRemotePair: true, hasLockdownPair: true, remoteConnected: false) == .directLockdown)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 0, hasRemotePair: true, hasLockdownPair: true, remoteConnected: true) == .remotePairing)
        precondition(PersonalTransportPolicy.preferred(installationMethod: 0, hasRemotePair: false, hasLockdownPair: false) == .directLockdown)

        precondition(PersonalTransportPolicy.hasPairing(installationMethod: 1, hasRemotePair: true, hasLockdownPair: false))
        precondition(!PersonalTransportPolicy.hasPairing(installationMethod: 1, hasRemotePair: false, hasLockdownPair: true))
        precondition(PersonalTransportPolicy.hasPairing(installationMethod: 2, hasRemotePair: false, hasLockdownPair: true))
        precondition(!PersonalTransportPolicy.hasPairing(installationMethod: 2, hasRemotePair: true, hasLockdownPair: false))
        precondition(PersonalTransportPolicy.hasPairing(installationMethod: 0, hasRemotePair: true, hasLockdownPair: false))
        precondition(PersonalTransportPolicy.hasPairing(installationMethod: 0, hasRemotePair: false, hasLockdownPair: true))
        precondition(!PersonalTransportPolicy.hasPairing(installationMethod: 0, hasRemotePair: false, hasLockdownPair: false))

        // Remote Pairing auto-connect policy (Wi-Fi silent + cellular shortcut when active).
        precondition(
            RemotePairingAutoConnectPolicy.action(
                installationMethod: 1, hasImportedPair: true, isCellular: true, isWiFiOrOffline: false,
                isAppActive: true, isLocked: false, isBusyOrInstalling: false,
                manuallyDisconnected: false, inCooldown: false
            ) == .cellularShortcut
        )
        precondition(
            RemotePairingAutoConnectPolicy.action(
                installationMethod: 1, hasImportedPair: true, isCellular: true, isWiFiOrOffline: false,
                isAppActive: false, isLocked: false, isBusyOrInstalling: false,
                manuallyDisconnected: false, inCooldown: false
            ) == .none
        )
        precondition(
            RemotePairingAutoConnectPolicy.action(
                installationMethod: 0, hasImportedPair: true, isCellular: true, isWiFiOrOffline: false,
                isAppActive: true, isLocked: false, isBusyOrInstalling: false,
                manuallyDisconnected: false, inCooldown: false
            ) == .none
        )
        precondition(
            RemotePairingAutoConnectPolicy.action(
                installationMethod: 1, hasImportedPair: true, isCellular: false, isWiFiOrOffline: true,
                isAppActive: true, isLocked: false, isBusyOrInstalling: false,
                manuallyDisconnected: false, inCooldown: false
            ) == .silentDirect
        )
        precondition(
            RemotePairingAutoConnectPolicy.action(
                installationMethod: 1, hasImportedPair: true, isCellular: true, isWiFiOrOffline: false,
                isAppActive: true, isLocked: false, isBusyOrInstalling: false,
                manuallyDisconnected: false, inCooldown: true
            ) == .none
        )
        precondition(
            RemotePairingAutoConnectPolicy.action(
                installationMethod: 1, hasImportedPair: true, isCellular: true, isWiFiOrOffline: false,
                isAppActive: true, isLocked: false, isBusyOrInstalling: false,
                manuallyDisconnected: true, inCooldown: false
            ) == .none
        )

        // iOS 27+ on-device pairing policy.
        precondition(!RemotePairingOnDevicePolicy.isSupported(majorVersion: 17))
        precondition(!RemotePairingOnDevicePolicy.isSupported(majorVersion: 26))
        precondition(RemotePairingOnDevicePolicy.isSupported(majorVersion: 27))
        precondition(RemotePairingOnDevicePolicy.isSupported(majorVersion: 28))
        precondition(RemotePairingOnDevicePolicy.formatPin("482913") == "482 913")
        precondition(RemotePairingOnDevicePolicy.formatPin("000123") == "000 123")
        precondition(RemotePairingOnDevicePolicy.formatPin("12345") == "12345")
        precondition(RemotePairingOnDevicePolicy.missingPairDetail(majorVersion: 27).contains("本机免电脑配对"))
        precondition(RemotePairingOnDevicePolicy.missingPairDetail(majorVersion: 26).contains("导入 Remote Pairing 配对文件"))
        precondition(RemotePairingOnDevicePolicy.bonjourServiceType == "_remotepairing-pairable-host._tcp.")
        precondition(RemotePairingOnDevicePolicy.bonjourDomain == "local.")
        precondition(RemotePairingOnDevicePolicy.developerModePrefsURL == "prefs:root=Privacy&path=DeveloperModeController")
        let devModeURL = HotspotLink.runURL(.developerMode)!
        precondition(devModeURL.scheme == "shortcuts" && devModeURL.host == "run-shortcut")
        let devModeItems = URLComponents(url: devModeURL, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(devModeItems.first { $0.name == "name" }?.value == HotspotLink.name)
        precondition(devModeItems.first { $0.name == "text" }?.value == "developer_mode")

        print("PersonalPolicyRegression passed: pairing copies, device, team, expiry, certificate, permissions, shortcut routing, transport selection, auto-connect policy, on-device pairing policy")
    }
}

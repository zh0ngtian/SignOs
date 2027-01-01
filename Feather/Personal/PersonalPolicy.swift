import Foundation

struct PersonalFailure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

enum PersonalDeviceTransport: Equatable {
    case remotePairing
    case directLockdown
}

enum PersonalTransportPolicy {
    static func preferred(
        installationMethod: Int,
        hasRemotePair: Bool,
        hasLockdownPair: Bool,
        remoteConnected: Bool = false
    ) -> PersonalDeviceTransport {
        switch installationMethod {
        case 1:
            return .remotePairing
        case 2:
            return .directLockdown
        default:
            if remoteConnected && hasRemotePair { return .remotePairing }
            if hasLockdownPair { return .directLockdown }
            if hasRemotePair { return .remotePairing }
            return .directLockdown
        }
    }

    static func hasPairing(
        installationMethod: Int,
        hasRemotePair: Bool,
        hasLockdownPair: Bool
    ) -> Bool {
        switch installationMethod {
        case 1:
            return hasRemotePair
        case 2:
            return hasLockdownPair
        default:
            return hasRemotePair || hasLockdownPair
        }
    }
}

enum RemotePairingAutoConnectAction: Equatable {
    case none
    case silentDirect
    case cellularShortcut
}

enum RemotePairingAutoConnectPolicy {
    static func action(
        installationMethod: Int,
        hasImportedPair: Bool,
        isCellular: Bool,
        isWiFiOrOffline: Bool,
        isAppActive: Bool,
        isLocked: Bool,
        isBusyOrInstalling: Bool,
        manuallyDisconnected: Bool,
        inCooldown: Bool
    ) -> RemotePairingAutoConnectAction {
        guard installationMethod == 1, hasImportedPair, !isLocked, !isBusyOrInstalling,
              !manuallyDisconnected, !inCooldown
        else { return .none }
        if isWiFiOrOffline {
            return .silentDirect
        }
        if isCellular, isAppActive {
            return .cellularShortcut
        }
        return .none
    }
}

enum RemotePairingOnDevicePolicy {
    static let minimumIOSMajorVersion = 27
    static let bonjourServiceType = "_remotepairing-pairable-host._tcp."
    static let bonjourDomain = "local."
    static let defaultHostName = "SignOs"
    static let exportHostName = "SignOs Export"
    static let defaultExportFileName = "pairing.plist"
    static let developerModePrefsURL = "prefs:root=Privacy&path=DeveloperModeController"

    static func isSupported(majorVersion: Int) -> Bool {
        majorVersion >= minimumIOSMajorVersion
    }

    static func formatPin(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        guard digits.count == 6 else { return raw }
        let idx = digits.index(digits.startIndex, offsetBy: 3)
        return "\(digits[..<idx]) \(digits[idx...])"
    }

    static func missingPairDetail(majorVersion: Int) -> String {
        if isSupported(majorVersion: majorVersion) {
            return "尚未配对。可直接点击下方「本机免电脑配对」，或导入已有配对文件。"
        }
        return "尚未导入配对文件。请先在下方导入 Remote Pairing 配对文件，再开启回环 VPN 连接。"
    }
}

enum RemotePairingExport {
    static let directoryName = "RemotePairingExport"

    static func sanitizedFileName(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lastComponent = (trimmed as NSString).lastPathComponent
        let cleaned = lastComponent
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !cleaned.isEmpty else { return RemotePairingOnDevicePolicy.defaultExportFileName }
        return cleaned.lowercased().hasSuffix(".plist") ? cleaned : cleaned + ".plist"
    }

    static func writeTemporaryFile(
        _ bytes: Data,
        fileName: String = RemotePairingOnDevicePolicy.defaultExportFileName,
        baseDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        guard !bytes.isEmpty else {
            throw PersonalFailure("配对文件为空，无法导出。")
        }
        let files = FileManager.default
        let root = baseDirectory.appendingPathComponent(directoryName, isDirectory: true)
        let sessionDir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(
            at: sessionDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let url = sessionDir.appendingPathComponent(sanitizedFileName(fileName))
        try bytes.write(to: url, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    static func cleanup(
        fileURL: URL,
        baseDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        let rootPath = baseDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
            .resolvingSymlinksInPath()
            .path
        let parent = fileURL.deletingLastPathComponent()
        let parentPath = parent.resolvingSymlinksInPath().path
        guard parentPath.hasPrefix(rootPath + "/") else { return }
        try? FileManager.default.removeItem(at: parent)
    }

    static func cleanupAll(baseDirectory: URL = FileManager.default.temporaryDirectory) {
        let root = baseDirectory.appendingPathComponent(directoryName, isDirectory: true)
        try? FileManager.default.removeItem(at: root)
    }
}

struct MacPairingRequest {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SignOsMacPairing", isDirectory: true)
    let file: URL
    let receipt: URL
    let size: Int

    init?(_ url: URL) {
        let parts = url.pathComponents
        guard url.scheme == "signos", url.host == "pair-mac", parts.count == 3,
            let id = UUID(uuidString: parts[1]), let size = Int(parts[2]),
            (1..<1_048_576).contains(size)
        else { return nil }
        let base = Self.directory.appendingPathComponent(id.uuidString.lowercased())
        file = base.appendingPathExtension("plist")
        receipt = base.appendingPathExtension("status")
        self.size = size
    }

    func respond(_ status: String) throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try Data(status.utf8).write(to: receipt, options: .atomic)
    }

    func receive() async throws -> Data {
        defer { try? FileManager.default.removeItem(at: file) }
        try respond("ready")
        for _ in 0..<150 {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                attrs[.type] as? FileAttributeType == .typeRegular, attrs[.size] as? Int == size
            {
                return try LockdownImport.readPickerCopy(file)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PersonalFailure("未收到 Mac 发送的配对文件，请检查 USB 连接后重试。")
    }
}

enum LockdownImport {
    // Only the system picker's temporary copy belongs to us. Never remove a provider's original.
    static func readPickerCopy(_ url: URL) throws -> Data {
        let unreadable = PersonalFailure("无法读取文件。请在“文件”App 中确认文件已下载，再重新选择。")
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw unreadable
        }
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        defer {
            if url.resolvingSymlinksInPath().path.hasPrefix(temporary.path + "/") {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let limit = 1_048_576
        guard let file = try? FileHandle(forReadingFrom: url) else { throw unreadable }
        defer { try? file.close() }
        let bytes: Data
        do {
            bytes = try file.read(upToCount: limit) ?? Data()
        } catch {
            throw unreadable
        }
        guard !bytes.isEmpty else { throw PersonalFailure("文件为空，请重新导出 Lockdown 配对文件。") }
        guard bytes.count < limit else { throw PersonalFailure("配对文件必须小于 1 MB，请确认选择了正确的文件。") }
        return bytes
    }
}

struct PersonalProfile {
    let id: String
    let team: String
    let appID: String
    let expiry: Date
    let certificates: Set<Data>
    let grants: [String: Any]
    let devices: [String]

    init?(_ bytes: Data) {
        guard let start = bytes.range(of: Data("<?xml".utf8)),
            let end = bytes.range(of: Data("</plist>".utf8), in: start.lowerBound..<bytes.endIndex),
            let p = try? PropertyListSerialization.propertyList(
                from: bytes[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
            let uuid = p["UUID"] as? String, !uuid.isEmpty,
            let teamID = (p["TeamIdentifier"] as? [String])?.first,
            let ent = p["Entitlements"] as? [String: Any],
            let application = ent["application-identifier"] as? String,
            let date = p["ExpirationDate"] as? Date,
            let certs = p["DeveloperCertificates"] as? [Data], !certs.isEmpty,
            let registered = p["ProvisionedDevices"] as? [String]
        else { return nil }
        id = uuid
        team = teamID
        appID = application
        expiry = date
        certificates = Set(certs)
        grants = ent
        devices = registered
    }

    func matches(team: String, bundle: String, device: String) -> Bool {
        self.team == team && appID == team + "." + bundle
            && devices.contains { $0.caseInsensitiveCompare(device) == .orderedSame }
    }

    // Treat missing or unknown grants conservatively. iOS verifies the signed CMS.
    func permits(_ entitlements: [String: Any]) -> Bool {
        guard entitlements["application-identifier"] as? String == appID,
            entitlements["com.apple.developer.team-identifier"] as? String == team
        else { return false }
        for (key, value) in entitlements {
            if let flag = value as? Bool, !flag { continue }
            guard let grant = grants[key] else { return false }
            if let values = value as? [String], let allowed = grant as? [String] {
                guard
                    values.allSatisfy({ item in
                        allowed.contains {
                            $0 == item
                                || (key == "keychain-access-groups" && $0 == team + ".*" && item.hasPrefix(team + "."))
                        }
                    })
                else { return false }
            } else if (grant as? NSObject)?.isEqual(value) != true {
                return false
            }
        }
        return true
    }

    func canExtend(_ old: Self, installed: [String: Any], now: Date = Date()) -> Bool {
        id != old.id && team == old.team && appID == old.appID && expiry > max(old.expiry, now)
            && certificates.isSuperset(of: old.certificates) && permits(installed)
    }
}

enum HotspotLink {
    static let name = "SignOs 连接助手"
    enum Action: String { case on, off, restart, reconnect, developerMode = "developer_mode" }
    enum Reply: String, CaseIterable { case success, cancel, error }

    struct Callback {
        let reply: Reply
        let errorMessage: String?

        var isMissingShortcut: Bool {
            guard reply == .error, let raw = errorMessage?.lowercased() else { return false }
            return ["找不到", "未找到", "不存在", "could not be found", "not found", "doesn't exist", "doesn’t exist"]
                .contains { raw.contains($0) }
        }

        func checkSuccess() throws {
            switch reply {
            case .success: return
            case .cancel: throw PersonalFailure("已取消连接助手操作")
            case .error:
                if isMissingShortcut {
                    throw PersonalFailure("未找到快捷指令“\(HotspotLink.name)”。请先点击「获取 \(HotspotLink.name)」添加到“快捷指令”并保留原名，再重试。")
                }
                if let errorMessage { throw PersonalFailure("快捷指令运行失败。\(errorMessage)") }
                throw PersonalFailure("快捷指令返回运行错误。请打开“快捷指令”，查看“\(HotspotLink.name)”的运行结果。")
            }
        }
    }

    static let appSchemeURL = URL(string: "shortcuts://")!

    static func shareableShortcutURL() throws -> URL {
        guard let resource = Bundle.main.url(forResource: "SignOsConnector", withExtension: "shortcut") else {
            throw PersonalFailure("未找到连接助手资源")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".shortcut")
        try Data(contentsOf: resource).write(to: url, options: .atomic)
        return url
    }

    static func runURL(_ action: Action) -> URL? {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: action.rawValue),
        ]
        return parts.url
    }

    static func url(_ action: Action, token: UUID, scheme: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "x-callback-url"
        parts.path = "/run-shortcut"
        parts.queryItems =
            [
                URLQueryItem(name: "name", value: name), URLQueryItem(name: "input", value: "text"),
                URLQueryItem(name: "text", value: action.rawValue),
            ]
            + Reply.allCases.map {
                URLQueryItem(name: "x-" + $0.rawValue, value: "\(scheme)://hotspot/\(token.uuidString)/\($0.rawValue)")
            }
        return parts.url
    }

    static func callback(_ url: URL, token: UUID, scheme: String) -> Callback? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == "hotspot",
            url.pathComponents.count == 3, UUID(uuidString: url.pathComponents[1]) == token,
            let reply = Reply(rawValue: url.lastPathComponent)
        else { return nil }
        let message = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "errorMessage" }?.value?
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let detail = reply == .error && !(message ?? "").isEmpty ? message : nil
        return Callback(reply: reply, errorMessage: detail.map { String($0.prefix(200)) })
    }
}

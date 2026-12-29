import Foundation
import Security
import UIKit

struct PersonalTeam: Codable, Identifiable {
    let id: String
    let name: String?
    let kind: String?
}

struct PersonalDevelopmentCertificate: Decodable, Identifiable {
    let serial: String
    let name: String?
    let machineName: String?
    let expires: TimeInterval?

    var id: String { serial }
}

struct PersonalReply: Decodable {
    let error: String?
    let vault: [String: String]?
    let teams: [PersonalTeam]?
    let used: Int?
    let max: Int?
    let remaining: Int?
    let udid: String?
    let connected: Bool?
    let services: Int?
    let installed: Bool?
    let installedApps: [String: DeviceInstalledApplication]?
    let entitlements: Data?
    let profiles: [Data]?
    let p12: Data?
    let certificate: Data?
    let developmentCertificates: [PersonalDevelopmentCertificate]?
    let profile: Data?
    let active: Bool?
    let sessionId: String?
    let phase: String?
    let port: Int?
    let serviceIdentifier: String?
    let txtRecords: [String: String]?
    let pin: String?
    let pinGeneration: Int?
    let lastError: String?
    let errorGeneration: Int?
    let peerName: String?
    let peerModel: String?
    let peerUdid: String?
    let pair: Data?

    var grants: [String: Any]? {
        guard let entitlements else { return nil }
        return try? PropertyListSerialization.propertyList(from: entitlements, format: nil) as? [String: Any]
    }
}

enum PersonalKeychain {
    static func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "SignOs") + ".personal",
        ]
    }

    static func read(_ key: String) throws -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed { throw PersonalFailure("请解锁设备后重试") }
        if status == errSecMissingEntitlement { throw PersonalFailure("当前应用签名缺少钥匙串权限，请检查安装身份") }
        guard status == errSecSuccess, let data = item as? Data else { throw PersonalFailure("读取钥匙串失败，错误码 \(status)") }
        return data
    }

    static func write(_ data: Data?, _ key: String) throws {
        let q = query(key)
        guard let data else {
            let status = SecItemDelete(q as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PersonalFailure("无法删除本机授权") }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attributes) { _, v in v } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PersonalFailure("无法安全保存授权，错误码 \(status)") }
    }
}

// The synchronous FFI callback always runs on the worker, never on the UI thread.
private final class VerificationPrompt {
    let ready = DispatchSemaphore(value: 0)
    var answer: Int32 = -1
    @MainActor weak var alert: UIAlertController?
    @MainActor func show() {
        guard UIApplication.shared.applicationState == .active, let screen = UIApplication.topViewController() else {
            ready.signal()
            return
        }
        let dialog = UIAlertController(title: "Apple 双重认证", message: "输入受信任设备收到的六位验证码。", preferredStyle: .alert)
        alert = dialog
        dialog.addTextField {
            $0.keyboardType = .numberPad
            $0.textContentType = .oneTimeCode
            $0.isSecureTextEntry = true
        }
        dialog.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in self.ready.signal() })
        dialog.addAction(
            UIAlertAction(title: "验证", style: .default) { [weak dialog] _ in
                let value = dialog?.textFields?.first?.text ?? ""
                if value.count == 6 { self.answer = Int32(value) ?? -1 }
                self.ready.signal()
            })
        screen.present(dialog, animated: true)
    }
    static func ask() -> Int32 {
        let prompt = VerificationPrompt()
        Task { @MainActor in prompt.show() }
        guard prompt.ready.wait(timeout: .now() + 150) == .success else {
            Task { @MainActor in prompt.alert?.dismiss(animated: true) }
            return -1
        }
        return prompt.answer
    }
}

enum PersonalBridge {
    private static let worker = DispatchQueue(label: "SignOs.personal.worker", qos: .userInitiated)
    static func request(_ op: String, _ fields: [String: String], bundles: [String]? = nil) async throws -> PersonalReply {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            worker.async {
                continuation.resume(
                    with: Result {
                        var request: [String: Any] = fields
                        request["op"] = op
                        if let bundles { request["bundles"] = bundles }
                        let key = fields["email"].map { "developer." + $0 }
                        if let key {
                            let stored = try PersonalKeychain.read(key) ?? Data("{}".utf8)
                            request["vault"] = try JSONDecoder().decode([String: String].self, from: stored)
                        }
                        let bytes = try JSONSerialization.data(withJSONObject: request)
                        guard
                            let raw = String(decoding: bytes, as: UTF8.self).withCString({
                                signos_personal_run($0, { VerificationPrompt.ask() })
                            })
                        else { throw PersonalFailure("无法启动签名服务") }
                        defer { signos_personal_free(raw) }
                        let response = try JSONDecoder().decode(
                            PersonalReply.self, from: Data(bytes: raw, count: strlen(raw)))
                        if let key, let vault = response.vault {
                            try PersonalKeychain.write(JSONEncoder().encode(vault), key)
                        }
                        if let error = response.error { throw PersonalFailure(error) }
                        return response
                    })
            }
        }
    }
}

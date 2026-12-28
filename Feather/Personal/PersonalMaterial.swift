import Foundation
import ZsignSwift

/// The private key remains in the account keychain. Only the encrypted P12
/// needed by Zsign is written to a private temporary directory.
struct PersonalMaterial {
    let bundle: String
    let profile: Data
    let p12: Data
    let password: String
    let fingerprint: Data
    let identity: PersonalProfile

    func sign(_ app: URL) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let provision = work.appendingPathComponent("app.mobileprovision")
        let certificate = work.appendingPathComponent("key.p12")
        try profile.write(to: provision, options: .completeFileProtection)
        try p12.write(to: certificate, options: .completeFileProtection)
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")),
            info["CFBundleIdentifier"] as? String == bundle,
            let binary = info["CFBundleExecutable"] as? String
        else { throw PersonalFailure("目标标识符不一致") }
        var failure: Error?
        let signed = Zsign.sign(
            appPath: app.path, provisionPath: provision.path, p12Path: certificate.path,
            p12Password: password, removeProvision: true
        ) { _, error in failure = error }
        if let failure { throw failure }
        guard signed, try Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")) == profile,
            let entitlements = MachOEntitlements.read(app.appendingPathComponent(binary)),
            identity.permits(entitlements)
        else { throw PersonalFailure("签名后的身份或权限与描述文件不匹配") }
    }
}

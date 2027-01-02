import Foundation

/// An update belongs to a particular signed package, even if the preference for
/// future signatures has changed or another copy uses the same subscription.
struct UpdateSigningIdentity: Equatable {
    let identifier: String
    let choice: SourceSigningChoice
    let fingerprint: Data?

    @MainActor init?(_ app: Signed) {
        guard let id = app.identifier, AppBundleIdentifierPreferences.validationError(for: id) == nil else { return nil }
        identifier = id
        if PersonalSigning.shared.requiresDirect(app.uuid) {
            guard let (account, digest) = PersonalSigning.shared.updateIdentity(for: app) else { return nil }
            choice = .personal(account)
            fingerprint = digest
        } else {
            guard let uuid = Storage.shared.getCertificate(from: app)?.uuid,
                  AppOperations.sourceCertificate(uuid: uuid) != nil else { return nil }
            choice = .localCertificate(uuid)
            fingerprint = nil
        }
    }

    @MainActor func canInstall(_ cached: Signed, over baseline: Signed) -> Bool {
        guard cached.identifier == identifier, (cached.date ?? .distantPast) >= (baseline.date ?? .distantPast),
              UpdateSigningIdentity(cached) == self else { return false }
        return fingerprint == nil || PersonalSigning.shared.hasValidPackage(cached.uuid)
    }
}

extension AppOperations {
    static func originalIdentifier(for app: any AppInfoPresentable) -> String? {
        app.originalIdentifier ?? app.identifier
    }

    static func sourceInstallIdentifier(for cached: (any AppInfoPresentable)?, sourceIdentifier: String?) -> String {
        // Legacy signed packages may only know the post-signing ID. Prefer the source in that case.
        let original = cached?.isSigned == true ? cached?.originalIdentifier : cached?.identifier
        return original ?? sourceIdentifier ?? cached?.identifier ?? ""
    }

    static func signingOptions(for app: any AppInfoPresentable, base: Options? = nil,
                               updating baseline: (any AppInfoPresentable)? = nil) -> Options {
        var options = base ?? OptionsManager.shared.options
        let owner = baseline ?? app
        if let original = originalIdentifier(for: owner) {
            options.originalIdentifier = original
            if let signed = baseline as? Signed {
                options.appIdentifier = signed.identifier
                options.signingOption = .default
            } else {
                options.appIdentifier = AppBundleIdentifierPreferences.shared.identifier(for: original)
            }
        }
        if let baseline, baseline.identifier != app.identifier { options.appName = baseline.name }
        return options
    }
}

import Foundation

enum SourceSigningChoice: Codable, Hashable, Sendable {
    struct PersonalIdentity: Codable, Hashable, Sendable {
        let email: String
        let team: String
    }

    case localCertificate(String)
    case personal(PersonalIdentity)
    case downloadOnly

    var personalIdentity: PersonalIdentity? {
        guard case .personal(let identity) = self else { return nil }
        return identity
    }
}

enum SigningChoiceMemory {
    struct Pending: Codable {
        let choice: SourceSigningChoice
        let identifier: String?
    }

    private static let keyPrefix = "SignOs.pendingSigningChoice."

    static func key(for appUUID: String) -> String {
        keyPrefix + appUUID
    }

    static func save(_ choice: SourceSigningChoice?, for appUUID: String?, identifier: String? = nil, defaults: UserDefaults = .standard) {
        guard let appUUID, !appUUID.isEmpty else { return }
        guard let choice, choice != .downloadOnly,
              let data = try? JSONEncoder().encode(Pending(choice: choice, identifier: identifier)) else {
            defaults.removeObject(forKey: key(for: appUUID))
            return
        }
        defaults.set(data, forKey: key(for: appUUID))
    }

    static func load(for appUUID: String?, defaults: UserDefaults = .standard) -> SourceSigningChoice? {
        pending(for: appUUID, defaults: defaults)?.choice
    }

    static func pending(for appUUID: String?, defaults: UserDefaults = .standard) -> Pending? {
        guard let appUUID, !appUUID.isEmpty, let data = defaults.data(forKey: key(for: appUUID)) else { return nil }
        let decoder = JSONDecoder()
        if let pending = try? decoder.decode(Pending.self, from: data) { return pending }
        // Older retries stored the method alone and follow the saved app preference.
        guard let choice = try? decoder.decode(SourceSigningChoice.self, from: data), choice != .downloadOnly else { return nil }
        return Pending(choice: choice, identifier: nil)
    }

    static func clear(for appUUID: String?, defaults: UserDefaults = .standard) {
        guard let appUUID, !appUUID.isEmpty else { return }
        defaults.removeObject(forKey: key(for: appUUID))
    }
}

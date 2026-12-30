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
    private static let keyPrefix = "SignOs.pendingSigningChoice."

    static func key(for appUUID: String) -> String {
        keyPrefix + appUUID
    }

    static func save(_ choice: SourceSigningChoice?, for appUUID: String?, defaults: UserDefaults = .standard) {
        guard let appUUID, !appUUID.isEmpty else { return }
        guard let choice, choice != .downloadOnly, let data = try? JSONEncoder().encode(choice) else {
            defaults.removeObject(forKey: key(for: appUUID))
            return
        }
        defaults.set(data, forKey: key(for: appUUID))
    }

    static func load(for appUUID: String?, defaults: UserDefaults = .standard) -> SourceSigningChoice? {
        guard let appUUID, !appUUID.isEmpty,
              let data = defaults.data(forKey: key(for: appUUID)),
              let choice = try? JSONDecoder().decode(SourceSigningChoice.self, from: data),
              choice != .downloadOnly else {
            return nil
        }
        return choice
    }

    static func clear(for appUUID: String?, defaults: UserDefaults = .standard) {
        guard let appUUID, !appUUID.isEmpty else { return }
        defaults.removeObject(forKey: key(for: appUUID))
    }
}

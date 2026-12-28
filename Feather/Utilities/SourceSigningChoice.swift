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

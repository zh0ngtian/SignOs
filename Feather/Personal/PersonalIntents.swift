import AppIntents
import Foundation

private func requireAccess() throws {
    if UserDefaults.standard.bool(forKey: "SignOs.biometricLock") {
        throw PersonalFailure("应用锁已开启，请在 SignOs 中解锁后操作。")
    }
}

struct PersonalAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "个人签名应用"
    static var defaultQuery = PersonalAppQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(id)") }
}

struct PersonalAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [PersonalAppEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    @MainActor func suggestedEntities() async throws -> [PersonalAppEntity] {
        try requireAccess()
        return PersonalSigning.shared.records.values.sorted { $0.expires < $1.expires }.map {
            PersonalAppEntity(id: $0.id, name: $0.name)
        }
    }
}

struct PersonalRenewIntent: AppIntent {
    static var title: LocalizedStringResource = "续签全部个人应用"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try requireAccess()
        let model = PersonalSigning.shared
        guard await model.renew(Array(model.records.values), interactive: false) else {
            throw PersonalFailure(model.message)
        }
        return .result(value: model.message)
    }
}

struct RenewOneIntent: AppIntent {
    static var title: LocalizedStringResource = "续签指定应用"
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "应用") var app: PersonalAppEntity
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try requireAccess()
        let model = PersonalSigning.shared
        guard let record = model.records[app.id] else { throw PersonalFailure("没有找到应用") }
        guard await model.renew([record], interactive: false) else { throw PersonalFailure(model.message) }
        return .result(value: model.message)
    }
}

struct PersonalExpiryIntent: AppIntent {
    static var title: LocalizedStringResource = "获取签名剩余天数"
    @Parameter(title: "应用") var app: PersonalAppEntity
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        try requireAccess()
        guard let date = PersonalSigning.shared.records[app.id]?.expires else { throw PersonalFailure("没有找到应用") }
        return .result(value: max(0, Int(ceil(date.timeIntervalSinceNow / 86400))))
    }
}

struct ExpiringAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "检查即将到期的应用"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[PersonalAppEntity]> {
        try requireAccess()
        return .result(value: PersonalSigning.shared.due.map { PersonalAppEntity(id: $0.id, name: $0.name) })
    }
}

struct CheckDirectIntent: AppIntent {
    static var title: LocalizedStringResource = "检查免 VPN 直连"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        try requireAccess()
        let link = try? await DirectInstallation.shared.connect(interactive: false)
        return .result(value: link != nil)
    }
}

struct PersonalShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PersonalRenewIntent(), phrases: ["使用 \(.applicationName) 续签全部应用"],
            shortTitle: "全部续签", systemImageName: "checkmark.seal")
        AppShortcut(
            intent: CheckDirectIntent(), phrases: ["检查 \(.applicationName) 直连"],
            shortTitle: "测试直连", systemImageName: "iphone.radiowaves.left.and.right")
    }
}

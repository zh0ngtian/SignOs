import CryptoKit
import Foundation
import UIKit
import UserNotifications
import Zip

@MainActor
final class PersonalSigning: ObservableObject {
    static let shared = PersonalSigning()

    struct Account: Codable, Identifiable {
        let id: String
        var teams: [PersonalTeam]
    }

    struct Record: Codable, Identifiable {
        let id: String
        let name: String
        let email: String
        let team: String
        var expires: Date
        var package: String?
        var fingerprint: Data?
        var automatic = true
        var lastRefresh: Date?
        var issue: String?
    }

    @Published private(set) var accounts: [Account] = []
    @Published private(set) var records: [String: Record] = [:]
    @Published private(set) var busy = false
    @Published var message = ""
    @Published var quota = ""
    @Published var selected = UserDefaults.standard.string(forKey: "personal.email") ?? "" {
        didSet {
            UserDefaults.standard.set(selected, forKey: "personal.email")
            quota = ""
        }
    }
    @Published var team = UserDefaults.standard.string(forKey: "personal.team") ?? "" {
        didSet {
            UserDefaults.standard.set(team, forKey: "personal.team")
            quota = ""
        }
    }
    static let autoRenewKey = "SignOs.personalAutoRenewEnabled"
    static let renewThresholdDaysKey = "SignOs.personalRenewThresholdDays"

    var isAutoRenewEnabled: Bool {
        get {
            if let value = defaults.object(forKey: Self.autoRenewKey) as? Bool { return value }
            return AutoUpdateManager.shared.isAutoRenewEnabled
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Self.autoRenewKey)
        }
    }

    var renewThresholdDays: Int {
        get {
            let raw = (defaults.object(forKey: Self.renewThresholdDaysKey) as? Int)
                ?? AutoUpdateManager.shared.renewThresholdDays
            return min(max(raw, 1), 6)
        }
        set {
            objectWillChange.send()
            defaults.set(min(max(newValue, 1), 6), forKey: Self.renewThresholdDaysKey)
        }
    }

    var teams: [PersonalTeam] { accounts.first { $0.id == selected }?.teams ?? [] }
    var configured: Bool { !team.isEmpty && teams.contains { $0.id == team } }
    var selectedIdentity: SourceSigningChoice.PersonalIdentity? {
        configured ? .init(email: selected, team: team) : nil
    }
    var threshold: TimeInterval { Double(renewThresholdDays) * 86400 }
    var due: [Record] { records.values.filter { $0.expires.timeIntervalSinceNow <= threshold } }
    private let defaults = UserDefaults.standard
    private var lastCheck = Date.distantPast

    private init() {
        if let data = defaults.data(forKey: "personal.records") {
            records = (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
        }
        if let data = defaults.data(forKey: "personal.accounts") {
            accounts = (try? JSONDecoder().decode([Account].self, from: data)) ?? []
        }
    }

    func select(_ email: String) {
        selected = email
        team = teams.count == 1 ? teams[0].id : ""
    }

    func login(_ email: String, password: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = "正在登录…"
        do {
            let id = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let reply = try await PersonalBridge.request("login", ["email": id, "password": password])
            guard let list = reply.teams, !list.isEmpty else { throw PersonalFailure("未找到开发者团队，请检查开发者协议") }
            accounts.removeAll { $0.id == id }
            accounts.append(Account(id: id, teams: list))
            defaults.set(try JSONEncoder().encode(accounts), forKey: "personal.accounts")
            select(id)
            message = configured ? "登录成功" : "请选择签名团队"
        } catch { message = error.localizedDescription }
    }

    func logout() {
        guard !busy else { return }
        do {
            try PersonalKeychain.write(nil, "developer." + selected)
            accounts.removeAll { $0.id == selected }
            defaults.set(try JSONEncoder().encode(accounts), forKey: "personal.accounts")
            select("")
            defaults.removeObject(forKey: "personal.default")
            message = "已移除此账号的本机授权和密钥"
        } catch { message = error.localizedDescription }
    }

    func loadQuota() async {
        guard configured, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let response = try await PersonalBridge.request("quota", ["email": selected, "team": team])
            quota = "已注册 \(response.used ?? 0)" + (response.remaining.map { " · 剩余 \($0)" } ?? "")
        } catch { quota = error.localizedDescription }
    }

    func developmentCertificates(email: String, team teamID: String, revoking serial: String? = nil) async throws
        -> [PersonalDevelopmentCertificate]
    {
        guard !busy else { throw PersonalFailure("个人签名正在处理，请稍后重试") }
        guard configured, selected == email, team == teamID else {
            throw PersonalFailure("所选 Apple 账号或团队已变更，请重新打开证书管理")
        }
        busy = true
        defer { busy = false }

        var fields = ["email": email, "team": teamID]
        fields["serial"] = serial
        let operation = serial == nil ? "listDevelopmentCertificates" : "revokeDevelopmentCertificate"
        let reply = try await PersonalBridge.request(operation, fields)
        guard let certificates = reply.developmentCertificates else {
            throw PersonalFailure("未收到开发证书列表，请刷新核对")
        }
        return certificates
    }

    private func save(_ record: Record) {
        records[record.id] = record
        defaults.set(try? JSONEncoder().encode(records), forKey: "personal.records")
        let center = UNUserNotificationCenter.current()
        let id = "personal.expiry." + record.id
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard AutoUpdateManager.shared.notificationsEnabled, record.expires.timeIntervalSinceNow > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "个人签名即将到期"
        content.body = "\(record.name) 将于 \(record.expires.formatted()) 到期，请打开 SignOs 续签。"
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(60, record.expires.timeIntervalSinceNow - 86400), repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { _ in }
    }

    func setAutomatic(_ id: String, _ enabled: Bool) {
        guard var r = records[id] else { return }
        r.automatic = enabled
        save(r)
    }

    func usesAccount(_ id: String) -> Bool {
        guard let installed = AppOperations.installed(for: id) else { return false }
        return requiresDirect(installed.uuid)
    }

    struct DeviceConnection {
        enum Transport {
            case direct(DirectInstallation.Connection)
            case remotePairing(udid: String, interactive: Bool)
        }

        let transport: Transport

        var udid: String {
            switch transport {
            case .direct(let connection): return connection.udid
            case .remotePairing(let udid, _): return udid
            }
        }

        @MainActor
        func send(_ op: String, bundle: String? = nil, fields: [String: String] = [:]) async throws -> PersonalReply {
            switch transport {
            case .direct(let connection):
                return try await connection.send(op, bundle: bundle, fields: fields)
            case .remotePairing(let udid, let interactive):
                return try await RemotePairingInstallation.shared.sendPersonal(
                    op,
                    bundle: bundle,
                    udid: udid,
                    fields: fields,
                    interactive: interactive
                )
            }
        }
    }

    func preferredTransport(
        for installationMethod: Int = UserDefaults.standard.integer(forKey: "Feather.installationMethod")
    ) -> PersonalDeviceTransport {
        PersonalTransportPolicy.preferred(
            installationMethod: installationMethod,
            hasRemotePair: RemotePairingInstallation.shared.hasImportedPair,
            hasLockdownPair: (try? DirectInstallation.pair()) != nil,
            remoteConnected: RemotePairingInstallation.shared.connected
        )
    }

    func installsViaRemotePairing(for method: Int) -> Bool {
        preferredTransport(for: method) == .remotePairing
    }

    var hasAvailableDevicePairing: Bool {
        PersonalTransportPolicy.hasPairing(
            installationMethod: defaults.integer(forKey: "Feather.installationMethod"),
            hasRemotePair: RemotePairingInstallation.shared.hasImportedPair,
            hasLockdownPair: (try? DirectInstallation.pair()) != nil
        )
    }

    private func connectDevice(interactive: Bool) async throws -> DeviceConnection {
        switch preferredTransport() {
        case .remotePairing:
            let udid = try await RemotePairingInstallation.shared.connectForPersonal(interactive: interactive)
            return DeviceConnection(transport: .remotePairing(udid: udid, interactive: interactive))
        case .directLockdown:
            let link = try await DirectInstallation.shared.connect(interactive: interactive)
            return DeviceConnection(transport: .direct(link))
        }
    }

    private func material(
        _ id: String, name: String, email: String, team: String,
        link: DeviceConnection, fingerprint: Data? = nil
    ) async throws -> PersonalMaterial {
        let secret = UUID().uuidString
        var fields = ["email": email, "team": team, "bundle": id, "name": name, "udid": link.udid, "passphrase": secret]
        fields["certificateSHA256"] = fingerprint?.base64EncodedString()
        let reply = try await PersonalBridge.request("prepare", fields)
        guard let raw = reply.profile, let p12 = reply.p12, let profile = PersonalProfile(raw),
            let certificate = reply.certificate, profile.certificates.contains(certificate),
            profile.matches(team: team, bundle: id, device: link.udid), profile.expiry > Date()
        else {
            throw PersonalFailure("描述文件无效或不包含当前设备")
        }
        let digest = Data(SHA256.hash(data: certificate))
        if let fingerprint, digest != fingerprint { throw PersonalFailure("开发证书与原应用不一致，已停止更新。") }
        return PersonalMaterial(
            bundle: id, profile: raw, p12: p12, password: secret, fingerprint: digest,
            identity: profile)
    }

    func sign(_ app: any AppInfoPresentable, options: Options, explicit: Bool, interactive: Bool,
              identity: SourceSigningChoice.PersonalIdentity? = nil, fingerprint: Data? = nil) async throws -> Signed
    {
        guard !busy else { throw PersonalFailure("个人签名正在处理，请稍后重试") }
        busy = true
        defer { busy = false }
        guard let id = options.appIdentifier ?? app.identifier, let root = Storage.shared.getAppDirectory(for: app)
        else {
            throw PersonalFailure("未找到本地应用")
        }
        if let issue = AppOperations.signingError(for: app, certificate: nil, targetIdentifier: id) {
            throw PersonalFailure(issue)
        }
        guard id != "com.signos.app", id != Bundle.main.bundleIdentifier else {
            throw PersonalFailure("请在个人签名设置中管理 SignOs 自身")
        }
        guard options.appEntitlementsFile == nil, id != MuseumMuseAppGroupSigning.bundleIdentifier,
            !["PlugIns", "Watch", "AppClips"].contains(where: {
                FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
            })
        else {
            throw PersonalFailure("此包需要独立扩展或自定义授权，无法用单个个人描述文件安全签名。请使用匹配的本地证书。")
        }
        let saved = explicit ? nil : (owner(AppOperations.installed(for: id)?.uuid) ?? records[id])
        let email = identity?.email ?? saved?.email ?? selected
        let teamID = identity?.team ?? saved?.team ?? team
        guard accounts.contains(where: { $0.id == email && $0.teams.contains { $0.id == teamID } }) else {
            throw PersonalFailure("请在设置中登录 Apple 账号并选择团队")
        }
        if let existing = AppOperations.installed(for: id) {
            guard let old = AppOperations.currentIdentity(for: existing), old.teams == [teamID],
                old.applicationIdentifier == teamID + "." + id
            else {
                throw PersonalFailure("已有签名身份不同或无法验证，请先配置独立 Bundle ID")
            }
        }
        let access = SourceAccessManager.shared
        access.beginUse(app)
        defer { access.endUse(app) }
        let link = try await connectDevice(interactive: interactive)
        let device = try await link.send("inspect", bundle: id)
        if device.installed == true, device.grants?["application-identifier"] as? String != teamID + "." + id {
            throw PersonalFailure("设备上已有不同签名身份，无法覆盖")
        }
        let keys = try await material(id, name: app.name ?? id, email: email, team: teamID, link: link, fingerprint: fingerprint)
        if let ent = device.grants, !keys.identity.permits(ent) { throw PersonalFailure("新描述文件未覆盖原应用授权") }
        if let old = AppOperations.installed(for: id), let previous = AppOperations.currentIdentity(for: old) {
            let identity = SigningIdentity(
                prefix: teamID, teams: [teamID], applicationIdentifier: keys.identity.appID,
                keychainGroups: keys.identity.grants["keychain-access-groups"] as? [String] ?? [],
                appGroups: keys.identity.grants["com.apple.security.application-groups"] as? [String] ?? [])
            guard identity.canReplace(previous, bundle: id) else { throw PersonalFailure("钥匙串或共享组不兼容") }
        }
        guard AppOperations.isAllowed(app), !access.wasSuppressed(app.uuid) else { throw PersonalFailure("来源已停用") }
        var settings = options
        settings.signingOption = .default
        let handler = SigningHandler(app: app, options: settings)
        handler.personal = keys
        do {
            try await handler.copy()
            try await handler.modify()
        } catch {
            try? await handler.clean()
            throw error
        }
        guard let output = AppOperations.signedResult(for: app), output.identifier == id,
            output.uuid == handler.outputID
        else {
            throw PersonalFailure("未找到本次签名包")
        }
        let owner = Record(
            id: id, name: app.name ?? id, email: email, team: teamID, expires: keys.identity.expiry,
            package: output.uuid, fingerprint: keys.fingerprint)
        if let uuid = output.uuid { defaults.set(try JSONEncoder().encode(owner), forKey: "personal.package." + uuid) }
        return output
    }

    private func owner(_ uuid: String?) -> Record? {
        guard let uuid, let data = defaults.data(forKey: "personal.package." + uuid) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    func requiresDirect(_ uuid: String?) -> Bool { owner(uuid) != nil }

    func updateIdentity(for app: Signed) -> (SourceSigningChoice.PersonalIdentity, Data)? {
        guard let record = owner(app.uuid), record.package == app.uuid, record.id == app.identifier,
              let fingerprint = record.fingerprint, fingerprint.count == 32,
              accounts.contains(where: { $0.id == record.email && $0.teams.contains { $0.id == record.team } })
        else { return nil }
        return (.init(email: record.email, team: record.team), fingerprint)
    }

    func hasValidPackage(_ uuid: String?) -> Bool {
        guard let record = owner(uuid) else { return false }
        return record.expires > Date()
    }

    func installed(_ app: any AppInfoPresentable) {
        guard var record = owner(app.uuid), app.identifier == record.id else { return }
        record.automatic = records[record.id]?.automatic ?? true
        if records[record.id]?.package != record.package { save(record) }
    }

    func stopManaging(_ id: String) {
        records.removeValue(forKey: id)
        defaults.set(try? JSONEncoder().encode(records), forKey: "personal.records")
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["personal.expiry." + id])
    }

    var isPersonalCopy: Bool { Bundle.main.bundleIdentifier?.hasPrefix("com.signos.personal.") == true }

    /// A personal copy has its own sandbox, URL scheme, keychain and OTA identity.
    func signSelf() async {
        guard !busy, configured, AutoSignManager.shared.currentJob == nil else {
            message = "请等待其他任务结束"
            return
        }
        let email = selected
        let teamID = team
        let id = "com.signos.personal." + teamID.lowercased()
        guard !isPersonalCopy || Bundle.main.bundleIdentifier == id else {
            message = "请选用原来的团队"
            return
        }
        busy = true
        defer { busy = false }
        message = "正在准备 SignOs 个人版…"
        do {
            let link = try await connectDevice(interactive: true)
            let existing = try await link.send("inspect", bundle: id)
            if existing.installed == true && existing.grants?["application-identifier"] as? String != teamID + "." + id
            {
                throw PersonalFailure("个人版的设备签名身份不匹配")
            }
            let keys = try await material(id, name: "SignOs Personal", email: email, team: teamID, link: link)
            if existing.installed == true {
                guard let ent = existing.grants, keys.identity.permits(ent) else {
                    throw PersonalFailure("个人版身份不兼容，无法覆盖")
                }
            }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: work) }
            let archive = try await Task.detached {
                let payload = work.appendingPathComponent("Payload")
                let app = payload.appendingPathComponent("SignOs.app")
                try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: app)
                let url = app.appendingPathComponent("Info.plist")
                guard let info = NSMutableDictionary(contentsOf: url) else { throw PersonalFailure("无法读取 SignOs 信息") }
                info["CFBundleIdentifier"] = id
                info["CFBundleDisplayName"] = "SignOs 个人版"
                info["CFBundleURLTypes"] = [["CFBundleURLName": id, "CFBundleURLSchemes": ["signospersonal"]]]
                info["BGTaskSchedulerPermittedIdentifiers"] = [id + ".userTask.*"]
                try info.write(to: url)
                try keys.sign(app)
                let file = work.appendingPathComponent("SignOs.ipa")
                try Zip.zipFiles(
                    paths: [payload], zipFilePath: file, password: nil, compression: .BestSpeed, progress: nil)
                return file
            }.value
            _ = try await link.send("install", bundle: id, fields: ["archive": archive.path, "job": UUID().uuidString])
            message = "已安装个人版，请打开个人版并登录相同团队，导入配对文件后开启自身续签。"
        } catch { message = error.localizedDescription }
    }

    func bindSelf() throws {
        guard isPersonalCopy, configured, let id = Bundle.main.bundleIdentifier,
            let path = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let profile = PersonalProfile(try Data(contentsOf: path)), profile.team == team,
            profile.appID == team + "." + id
        else { throw PersonalFailure("当前安装身份与账号不符") }
        let expires = max(profile.expiry, records[id]?.expires ?? .distantPast)
        save(Record(id: id, name: "SignOs 个人版", email: selected, team: team, expires: expires))
        message = "已开启自身续签"
    }

    func checkAutomatically() async -> Bool {
        guard !busy, DirectInstallation.shared.waiting == nil, RemotePairingInstallation.shared.waiting == nil,
            isAutoRenewEnabled,
            !defaults.bool(forKey: "SignOs.biometricLock"),
            !due.isEmpty, Date().timeIntervalSince(lastCheck) > 3600
        else { return true }
        let apps = due.filter(\.automatic)
        guard !apps.isEmpty else { return true }
        lastCheck = Date()
        let ok = await renew(apps, interactive: false)
        if !ok {
            AutoUpdateManager.shared.notify(title: "个人签名需要处理", body: message, identifier: "personal.attention")
        }
        return ok
    }

    @discardableResult
    func renew(_ targets: [Record], interactive: Bool) async -> Bool {
        guard !busy, !DirectInstallation.shared.installing, !RemotePairingInstallation.shared.installing,
            AutoSignManager.shared.currentJob == nil,
            DirectInstallation.shared.waiting == nil, RemotePairingInstallation.shared.waiting == nil
        else {
            message = "有其他任务正在处理"
            return false
        }
        guard !targets.isEmpty else {
            message = "没有需要续签的应用"
            return true
        }
        busy = true
        defer { busy = false }
        var errors: [String] = []
        var count = 0
        do {
            let link = try await connectDevice(interactive: interactive)
            for var record in targets {
                try Task.checkCancellation()
                message = "正在续签 " + record.name
                do {
                    let expiry = try await renewOne(record, link: link)
                    record.expires = expiry
                    record.lastRefresh = Date()
                    record.issue = nil
                    ActivityLog.shared.log(.renewed, app: record.name)
                    count += 1
                } catch {
                    record.issue = error.localizedDescription
                    errors.append(record.name + "：" + error.localizedDescription)
                    ActivityLog.shared.log(.failed, app: record.name, detail: error.localizedDescription)
                }
                save(record)
            }
        } catch { errors.append(error.localizedDescription) }
        message = (["续签成功 \(count)/\(targets.count)"] + errors).joined(separator: "\n")
        return count == targets.count
    }

    private func renewOne(_ record: Record, link: DeviceConnection) async throws -> Date {
        let id = record.id
        let app = record.package.flatMap { uuid in
            AppOperations.packages().first { $0.uuid == uuid && $0.identifier == id }
        }
        let access = SourceAccessManager.shared
        if let app {
            guard !access.hasActiveApplication(id), AppOperations.isAllowed(app), requiresDirect(app.uuid),
                AppOperations.signingOptions(for: app).appIdentifier == id
            else { throw PersonalFailure("应用正在处理，或来源、签名身份已变化") }
            access.beginUse(app)
        } else if id != Bundle.main.bundleIdentifier || !isPersonalCopy {
            throw PersonalFailure("原签名包不存在，请重新导入并签名")
        }
        defer { if let app { access.endUse(app) } }
        guard accounts.contains(where: { $0.id == record.email && $0.teams.contains { $0.id == record.team } }) else {
            throw PersonalFailure("请重新登录原签名账号")
        }
        let current = try await link.send("inspect", bundle: id)
        func matching(_ response: PersonalReply) -> [PersonalProfile] {
            (response.profiles ?? []).compactMap(PersonalProfile.init).filter {
                $0.matches(team: record.team, bundle: id, device: link.udid)
            }
        }
        guard current.installed == true, let ent = current.grants,
            let old = matching(current).filter({ profile in
                guard profile.permits(ent) else { return false }
                if let fingerprint = record.fingerprint {
                    return profile.certificates.contains { Data(SHA256.hash(data: $0)) == fingerprint }
                }
                return true
            }).max(by: { $0.expiry < $1.expiry })
        else {
            throw PersonalFailure("无法核对已安装身份或描述文件，请完整重签")
        }
        if record.fingerprint != nil, old.expiry > record.expires, old.expiry > Date() {
            // A previous attempt may have been interrupted after installation.
            return old.expiry
        }
        try Task.checkCancellation()
        let response = try await PersonalBridge.request(
            "renew", ["email": record.email, "team": record.team, "bundle": id])
        guard let raw = response.profile, let fresh = PersonalProfile(raw),
            fresh.matches(team: record.team, bundle: id, device: link.udid),
            fresh.canExtend(old, installed: ent)
        else {
            throw PersonalFailure("新授权未延长有效期或签名不兼容，请稍后重试或完整重签")
        }
        try Task.checkCancellation()
        if let app, !AppOperations.isAllowed(app) || access.wasSuppressed(app.uuid) { throw PersonalFailure("来源已停用") }
        let verified = try await link.send("refresh", bundle: id, fields: ["profile": raw.base64EncodedString()])
        guard matching(verified).contains(where: { $0.id == fresh.id && $0.expiry == fresh.expiry }),
            let after = verified.grants, fresh.permits(after)
        else { throw PersonalFailure("未确认新描述文件，请重新检查") }
        return fresh.expiry
    }
}

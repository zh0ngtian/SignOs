// Production queue processing with controlled signing/archive/install boundaries.
import Foundation
import CoreData
import Combine
import UIKit
import SafariServices
import Darwin

protocol AppInfoPresentable {
    var uuid: String? { get }; var identifier: String? { get }; var name: String? { get }; var isSigned: Bool { get }
    var originalIdentifier: String? { get }
    var date: Date? { get }
}
extension AppInfoPresentable { var originalIdentifier: String? { nil }; var date: Date? { nil } }
@objc(Signed) final class Signed: NSManagedObject, AppInfoPresentable {
    var originalIdentifier: String?
    @NSManaged var uuid: String?; @NSManaged var identifier: String?; @NSManaged var name: String?
    @NSManaged var date: Date?; @NSManaged var version: String?
    var isSigned: Bool { true }
    static func fetchRequest() -> NSFetchRequest<Signed> { NSFetchRequest(entityName: "Signed") }
}
@objc(Imported) final class Imported: NSManagedObject, AppInfoPresentable {
    @NSManaged var uuid: String?; @NSManaged var identifier: String?; @NSManaged var name: String?
    var isSigned: Bool { false }
    static func fetchRequest() -> NSFetchRequest<Imported> { NSFetchRequest(entityName: "Imported") }
}
final class CertificatePair: NSObject {
    var uuid = "certificate"; var revoked = false; var expiration: Date?; var isDefault = false
}
struct Metadata { let sourceVersionID: String }
@MainActor final class Storage {
    static let shared = Storage()
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    var metadata: [String: Metadata] = [:]
    var cleaned: [String] = []
    var protected: [String] = []
    init() {
        let model = NSManagedObjectModel()
        model.entities = [("Signed", ["uuid", "identifier", "name", "version", "date"]),
                          ("Imported", ["uuid", "identifier", "name"])].map { name, keys in
            let entity = NSEntityDescription(); entity.name = name; entity.managedObjectClassName = name
            entity.properties = keys.map { key in
                let property = NSAttributeDescription(); property.name = key
                property.attributeType = key == "date" ? .dateAttributeType : .stringAttributeType
                property.isOptional = true; return property
            }
            return entity
        }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
    }
    func sourceMetadata(for app: AppInfoPresentable) -> Metadata? { app.uuid.flatMap { metadata[$0] } }
    func sourceMetadata(for uuid: String) -> Metadata? { metadata[uuid] }
    func finishInstallCleanup(for app: AppInfoPresentable) { cleaned.append(app.uuid!) }
    func protectPackagesAwaitingInstallation(for app: AppInfoPresentable) { protected.append(app.uuid!) }
    func getCertificate(from app: AppInfoPresentable) -> CertificatePair? { AppOperations.baselineCertificates[app.uuid ?? ""] }
    func getAllCertificates() -> [CertificatePair] { [] }
    func getCertificate(for index: Int) -> CertificatePair? { nil }
}
struct Options { enum SigningOption { case `default`, adhoc }; var signingOption = SigningOption.adhoc; var appIdentifier: String?; var appName: String?; var originalIdentifier: String?; var post_installAppAfterSigned = false }
@MainActor final class OptionsManager { static let shared = OptionsManager(); var options = Options() }
@MainActor enum AppOperations {
    static var disabled = Set<String>()
    static var availableSourceCertificate: CertificatePair?
    static var directBaselines: [String: Signed] = [:]
    static var directChoices: [SourceSigningChoice]? = nil
    static var baselineCertificates: [String: CertificatePair] = [:]
    static func isAllowed(_ app: AppInfoPresentable) -> Bool { !disabled.contains(app.uuid ?? "") }
    static func packages() -> [any AppInfoPresentable] { [] }
    static func signedResult(for app: AppInfoPresentable) -> Signed? {
        guard let input = app.uuid, let output = SourceAccessManager.shared.signedResults[input] else { return nil }
        return (try? Storage.shared.context.fetch(Signed.fetchRequest()))?.first { $0.uuid == output }
    }
    static func resumeDeferredUpdates() {}
    static func certificate(for app: AppInfoPresentable, targetIdentifier: String? = nil) -> CertificatePair? {
        if let uuid = app.uuid, let cert = baselineCertificates[uuid] { return cert }
        return CertificatePair()
    }
    static func sourceCertificate(uuid: String) -> CertificatePair? {
        (Array(baselineCertificates.values) + [availableSourceCertificate].compactMap { $0 })
            .first { $0.uuid == uuid && !$0.revoked && ($0.expiration ?? .distantFuture) > Date() }
    }
    static func directImportBaseline(for app: AppInfoPresentable) -> (any AppInfoPresentable)? {
        guard let id = app.identifier else { return nil }
        return directBaselines[id]
    }
    static func directImportSigningChoices(for app: AppInfoPresentable, respectAutoSign: Bool = true) -> [SourceSigningChoice]? {
        guard (!respectAutoSign || AutoSignManager.shared.isAutoSignEnabled), directImportBaseline(for: app) == nil else { return nil }
        return directChoices
    }
    static func signingError(for app: AppInfoPresentable, certificate: CertificatePair?, targetIdentifier: String? = nil) -> String? { nil }
}
@MainActor final class SourceAccessManager {
    static let shared = SourceAccessManager()
    var signedResults: [String: String] = [:]
    var suppressed = Set<String>()
    func wasSuppressed(_ uuid: String?) -> Bool { uuid.map(suppressed.contains) ?? false }
    func cleanupDeletedSubscriptions() {}
    func beginUse(_ app: AppInfoPresentable) {}
    func hasActiveApplication(_ identifier: String) -> Bool { false }
    func endUse(_ app: AppInfoPresentable) {}
}
@MainActor final class UpdateManager {
    static let shared = UpdateManager()
    func dismissUpdate(withLocalUUID: String) {}
    func sourceAvailabilityChanged(localApps: [any AppInfoPresentable]? = nil) {}
}
@MainActor enum FR {
    static var signCalls = 0; static var completion: ((Error?) -> Void)?
    static var lastOptions: Options?
    static var lastCertificate: CertificatePair?
    static func signPackageFile(_ app: AppInfoPresentable, using: Options, icon: String?, certificate: CertificatePair?, completion: @escaping (Error?) -> Void) {
        signCalls += 1; self.completion = completion; lastOptions = using
        lastCertificate = certificate
    }
}
@MainActor final class AutoUpdateManager {
    static let shared = AutoUpdateManager()
    func notify(title: String, body: String, identifier: String, category: String? = nil) {}
    func updateBadgeFromState() {}
}
@MainActor final class ActivityLog {
    enum Kind { case failed, renewed, updated, installed }
    static let shared = ActivityLog()
    func log(_ kind: Kind, app: String, detail: String? = nil) {}
}
@MainActor final class InstallPackageRetention {
    static let shared = InstallPackageRetention()
    func schedule(for uuid: String, signed: [String], imported: [String]) {}
}
final class InstallerStatusViewModel { enum Status { case none, completed, broken }; @Published var status = Status.none; init(isIdevice: Bool) {} }
@MainActor final class ArchiveHandler {
    static var fastestCompressionOverride = false
    static var entered: [String] = []; static var waiting: CheckedContinuation<Void, Never>?
    let app: AppInfoPresentable
    init(app: AppInfoPresentable, viewModel: InstallerStatusViewModel) { self.app = app }
    func move() async throws {
        precondition(Self.waiting == nil, "Update All must not run concurrent installers")
        Self.entered.append(app.uuid!)
        await withCheckedContinuation { Self.waiting = $0 }
    }
    func archive() async throws -> URL { URL(fileURLWithPath: "/fixture.ipa") }
    static func finish() { let continuation = waiting; waiting = nil; continuation!.resume() }
}
@MainActor final class PersonalSigning {
    static let shared = PersonalSigning()
    var automatic = false
    var selectedIdentity: SourceSigningChoice.PersonalIdentity?
    var receivedIdentity: SourceSigningChoice.PersonalIdentity?
    var owners: [String: (SourceSigningChoice.PersonalIdentity, Data)] = [:]
    var receivedFingerprint: Data?
    func updateIdentity(for app: Signed) -> (SourceSigningChoice.PersonalIdentity, Data)? {
        owners[app.uuid!]
    }
    func hasValidPackage(_ uuid: String?) -> Bool { owners[uuid ?? ""] != nil }
    var lastAppIdentifier: String?
    var nextSignedResult: Signed?
    var personalSignCalls = 0
    var lastInteractive = false
    func usesAccount(_ id: String) -> Bool { automatic }
    func sign(_ app: AppInfoPresentable, options: Options, explicit: Bool, interactive: Bool,
              identity: SourceSigningChoice.PersonalIdentity? = nil, fingerprint: Data? = nil) async throws -> Signed {
        receivedFingerprint = fingerprint
        precondition(interactive, "Interactive signing must supply interactive == true")
        personalSignCalls += 1
        lastInteractive = interactive
        receivedIdentity = identity
        lastAppIdentifier = options.appIdentifier ?? app.identifier
        if let result = nextSignedResult {
            nextSignedResult = nil
            return result
        }
        throw NSError(domain: "fixture.personal", code: 1)
    }
    func requiresDirect(_ uuid: String?) -> Bool { uuid == "personal" || uuid == "personal-rp" || owners[uuid ?? ""] != nil }
    func installsViaRemotePairing(for method: Int) -> Bool { method == 1 }
    func installed(_ app: AppInfoPresentable) { confirmed.append(app.uuid!) }
    var confirmed: [String] = []
}
@MainActor final class DirectInstallation {
    static let shared = DirectInstallation()
    var attempts = 0
    func install(_ package: URL, app: AppInfoPresentable, interactive: Bool) async throws {
        attempts += 1
        if attempts == 1 { throw NSError(domain: "disconnected", code: 1) }
    }
}
@MainActor final class RemotePairingInstallation {
    static let shared = RemotePairingInstallation()
    var installedUUIDs: [String] = []
    func install(_ package: URL, app: AppInfoPresentable, interactive: Bool) async throws {
        if let uuid = app.uuid { installedUUIDs.append(uuid) }
    }
}
final class InstallationProxy {
    init(viewModel: InstallerStatusViewModel) {}
    func install(at url: URL, suspend: Bool) async throws {}
}
@MainActor final class ServerInstaller {
    let id = UUID()
    var packageUrl: URL?; var pageEndpoint = URL(string: "https://example.com")!; var iTunesLink = "https://example.com"
    init(app: Signed, viewModel: InstallerStatusViewModel) throws {}
    func getServerMethod() -> Int { 0 }
}
@MainActor final class InstallationBrowserPresentation {
    init(url: URL, viewModel: InstallerStatusViewModel, onDismiss: @escaping () -> Void) {}
    func present(from controller: UIViewController) {}
}
extension UIApplication { static func topViewController() -> UIViewController? { nil } }

@main struct AutoSignManagerRegression {
    @MainActor static func main() async throws {
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(5)
            while !condition() { precondition(Date() < deadline, "Queue timed out"); try await Task.sleep(nanoseconds: 1_000_000) }
        }
        func signed(_ uuid: String, identifier: String = "fixture.app") -> Signed {
            let app = Signed(context: Storage.shared.context)
            app.uuid = uuid; app.identifier = identifier; app.name = uuid; app.date = Date(); app.version = "2"
            return app
        }
        UserDefaults.standard.set(1, forKey: "Feather.installationMethod")
        UserDefaults.standard.set(false, forKey: "SignOs.installChargingOnly")
        UserDefaults.standard.set(false, forKey: "SignOs.autoSignEnabled")
        let manager = AutoSignManager.shared
        let first = signed("first"), second = signed("second", identifier: "fixture.second")
        Storage.shared.metadata["first"] = Metadata(sourceVersionID: "source|first|2")
        Storage.shared.metadata["second"] = Metadata(sourceVersionID: "source|second|2")
        manager.enqueueInstall(app: first); manager.enqueueInstall(app: first); manager.enqueueInstall(app: second)
        precondition(manager.queue.count == 2, "Repeated Update All must deduplicate queued installs")
        try await waitUntil { ArchiveHandler.entered.count == 1 }
        precondition(manager.currentJob?.appUUID == "first" && manager.queue.count == 1 && FR.signCalls == 0)
        manager.enqueueInstall(app: first)
        precondition(manager.queue.count == 1, "Repeated click during installation must not enqueue it again")
        ArchiveHandler.finish()
        try await waitUntil { ArchiveHandler.entered.count == 2 }
        precondition(manager.currentJob?.appUUID == "second" && FR.signCalls == 0)
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(Storage.shared.cleaned == ["first", "second"])
        precondition(Storage.shared.protected == ["first", "second"], "Direct installs register durable package protection before preparing archives")
        precondition(manager.confirmedInstallUUIDs == ["first", "second"])

        let imported = Imported(context: Storage.shared.context)
        imported.uuid = "imported"; imported.identifier = "fixture.imported"; imported.name = "imported"
        Storage.shared.metadata["imported"] = Metadata(sourceVersionID: "source|imported|2")
        manager.enqueue(app: imported, reason: .autoUpdate, force: true)
        manager.enqueue(app: imported, reason: .autoUpdate, force: true)
        try await waitUntil { FR.completion != nil }
        precondition(FR.signCalls == 1, "Downloaded imports sign once even when Auto-Sign is off")
        let produced = signed("produced", identifier: "fixture.imported")
        Storage.shared.metadata["produced"] = Storage.shared.metadata["imported"]
        manager.enqueueInstall(app: produced)
        precondition(manager.queue.isEmpty, "Signed result of an in-flight job must not be installed twice")
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { ArchiveHandler.entered.count == 3 }
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        precondition(ArchiveHandler.entered == ["first", "second", "produced"] && FR.signCalls == 1)
        let interrupted = Imported(context: Storage.shared.context)
        interrupted.uuid = "interrupted"; interrupted.identifier = "fixture.interrupted"; interrupted.name = "interrupted"
        let queued = signed("cancelled-queue", identifier: "fixture.cancelled")
        let unaffected = signed("unaffected", identifier: "fixture.unaffected")
        manager.enqueue(app: interrupted, force: true)
        try await waitUntil { FR.completion != nil }
        manager.enqueueInstall(app: queued); manager.enqueueInstall(app: unaffected)
        manager.cancelPending { $0.uuid == interrupted.uuid || $0.uuid == queued.uuid }
        precondition(manager.queue.map(\.appUUID) == [unaffected.uuid!])
        _ = signed("late-result", identifier: "fixture.interrupted")
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { ArchiveHandler.entered.count == 4 }
        precondition(ArchiveHandler.entered.last == "unaffected", "Interrupted signing must not install or resume, including after reenabling")
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        precondition(!ArchiveHandler.entered.contains("late-result") && !ArchiveHandler.entered.contains("cancelled-queue"))
        let preferences = AppBundleIdentifierPreferences.shared
        preferences.save("fixture.personal", for: imported.identifier!)
        manager.enqueueImported(uuid: imported.uuid!, force: true)
        try await waitUntil { FR.completion != nil }
        precondition(FR.lastOptions?.appIdentifier == "fixture.personal", "Automatic imports use the saved per-app identity")
        precondition(FR.lastOptions?.originalIdentifier == imported.identifier)
        manager.cancelPending { $0.uuid == imported.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }
        manager.cloneApp(app: imported)
        try await waitUntil { FR.completion != nil }
        let cloneOptions = FR.lastOptions!
        precondition(cloneOptions.appIdentifier != imported.identifier)
        precondition(cloneOptions.originalIdentifier == cloneOptions.appIdentifier, "A clone owns an independent persistent preference")
        let clone = signed("clone-baseline", identifier: cloneOptions.appIdentifier!)
        clone.originalIdentifier = cloneOptions.originalIdentifier
        let cloneUpdate = AppOperations.signingOptions(for: imported, updating: clone)
        precondition(cloneUpdate.appIdentifier == clone.identifier, "Updating a clone does not use its parent's preference")
        preferences.save("fixture.personal.clone", for: clone.originalIdentifier!)
        let customizedClone = AppOperations.signingOptions(for: clone)
        precondition(customizedClone.appIdentifier == "fixture.personal.clone")
        precondition(AppOperations.signingOptions(for: imported).appIdentifier == "fixture.personal")
        let customized = signed("customized-baseline", identifier: "fixture.personal")
        customized.originalIdentifier = imported.identifier
        precondition(AppOperations.signingOptions(for: customized).appIdentifier == "fixture.personal", "Manual re-signing keeps the original preference key")
        // A new installation starts with the IPA identity, even after a custom signature or failed attempt.
        let sourceID = imported.identifier!
        precondition(AppOperations.sourceInstallIdentifier(for: nil, sourceIdentifier: sourceID) == sourceID)
        precondition(AppOperations.sourceInstallIdentifier(for: customized, sourceIdentifier: "fixture.catalog") == sourceID)
        precondition(AppOperations.sourceInstallIdentifier(for: imported, sourceIdentifier: "fixture.catalog") == sourceID)
        precondition(AppOperations.sourceInstallIdentifier(for: signed("legacy-copy", identifier: "fixture.copy"),
                                                            sourceIdentifier: sourceID) == sourceID)
        preferences.save(imported.identifier!, for: imported.identifier!)
        precondition(AppOperations.signingOptions(for: customized).appIdentifier == imported.identifier, "Reset applies even when the input is a custom signed package")
        manager.cancelPending { $0.uuid == imported.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }

        manager.enqueue(app: customized, reason: .renewal, certificate: CertificatePair(), force: true)
        try await waitUntil { FR.completion != nil }
        precondition(manager.currentJob?.appIdentifier == customized.identifier && FR.lastOptions?.appIdentifier == customized.identifier,
                     "Renewal keeps the installed Bundle ID after resetting the signing preference")
        manager.cancelPending { $0.uuid == customized.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }

        // Follow the source manual-sign handoff with Auto-Sign and the global post-install option off.
        let sourceImport = Imported(context: Storage.shared.context)
        sourceImport.uuid = "source-input"; sourceImport.identifier = "fixture.source"; sourceImport.name = "Source App"
        var draft = Options(); draft.appIdentifier = "fixture.unrelated.global.rule"
        let originalOptions = try ManualSigningFlow.prepare(draft, for: sourceImport, purpose: .sourceInstall)
        precondition(originalOptions.appIdentifier == sourceImport.identifier, "Source signing defaults to the original ID")
        precondition(preferences.configuredIdentifier(for: "fixture.source") == nil, "Signing does not create a preference outside source settings")
        preferences.save("fixture.source.personal", for: "fixture.source")
        let prepared = try ManualSigningFlow.prepare(draft, for: sourceImport, purpose: .sourceInstall)
        precondition(!prepared.post_installAppAfterSigned)
        precondition(prepared.appIdentifier == "fixture.source.personal" && prepared.originalIdentifier == "fixture.source")
        precondition(AppBundleIdentifierPreferences().identifier(for: "fixture.source") == prepared.appIdentifier, "Source signing reads the persisted source setting")
        precondition(AppInventory.applications([sourceImport])[0].id == prepared.appIdentifier)
        preferences.save("fixture..broken", for: "fixture.source")
        do { _ = try ManualSigningFlow.prepare(draft, for: sourceImport, purpose: .sourceInstall); preconditionFailure("Invalid stored IDs must not start signing") }
        catch {}
        preferences.save(prepared.appIdentifier!, for: "fixture.source")
        do { _ = try ManualSigningFlow.installationResult(for: sourceImport, options: prepared, purpose: .sourceInstall); preconditionFailure("Missing output must not use an older package") }
        catch {}
        let sourceOutput = signed("source-output", identifier: prepared.appIdentifier!)
        sourceOutput.originalIdentifier = prepared.originalIdentifier
        SourceAccessManager.shared.signedResults[sourceImport.uuid!] = sourceOutput.uuid!
        let grouped = AppInventory.applications([sourceImport, sourceOutput])
        precondition(grouped.count == 1 && grouped[0].packages.count == 2 && grouped[0].latestSigned?.uuid == sourceOutput.uuid, "The original input belongs to the target app without another pending card")
        let originalSigned = signed("original-identity", identifier: "fixture.source")
        precondition(AppInventory.applications([sourceImport, sourceOutput, originalSigned, clone]).count == 3, "Different signed identities and clones stay independent")
        var temporary = prepared; temporary.appIdentifier = "fixture.temporary"
        _ = try ManualSigningFlow.prepare(temporary, for: sourceImport, purpose: .sign)
        precondition(preferences.identifier(for: "fixture.source") == prepared.appIdentifier, "Ordinary signing does not change the saved source setting")
        let manualResult = try ManualSigningFlow.installationResult(for: sourceImport, options: prepared, purpose: .sign)
        precondition(manualResult == nil, "Ordinary manual signing honors its post-install setting")
        do { _ = try ManualSigningFlow.installationResult(for: sourceImport, options: temporary, purpose: .sourceInstall); preconditionFailure("Wrong target must not install") }
        catch {}
        SourceAccessManager.shared.suppressed.insert(sourceImport.uuid!)
        let suppressedResult = try ManualSigningFlow.installationResult(for: sourceImport, options: prepared, purpose: .sourceInstall)
        precondition(suppressedResult == nil, "A disabled then reenabled source cannot resume the cancelled handoff")
        SourceAccessManager.shared.suppressed.removeAll()
        AppOperations.disabled.insert(sourceOutput.uuid!)
        let disabledResult = try ManualSigningFlow.installationResult(for: sourceImport, options: prepared, purpose: .sourceInstall)
        precondition(disabledResult == nil)
        AppOperations.disabled.removeAll()
        let result = try ManualSigningFlow.installationResult(for: sourceImport, options: prepared, purpose: .sourceInstall)!
        let previousCalls = FR.signCalls
        manager.enqueueInstall(app: result)
        try await waitUntil { ArchiveHandler.entered.last == sourceOutput.uuid }
        precondition(manager.currentJob?.appUUID == sourceOutput.uuid && manager.currentJob?.appIdentifier == prepared.appIdentifier && FR.signCalls == previousCalls, "Install the exact custom-ID output without signing again")
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        preferences.save("fixture.source.next", for: "fixture.source")
        let moved = AppInventory.applications([sourceImport, sourceOutput])
        precondition(moved.count == 2 && moved.first { $0.id == "fixture.source.next" }?.latestSigned == nil, "A changed preference must not move the existing signature to another bundle ID")
        UserDefaults.standard.set(0, forKey: "Feather.installationMethod")
        let personal = signed("personal", identifier: "fixture.personal")
        manager.enqueueInstall(app: personal)
        try await waitUntil { ArchiveHandler.entered.last == "personal" }
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        precondition(DirectInstallation.shared.attempts == 1 && PersonalSigning.shared.confirmed.isEmpty)
        precondition(!Storage.shared.cleaned.contains("personal") && !manager.confirmedInstallUUIDs.contains("personal"))
        manager.enqueueInstall(app: personal)
        try await waitUntil { ArchiveHandler.waiting != nil }
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        precondition(PersonalSigning.shared.confirmed == ["personal"] && Storage.shared.cleaned.last == "personal")

        UserDefaults.standard.set(1, forKey: "Feather.installationMethod")
        let personalRP = signed("personal-rp", identifier: "fixture.personal.rp")
        let directAttemptsBefore = DirectInstallation.shared.attempts
        manager.enqueueInstall(app: personalRP)
        try await waitUntil { ArchiveHandler.waiting != nil }
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        precondition(DirectInstallation.shared.attempts == directAttemptsBefore, "Personal app under Remote Pairing mode must not fall back to Lockdown")
        precondition(RemotePairingInstallation.shared.installedUUIDs.last == "personal-rp")
        precondition(PersonalSigning.shared.confirmed == ["personal", "personal-rp"] && Storage.shared.cleaned.last == "personal-rp")

        let newApp = Imported(context: Storage.shared.context)
        newApp.uuid = "new-source-app"; newApp.identifier = "fixture.new"; newApp.name = "New Source App"
        Storage.shared.metadata[newApp.uuid!] = Metadata(sourceVersionID: "source|new|1")
        manager.isAutoSignEnabled = true
        PersonalSigning.shared.automatic = true
        let certificate = CertificatePair(); certificate.uuid = "chosen"
        AppOperations.availableSourceCertificate = certificate
        manager.enqueueImported(uuid: newApp.uuid!, signingChoice: .localCertificate(certificate.uuid))
        try await waitUntil { FR.completion != nil }
        precondition(FR.lastCertificate === certificate && PersonalSigning.shared.receivedIdentity == nil)
        manager.cancelPending { $0.uuid == newApp.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }
        let signCalls = FR.signCalls

        manager.enqueueImported(uuid: newApp.uuid!, signingChoice: .localCertificate("removed"))
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(FR.signCalls == signCalls && PersonalSigning.shared.receivedIdentity == nil)
        precondition(manager.installErrors[newApp.identifier!] != nil)

        PersonalSigning.shared.automatic = false
        let chosenAccount = SourceSigningChoice.PersonalIdentity(email: "fixture@example.com", team: "FIXTURE")
        manager.enqueueImported(uuid: newApp.uuid!, signingChoice: .personal(chosenAccount))
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(PersonalSigning.shared.receivedIdentity == chosenAccount && FR.signCalls == signCalls)
        manager.enqueueImported(uuid: newApp.uuid!, signingChoice: .downloadOnly)
        precondition(manager.queue.isEmpty)

        // A source install is explicit even with automation off. A retry must keep both choices.
        manager.isAutoSignEnabled = false
        let copyID = "fixture.new.copy"
        manager.enqueueImported(uuid: newApp.uuid!, signingChoice: .personal(chosenAccount), installIdentifier: copyID)
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(PersonalSigning.shared.lastAppIdentifier == copyID && manager.installErrors[copyID] != nil)
        AppBundleIdentifierPreferences.shared.save("fixture.new.changed", for: newApp.identifier!)
        precondition(AppOperations.sourceInstallIdentifier(for: newApp, sourceIdentifier: newApp.identifier) == newApp.identifier)
        PersonalSigning.shared.lastAppIdentifier = nil
        manager.requestSignAndInstall(app: newApp)
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(PersonalSigning.shared.lastAppIdentifier == copyID)
        precondition(AppBundleIdentifierPreferences.shared.identifier(for: newApp.identifier!) == "fixture.new.changed")
        manager.enqueueSourceInstall(app: newApp, identifier: "bad..id", choice: .localCertificate(certificate.uuid))
        precondition(manager.queue.isEmpty)
        let cached = signed("source-cached", identifier: "fixture.cached")
        AppOperations.baselineCertificates[cached.uuid!] = certificate
        manager.enqueueSourceInstall(app: cached, identifier: cached.identifier!, choice: .localCertificate(certificate.uuid))
        precondition(manager.queue.first?.installOnly == true)
        manager.cancelPending { $0.uuid == cached.uuid }
        manager.enqueueSourceInstall(app: cached, identifier: copyID, choice: .localCertificate(certificate.uuid))
        try await waitUntil { FR.completion != nil }
        precondition(FR.lastOptions?.appIdentifier == copyID && FR.lastOptions?.originalIdentifier == cached.identifier)
        precondition(FR.lastCertificate === certificate)
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }
        precondition(manager.installErrors[copyID] != nil, "Missing new output must not install the original")
        manager.enqueueSourceInstall(app: cached, identifier: copyID, choice: .localCertificate(certificate.uuid))
        try await waitUntil { FR.completion != nil }
        let copy = signed("explicit-source-copy", identifier: copyID)
        SourceAccessManager.shared.signedResults[cached.uuid!] = copy.uuid
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { ArchiveHandler.waiting != nil }
        precondition(ArchiveHandler.entered.last == copy.uuid && manager.installErrors[copyID] == nil)
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        manager.isAutoSignEnabled = true

        // Direct IPA / URL import signing choice and local baseline reuse.
        let directNew = Imported(context: Storage.shared.context)
        directNew.uuid = "direct-new"; directNew.identifier = "fixture.direct.new"; directNew.name = "Direct New"
        AppOperations.directChoices = [.personal(chosenAccount), .localCertificate(certificate.uuid)]

        // Auto-Sign disabled: neither prompts nor signs.
        manager.isAutoSignEnabled = false
        manager.enqueueImported(uuid: directNew.uuid!, allowSigningChoicePrompt: true)
        precondition(manager.pendingSigningChoices.isEmpty && manager.queue.isEmpty && manager.currentJob == nil)

        // Auto-Sign enabled with 2 choices: queues a pending choice instead of signing immediately.
        manager.isAutoSignEnabled = true
        manager.enqueueImported(uuid: directNew.uuid!, allowSigningChoicePrompt: true)
        precondition(manager.pendingSigningChoices.count == 1 && manager.nextPendingSigningChoice()?.appUUID == directNew.uuid)
        precondition(manager.queue.isEmpty && manager.currentJob == nil)

        // Cancelling leaves the imported package unsigned.
        manager.cancelPendingSigningChoice(id: directNew.uuid!)
        precondition(manager.pendingSigningChoices.isEmpty && manager.queue.isEmpty && manager.currentJob == nil)

        // Resolving with personal signing uses the chosen account interactively.
        PersonalSigning.shared.receivedIdentity = nil
        manager.enqueueImported(uuid: directNew.uuid!, allowSigningChoicePrompt: true)
        let pending = manager.nextPendingSigningChoice()!
        manager.resolvePendingSigningChoice(id: pending.id, choice: .personal(chosenAccount))
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(manager.pendingSigningChoices.isEmpty && PersonalSigning.shared.receivedIdentity == chosenAccount)

        // Resolving with local certificate uses that certificate.
        manager.enqueueImported(uuid: directNew.uuid!, allowSigningChoicePrompt: true)
        manager.resolvePendingSigningChoice(id: directNew.uuid!, choice: .localCertificate(certificate.uuid))
        try await waitUntil { FR.completion != nil }
        precondition(FR.lastCertificate === certificate)
        manager.cancelPending { $0.uuid == directNew.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }

        // Single available choice signs directly without prompting.
        let signCallsBeforeSingle = FR.signCalls
        AppOperations.directChoices = [.localCertificate(certificate.uuid)]
        manager.enqueueImported(uuid: directNew.uuid!, allowSigningChoicePrompt: true)
        precondition(manager.pendingSigningChoices.isEmpty)
        try await waitUntil { FR.completion != nil }
        precondition(FR.signCalls == signCallsBeforeSingle + 1 && FR.lastCertificate === certificate)
        manager.cancelPending { $0.uuid == directNew.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }

        // Download-only (neither personal nor local cert available) neither prompts nor signs.
        let signCallsBeforeDownloadOnly = FR.signCalls
        AppOperations.directChoices = [.downloadOnly]
        manager.enqueueImported(uuid: directNew.uuid!, allowSigningChoicePrompt: true)
        precondition(manager.pendingSigningChoices.isEmpty && manager.queue.isEmpty && FR.signCalls == signCallsBeforeDownloadOnly)

        // Existing local signed package (local certificate): does NOT prompt and reuses previous certificate.
        AppOperations.directChoices = [.personal(chosenAccount), .localCertificate(certificate.uuid)]
        let existingCert = CertificatePair(); existingCert.uuid = "existing-cert"
        let existingCertApp = signed("existing-cert-signed", identifier: "fixture.direct.cert")
        AppOperations.directBaselines["fixture.direct.cert"] = existingCertApp
        AppOperations.baselineCertificates[existingCertApp.uuid!] = existingCert
        let directCertUpdate = Imported(context: Storage.shared.context)
        directCertUpdate.uuid = "direct-cert-update"; directCertUpdate.identifier = "fixture.direct.cert"; directCertUpdate.name = "Direct Cert"
        PersonalSigning.shared.automatic = false
        manager.enqueueImported(uuid: directCertUpdate.uuid!, allowSigningChoicePrompt: true)
        precondition(manager.pendingSigningChoices.isEmpty, "Existing local signed package must not prompt")
        try await waitUntil { FR.completion != nil }
        precondition(FR.lastCertificate === existingCert)
        manager.cancelPending { $0.uuid == directCertUpdate.uuid }
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }

        // Existing local signed package (personal signing): does NOT prompt and reuses personal signing interactively.
        let existingPersonalApp = signed("existing-personal-signed", identifier: "fixture.direct.personal")
        AppOperations.directBaselines["fixture.direct.personal"] = existingPersonalApp
        let digest = Data(repeating: 7, count: 32)
        PersonalSigning.shared.owners[existingPersonalApp.uuid!] = (chosenAccount, digest)
        let directPersonalUpdate = Imported(context: Storage.shared.context)
        directPersonalUpdate.uuid = "direct-personal-update"; directPersonalUpdate.identifier = "fixture.direct.personal"; directPersonalUpdate.name = "Direct Personal"
        OptionsManager.shared.options.signingOption = .default
        PersonalSigning.shared.automatic = true
        PersonalSigning.shared.receivedIdentity = nil
        let personalCallsBefore = PersonalSigning.shared.personalSignCalls
        manager.enqueueImported(uuid: directPersonalUpdate.uuid!, allowSigningChoicePrompt: true)
        precondition(manager.pendingSigningChoices.isEmpty, "Existing local personal signed package must not prompt")
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(PersonalSigning.shared.personalSignCalls == personalCallsBefore + 1
            && PersonalSigning.shared.receivedIdentity == chosenAccount
            && PersonalSigning.shared.lastInteractive)

        // Both copies exist. The original ID preference and the current account have changed.
        let original = "fixture.lab", custom = "fixture.lab-yzt"
        let old = signed("lab-personal", identifier: custom)
        old.originalIdentifier = original
        let other = signed("lab-distribution", identifier: original)
        AppOperations.baselineCertificates[other.uuid!] = certificate
        let personalSigner = PersonalSigning.shared
        personalSigner.owners[old.uuid!] = (chosenAccount, digest)
        personalSigner.selectedIdentity = .init(email: "another@example.invalid", team: "OTHER")
        personalSigner.automatic = false
        preferences.save(original, for: original)
        let incoming = Imported(context: Storage.shared.context)
        incoming.uuid = "lab-import"; incoming.identifier = original
        let beforeUpdate = FR.signCalls
        let installedBefore = ArchiveHandler.entered.count
        OptionsManager.shared.options.signingOption = .adhoc
        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: old.uuid!, force: true)
        precondition(manager.queue.first?.options?.signingOption == .default)
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(personalSigner.lastAppIdentifier == custom && personalSigner.receivedIdentity == chosenAccount)
        precondition(personalSigner.receivedFingerprint == digest && manager.installErrors[custom] != nil)
        precondition(FR.signCalls == beforeUpdate && ArchiveHandler.entered.count == installedBefore)

        // Retry from cache must re-sign the other copy for the original personal identity.
        let output = signed("updated-lab", identifier: custom)
        personalSigner.owners[output.uuid!] = (chosenAccount, digest)
        personalSigner.nextSignedResult = output
        manager.enqueueUpdate(app: other, baseline: old, expectedChoice: .personal(chosenAccount), force: true, interactive: true)
        try await waitUntil { ArchiveHandler.waiting != nil }
        precondition(ArchiveHandler.entered.last == output.uuid && FR.signCalls == beforeUpdate)
        precondition(manager.installErrors[custom] == nil && preferences.identifier(for: original) == original)
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        let calls = personalSigner.personalSignCalls
        manager.enqueueUpdate(app: output, baseline: old, expectedChoice: .personal(chosenAccount), force: true, interactive: true)
        try await waitUntil { ArchiveHandler.waiting != nil }
        precondition(ArchiveHandler.entered.last == output.uuid && personalSigner.personalSignCalls == calls)
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }

        // Mismatched download, deleted baseline, missing owner and removed certificate all stop.
        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: old.uuid!, force: true, signingChoice: .localCertificate("chosen"))
        precondition(manager.installErrors[custom] != nil && manager.queue.isEmpty)
        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: "missing", force: true)
        precondition(manager.installErrors[original] != nil && manager.queue.isEmpty)
        personalSigner.owners.removeValue(forKey: old.uuid!)
        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: old.uuid!, force: true)
        precondition(manager.queue.isEmpty && FR.signCalls == beforeUpdate)
        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: other.uuid!, force: true)
        precondition(manager.queue.first?.signingChoice == .localCertificate(certificate.uuid))
        certificate.revoked = true
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(manager.installErrors[original] != nil && FR.signCalls == beforeUpdate)
        certificate.revoked = false
        preferences.save(custom, for: original)
        personalSigner.automatic = true
        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: other.uuid!, force: true)
        try await waitUntil { FR.completion != nil }
        precondition(FR.lastOptions?.appIdentifier == original && FR.lastCertificate === certificate)
        let beforeMismatch = ArchiveHandler.entered.count
        SourceAccessManager.shared.signedResults[incoming.uuid!] = output.uuid!
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { manager.currentJob == nil }
        precondition(ArchiveHandler.entered.count == beforeMismatch && manager.installErrors[original] != nil)

        manager.enqueueImported(uuid: incoming.uuid!, targetAppUUID: other.uuid!, force: true)
        try await waitUntil { FR.completion != nil }
        let localOutput = signed("lab-new-distribution", identifier: original)
        AppOperations.baselineCertificates[localOutput.uuid!] = certificate
        SourceAccessManager.shared.signedResults[incoming.uuid!] = localOutput.uuid!
        FR.completion!(nil); FR.completion = nil
        try await waitUntil { ArchiveHandler.waiting != nil }
        precondition(ArchiveHandler.entered.last == localOutput.uuid && manager.installErrors[original] == nil)
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil }
        OptionsManager.shared.options.signingOption = .default

        // Personal signing failure -> change Bundle ID -> manual continue must reuse personal signing, never fall back to local certificate.
        PersonalSigning.shared.automatic = false
        AppOperations.directChoices = [.personal(chosenAccount), .localCertificate(certificate.uuid)]
        let retryApp = Imported(context: Storage.shared.context)
        retryApp.uuid = "personal-retry-after-bundle-change"; retryApp.identifier = "fixture.conflict.id"; retryApp.name = "Conflict App"
        SigningChoiceMemory.clear(for: retryApp.uuid)
        let signCallsBeforeRetry = FR.signCalls
        let personalCallsBeforeRetry = PersonalSigning.shared.personalSignCalls
        manager.enqueueImported(uuid: retryApp.uuid!, force: true, signingChoice: .personal(chosenAccount))
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }
        precondition(PersonalSigning.shared.personalSignCalls == personalCallsBeforeRetry + 1
            && PersonalSigning.shared.lastAppIdentifier == "fixture.conflict.id"
            && FR.signCalls == signCallsBeforeRetry)
        precondition(manager.rememberedSigningChoice(for: retryApp.uuid) == .personal(chosenAccount),
            "Failed personal signing must keep its explicit signing choice for retry")

        // User changes Bundle ID and taps "Sign & Install" / "Install" -> retries with personal signing & new Bundle ID.
        preferences.save("fixture.conflict.custom", for: retryApp.identifier!)
        let retrySigned = signed("personal-retry-output", identifier: "fixture.conflict.custom")
        PersonalSigning.shared.nextSignedResult = retrySigned
        PersonalSigning.shared.receivedIdentity = nil
        manager.requestSignAndInstall(app: retryApp)
        try await waitUntil { ArchiveHandler.waiting != nil }
        precondition(PersonalSigning.shared.personalSignCalls == personalCallsBeforeRetry + 2
            && PersonalSigning.shared.receivedIdentity == chosenAccount
            && PersonalSigning.shared.lastAppIdentifier == "fixture.conflict.custom"
            && FR.signCalls == signCallsBeforeRetry,
            "Continuing install after changing Bundle ID must keep personal signing and use the new Bundle ID")
        precondition(manager.rememberedSigningChoice(for: retryApp.uuid) == nil,
            "Successful signing must clear remembered choice")
        ArchiveHandler.finish()
        try await waitUntil { manager.currentJob == nil && manager.queue.isEmpty }

        // Unsigned package with no remembered choice and multiple methods prompts even when Auto-Sign is disabled.
        let unremembered = Imported(context: Storage.shared.context)
        unremembered.uuid = "manual-choice-prompt"; unremembered.identifier = "fixture.manual.choice"; unremembered.name = "Manual Choice"
        SigningChoiceMemory.clear(for: unremembered.uuid)
        manager.isAutoSignEnabled = false
        let signCallsBeforePrompt = FR.signCalls
        manager.requestSignAndInstall(app: unremembered)
        precondition(manager.pendingSigningChoices.count == 1 && manager.nextPendingSigningChoice()?.appUUID == unremembered.uuid
            && FR.signCalls == signCallsBeforePrompt && manager.queue.isEmpty,
            "Manual sign on an unsigned app with multiple choices must prompt instead of falling back to local certificate")
        manager.cancelPendingSigningChoice(id: unremembered.uuid!)

        // Manual sign with neither local cert nor personal signing surfaces an error instead of silently doing nothing.
        AppOperations.directChoices = [.downloadOnly]
        manager.requestSignAndInstall(app: unremembered)
        precondition(manager.installErrors[unremembered.identifier!] != nil && manager.queue.isEmpty)
        manager.clearInstallError(for: unremembered.identifier)

        print("AutoSignManagerRegression passed: direct/serial/deduplicated installs, explicit source ID, signing choice, retry, cache reuse and exact output, original defaults, invalid/missing/wrong output protection, disabled-source suppression, merged input grouping, independent signed identities/clones, direct import signing choice / baseline reuse, pinned update ID, account, certificate, cache and exact output, and retry signing choice preservation")
        fflush(stdout)
    }
}

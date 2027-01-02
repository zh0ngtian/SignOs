import Foundation
import CoreData
import UIKit

@MainActor
enum AppOperations {
    private static var deferredUpdates: [String: (AppUpdate, Bool, Bool, String?)] = [:]
    static func resumeDeferredUpdates() {
        let pending = deferredUpdates
        deferredUpdates = [:]
        for (_, item) in pending { update(item.0, automatic: item.1, allowReplacement: item.2, downloadID: item.3) }
    }
    static func packages() -> [any AppInfoPresentable] {
        let signed = (try? Storage.shared.context.fetch(Signed.fetchRequest())) ?? []
        let imported = (try? Storage.shared.context.fetch(Imported.fetchRequest())) ?? []
        return signed.map { $0 as any AppInfoPresentable } + imported.map { $0 as any AppInfoPresentable }
    }

    static func signedResult(for app: any AppInfoPresentable) -> Signed? {
        if let input = app.uuid, let output = SourceAccessManager.shared.signedResults[input] {
            return packages().compactMap { $0 as? Signed }.first { $0.uuid == output }
        }
        return installed(for: app.identifier)
    }

    static func installed(for identifier: String?) -> Signed? {
        guard let identifier else { return nil }
        return packages().compactMap { $0 as? Signed }.filter { $0.identifier == identifier }
            .max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    static func isSourceManaged(_ app: any AppInfoPresentable) -> Bool {
        Storage.shared.sourceMetadata(for: app) != nil || app.source != nil
    }

    static func sourceStatus(_ app: any AppInfoPresentable) -> String? {
        let metadata = Storage.shared.sourceMetadata(for: app)
        let url = metadata?.sourceRepositoryURL ?? app.source
        let identifier = metadata?.sourceRepositoryIdentifier
        let key = metadata?.sourceAppIdentifier ?? app.identifier ?? ""
        if SourcePolicy.isSubscriptionDeleted(url: url, identifier: identifier, appIdentifier: key) { return "订阅已删除，等待清理" }
        if !SourcePolicy.isEnabled(url: url, identifier: identifier) { return "来源已禁用" }
        return nil
    }

    static func isAllowed(_ app: any AppInfoPresentable) -> Bool { sourceStatus(app) == nil }

    static func sourceName(_ app: any AppInfoPresentable) -> String {
        Storage.shared.sourceMetadata(for: app)?.sourceRepositoryName ?? (app.source?.host ?? "手动导入")
    }

    static func isValid(_ certificate: CertificatePair) -> Bool {
        !certificate.revoked && (certificate.expiration.map { $0 > Date() } ?? true)
    }

    static func signingIdentity(for certificate: CertificatePair) -> SigningIdentity? {
        guard let profile = Storage.shared.getProvisionFileDecoded(for: certificate),
            let prefix = profile.ApplicationIdentifierPrefix?.first ?? profile.TeamIdentifier.first else { return nil }
        return SigningIdentity(prefix: prefix, teams: Set(profile.TeamIdentifier),
            applicationIdentifier: profile.Entitlements?["application-identifier"]?.value as? String,
            keychainGroups: profile.Entitlements?["keychain-access-groups"]?.value as? [String] ?? [],
            appGroups: profile.Entitlements?["com.apple.security.application-groups"]?.value as? [String] ?? [])
    }

    static func currentIdentity(for app: any AppInfoPresentable) -> SigningIdentity? {
        guard let signed = installed(for: app.identifier) else { return nil }
        if let data = signed.signingIdentityData, let identity = try? JSONDecoder().decode(SigningIdentity.self, from: data) { return identity }
        return signedIdentity(for: signed)
    }

    static func signedIdentity(for app: any AppInfoPresentable) -> SigningIdentity? {
        guard let directory = Storage.shared.getAppDirectory(for: app),
            let executable = Bundle(url: directory)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
            let entitlements = MachOEntitlements.read(directory.appendingPathComponent(executable)),
            let application = entitlements["application-identifier"] as? String,
            let prefix = application.split(separator: ".").first,
            let team = entitlements["com.apple.developer.team-identifier"] as? String else { return nil }
        return SigningIdentity(prefix: String(prefix), teams: [team], applicationIdentifier: application,
            keychainGroups: entitlements["keychain-access-groups"] as? [String] ?? [],
            appGroups: entitlements["com.apple.security.application-groups"] as? [String] ?? [], bundleIdentifier: app.identifier)
    }

    static func preserveSigningIdentities() {
        for app in packages().compactMap({ $0 as? Signed }) where app.signingIdentityData == nil {
            if let identity = signedIdentity(for: app) {
                app.signingIdentityData = try? JSONEncoder().encode(identity)
            }
        }
        Storage.shared.saveContext()
    }

    static func certificate(for app: any AppInfoPresentable, targetIdentifier: String? = nil) -> CertificatePair? {
        let identifier = targetIdentifier ?? app.identifier
        let current = installed(for: identifier)
        let previous = current.flatMap { currentIdentity(for: $0) }
        func eligible(_ cert: CertificatePair) -> Bool {
            guard isValid(cert) else { return false }
            guard current != nil else { return true }
            guard let previous, let replacement = signingIdentity(for: cert) else { return false }
            return replacement.canReplace(previous, bundle: identifier)
        }
        if let existing = current?.certificate ?? Storage.shared.getCertificate(from: app), eligible(existing) { return existing }
        return preferredCertificate(where: eligible)
    }

    private static func preferredCertificate(where eligible: (CertificatePair) -> Bool) -> CertificatePair? {
        let selected = Storage.shared.getCertificate(for: UserDefaults.standard.integer(forKey: "feather.selectedCert"))
        if let selected, eligible(selected) { return selected }
        let certs = Storage.shared.getAllCertificates().filter(eligible)
        return certs.first { $0.isDefault } ?? certs.first
    }

    private static func usableSourceCertificate(_ certificate: CertificatePair) -> Bool {
        certificate.uuid != nil && isValid(certificate) &&
            Storage.shared.getFile(.certificate, from: certificate) != nil &&
            Storage.shared.getFile(.provision, from: certificate) != nil
    }

    static func sourceCertificate(uuid: String? = nil) -> CertificatePair? {
        if let uuid {
            return Storage.shared.getAllCertificates().first { $0.uuid == uuid && usableSourceCertificate($0) }
        }
        return preferredCertificate(where: usableSourceCertificate)
    }

    static func compatible(_ old: CertificatePair, _ new: CertificatePair, bundleIdentifier: String? = nil) -> Bool {
        if old.uuid == new.uuid { return true }
        guard let previous = signingIdentity(for: old), let replacement = signingIdentity(for: new) else { return false }
        return replacement.canReplace(previous, bundle: bundleIdentifier)
    }

    static func signingError(for app: any AppInfoPresentable, certificate: CertificatePair?, targetIdentifier: String? = nil) -> String? {
        let identifier = targetIdentifier ?? app.identifier
        guard !SourceAccessManager.shared.hasActiveApplication(app.identifier ?? ""),
            !SourceAccessManager.shared.hasActiveApplication(identifier ?? "") else { return "这个应用正在处理，请等待当前任务结束。" }
        if let identifier, let error = AppBundleIdentifierPreferences.validationError(for: identifier) { return error }
        if let status = sourceStatus(app) { return status + (status == "来源已禁用" ? "，请先启用软件源。" : "，此订阅的包不能继续签名或安装。") }
        if let certificate {
            guard isValid(certificate) else { return "所选证书已过期或撤销，请选择有效证书。" }
            if let current = installed(for: identifier) {
                guard let previous = currentIdentity(for: current), let replacement = signingIdentity(for: certificate) else {
                    return "无法验证原应用的签名身份，请恢复原证书资料后再更换，或通过签名选项使用新的 Bundle ID 安装。"
                }
                guard replacement.canReplace(previous, bundle: identifier) else {
                    return "新证书的签名身份与当前应用不兼容，无法直接覆盖安装。请保留原包和数据，选择兼容证书。"
                }
            }
        }
        return nil
    }

    static func showError(_ message: String) {
        UIAlertController.showAlertWithOk(title: "无法继续", message: message)
    }

    private static func acquisitionBaseline(bundle: String, target: String) -> (any AppInfoPresentable)? {
        let applications = AppInventory.applications(packages())
        if let matched = applications.first(where: { $0.id == target && originalIdentifier(for: $0.primary) == bundle })?.latestSigned {
            return matched
        }
        guard target == bundle else { return nil }
        return applications.first { $0.id == bundle }?.latestSigned
    }

    private static func supportsPersonalSigning(app: (any AppInfoPresentable)?) -> Bool {
        guard let app, let root = Storage.shared.getAppDirectory(for: app) else { return true }
        return !["PlugIns", "Watch", "AppClips"].contains {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
    }

    static func supportsPersonalIdentifier(_ identifier: String) -> Bool {
        !["com.signos.app", Bundle.main.bundleIdentifier, MuseumMuseAppGroupSigning.bundleIdentifier].contains(identifier)
    }

    static func sourceInstallChoices(bundle: String, target: String, app: (any AppInfoPresentable)?) -> [SourceSigningChoice] {
        var choices = availableSigningChoices(bundle: bundle, target: target, app: app).filter { $0 != .downloadOnly }
        for certificate in Storage.shared.getAllCertificates() where usableSourceCertificate(certificate) {
            if let uuid = certificate.uuid, !choices.contains(.localCertificate(uuid)) {
                choices.append(.localCertificate(uuid))
            }
        }
        return choices
    }

    private static func availableSigningChoices(
        bundle: String,
        target: String,
        app: (any AppInfoPresentable)? = nil
    ) -> [SourceSigningChoice] {
        var choices: [SourceSigningChoice] = []
        let personal = PersonalSigning.shared
        if personal.configured, supportsPersonalIdentifier(bundle), supportsPersonalIdentifier(target),
            OptionsManager.shared.options.appEntitlementsFile == nil, personal.hasAvailableDevicePairing,
            supportsPersonalSigning(app: app) {
            choices.append(.personal(.init(email: personal.selected, team: personal.team)))
        }
        if let uuid = sourceCertificate()?.uuid { choices.append(.localCertificate(uuid)) }
        return choices.isEmpty ? [.downloadOnly] : choices
    }

    static func signingChoiceTitle(_ choice: SourceSigningChoice) -> String {
        switch choice {
        case .personal(let identity):
            return identity.team.isEmpty ? "Apple 账号个人签名" : "Apple 账号个人签名（\(identity.team)）"
        case .localCertificate(let uuid):
            if let name = sourceCertificate(uuid: uuid)?.nickname, !name.isEmpty {
                return "本地证书签名（\(name)）"
            }
            return "本地证书签名（\(uuid.prefix(8))）"
        case .downloadOnly:
            return "仅下载"
        }
    }

    static func sourceSigningChoices(for provenance: SourceAppProvenance?) -> [SourceSigningChoice]? {
        guard let provenance, AutoSignManager.shared.isAutoSignEnabled,
            OptionsManager.shared.options.signingOption == .default else { return nil }
        let bundle = SourceSubscriptionIdentity.bundleIdentifier(from: provenance.sourceAppIdentifier)
        let target = AppBundleIdentifierPreferences.shared.identifier(for: bundle)
        guard acquisitionBaseline(bundle: bundle, target: target)?.uuid == nil else { return nil }
        return availableSigningChoices(bundle: bundle, target: target)
    }

    static func directImportBaseline(for app: any AppInfoPresentable) -> (any AppInfoPresentable)? {
        guard let bundle = originalIdentifier(for: app), !bundle.isEmpty else { return nil }
        let target = AppBundleIdentifierPreferences.shared.identifier(for: bundle)
        return installed(for: target).flatMap { $0.uuid == app.uuid ? nil : $0 }
    }

    static func directImportSigningChoices(
        for app: any AppInfoPresentable,
        respectAutoSign: Bool = true
    ) -> [SourceSigningChoice]? {
        guard (!respectAutoSign || AutoSignManager.shared.isAutoSignEnabled),
              OptionsManager.shared.options.signingOption == .default,
              let bundle = originalIdentifier(for: app), !bundle.isEmpty else { return nil }
        guard directImportBaseline(for: app) == nil else { return nil }
        let target = AppBundleIdentifierPreferences.shared.identifier(for: bundle)
        return availableSigningChoices(bundle: bundle, target: target, app: app)
    }

    static func obtain(url: URL, id: String, provenance: SourceAppProvenance?, signingChoice: SourceSigningChoice?) -> Bool {
        let bundle = provenance.map { SourceSubscriptionIdentity.bundleIdentifier(from: $0.sourceAppIdentifier) }
        let target = bundle.map { AppBundleIdentifierPreferences.shared.identifier(for: $0) }
        if let bundle, let target, let baseline = acquisitionBaseline(bundle: bundle, target: target),
            let uuid = baseline.uuid {
            if signingChoice != nil {
                showError("此应用的本地状态已变化，请重新选择安装操作。")
                return false
            }
            if let provenance, let version = provenance.sourceAppVersion {
                return obtainUpdate(url: url, id: id, provenance: provenance, version: version,
                                    bundle: bundle, target: target, baseline: baseline, uuid: uuid)
            }
        }
        let manager = DownloadManager.shared
        let download = manager.startDownload(from: url, id: id, sourceProvenance: provenance, signingChoice: signingChoice)
        return manager.getDownload(by: download.id) === download
    }

    private static func obtainUpdate(url: URL, id: String, provenance: SourceAppProvenance, version: String,
                                     bundle: String, target: String, baseline: any AppInfoPresentable, uuid: String) -> Bool {
        let candidate = AppUpdate(id: uuid, localUUID: uuid, localVersion: baseline.version, remoteVersion: version,
            appName: provenance.sourceAppName ?? baseline.name ?? bundle, bundleIdentifier: bundle,
            downloadURL: url, sourceURL: provenance.sourceRepositoryURL, sourceProvenance: provenance,
            whatsNew: nil,
            releaseHistory: [UpdateRelease(version: version, date: provenance.sourceAppVersionDate, notes: nil)],
            managedIdentifier: AppInventory.groupIdentifier(for: baseline))
        UpdateManager.shared.selectCandidate(candidate, for: target)
        return update(candidate, allowReplacement: true, downloadID: id)
    }

    static func matchesSourcePackage(_ package: any AppInfoPresentable, provenance: SourceAppProvenance?) -> Bool {
        guard let provenance else { return true }
        guard let metadata = Storage.shared.sourceMetadata(for: package), let url = metadata.sourceRepositoryURL else { return false }
        return metadata.sourceAppIdentifier == provenance.sourceAppIdentifier && metadata.sourceAppVersion == provenance.sourceAppVersion &&
            SourceRepositoryIdentity.matches(storedURL: url, storedIdentifier: metadata.sourceRepositoryIdentifier,
                currentURL: provenance.sourceRepositoryURL, currentIdentifier: provenance.sourceRepositoryIdentifier)
    }

    @discardableResult
    static func update(_ update: AppUpdate, automatic: Bool = false, allowReplacement: Bool = false, downloadID: String? = nil) -> Bool {
        let origin = update.sourceProvenance
        guard SourcePolicy.isEnabled(url: update.sourceURL, identifier: origin.sourceRepositoryIdentifier),
            !SourcePolicy.isSubscriptionDeleted(url: update.sourceURL, identifier: origin.sourceRepositoryIdentifier, appIdentifier: origin.sourceAppIdentifier) else { return false }
        let apps = packages()
        let signer = AutoSignManager.shared
        guard let baseline = apps.first(where: { $0.uuid == update.localUUID }) else {
            signer.stopUpdate(for: update.managedIdentifier ?? update.bundleIdentifier, name: update.appName,
                              message: "找不到原应用包，已停止更新。请重新检查更新。")
            return false
        }
        if !allowReplacement {
            let version = Storage.shared.sourceMetadata(for: baseline)?.sourceAppVersion ?? baseline.version ?? ""
            guard AppVersion.compare(update.remoteVersion, version) == .orderedDescending else { return false }
        }
        if let job = AutoSignManager.shared.currentJob,
            Storage.shared.sourceMetadata(for: job.appUUID)?.sourceVersionID == origin.sourceVersionID { return false }
        if DownloadManager.shared.downloads.contains(where: { $0.sourceProvenance?.sourceVersionID == origin.sourceVersionID && $0.targetAppUUID == baseline.uuid }) { return false }
        let signed = baseline as? Signed
        let identity = signed.flatMap { UpdateSigningIdentity($0) }
        if signed != nil && identity == nil {
            signer.stopUpdate(for: baseline.identifier, name: update.appName)
            return false
        }
        let targetIdentifier = AppInventory.groupIdentifier(for: baseline)
        if AutoSignManager.shared.currentJob?.appIdentifier == targetIdentifier ||
            SourceAccessManager.shared.hasActiveApplication(targetIdentifier) ||
            DownloadManager.shared.downloads.contains(where: { $0.targetAppUUID == update.localUUID || $0.sourceProvenance.map { SourceSubscriptionIdentity.bundleIdentifier(from: $0.sourceAppIdentifier) == update.bundleIdentifier } == true }) {
            deferredUpdates[targetIdentifier] = (update, automatic, allowReplacement, downloadID)
            return false
        }
        func isPackageAvailable(_ app: any AppInfoPresentable) -> Bool {
            guard let directory = Storage.shared.getAppDirectory(for: app) else { return false }
            return FileManager.default.fileExists(atPath: directory.appendingPathComponent("Info.plist").path)
        }
        let cached = UpdateManager.shared.downloadedApp(for: update, among: apps, signedIdentifier: targetIdentifier,
            isPackageAvailable: isPackageAvailable) ?? apps.first {
                $0.isSigned && originalIdentifier(for: $0) == originalIdentifier(for: baseline) &&
                matchesSourcePackage($0, provenance: origin) && isPackageAvailable($0)
            }
        if let cached {
            if let signed {
                signer.enqueueUpdate(app: cached, baseline: signed, expectedChoice: identity?.choice,
                                     force: !automatic, interactive: !automatic)
            } else {
                let target = certificate(for: baseline, targetIdentifier: targetIdentifier)
                signer.enqueue(app: cached, reason: .autoUpdate, certificate: target,
                               options: signingOptions(for: cached, updating: baseline), force: !automatic)
            }
            return true
        }
        let id = downloadID ?? "\(automatic ? SignOsAuto.downloadPrefix : "SignOsManualUpdate")_\(update.localUUID)"
        _ = DownloadManager.shared.startDownload(from: update.downloadURL, id: id, sourceProvenance: origin, targetAppUUID: update.localUUID,
                                                 signingChoice: identity?.choice)
        return true
    }
}

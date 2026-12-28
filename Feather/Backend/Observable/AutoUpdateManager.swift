//
//  AutoUpdateManager.swift
//  Feather
//
//  App Store-style automatic updates: periodically compares installed
//  apps against their repositories, silently downloads, signs and
//  (where the installation method allows) installs updates.
//

import Foundation
import CoreData
import Network
import UIKit
import UserNotifications
import BackgroundTasks
import AltSourceKit

enum SignOsAuto {
	/// Prefix marking downloads that were started by the automatic updater.
	static let downloadPrefix = "SignOsAutoDownload"
}

@MainActor
final class AutoUpdateManager: ObservableObject {
	static let shared = AutoUpdateManager()

	static let autoDownloadPrefix = SignOsAuto.downloadPrefix

	private enum Keys {
		static let autoUpdateEnabled = "SignOs.autoUpdateEnabled"
		static let autoRenewEnabled = "SignOs.autoRenewEnabled"
		static let notificationsEnabled = "SignOs.notificationsEnabled"
		static let perAppAutoUpdate = "SignOs.perAppAutoUpdate"
		static let lastCheck = "SignOs.lastUpdateCheck"
		static let intervalHours = "SignOs.autoUpdateInterval"
		static let renewThresholdDays = "SignOs.renewThresholdDays"
		static let renewedUUIDs = "SignOs.renewedUUIDs"
	}

	@Published private(set) var isAutoChecking = false
	private let checkCoordinator = UpdateCheckCoordinator()

	private var _timer: Timer?
	private let _pathMonitor = NWPathMonitor()
	private var _networkPath: NWPath?

	// MARK: - Settings (UserDefaults backed so views can bind with @AppStorage)

	var isWifiOnly: Bool {
		get { UserDefaults.standard.object(forKey: "SignOs.autoUpdateWifiOnly") as? Bool ?? false }
		set { UserDefaults.standard.set(newValue, forKey: "SignOs.autoUpdateWifiOnly") }
	}

	var isSelfHealEnabled: Bool {
		get { UserDefaults.standard.object(forKey: "SignOs.selfHealRevoked") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "SignOs.selfHealRevoked") }
	}

	var isNightWindowOnly: Bool {
		get { UserDefaults.standard.object(forKey: "SignOs.autoUpdateNightOnly") as? Bool ?? false }
		set { UserDefaults.standard.set(newValue, forKey: "SignOs.autoUpdateNightOnly") }
	}

	var isAutoUpdateEnabled: Bool {
		get { UserDefaults.standard.object(forKey: Keys.autoUpdateEnabled) as? Bool ?? true }
		set {
			UserDefaults.standard.set(newValue, forKey: Keys.autoUpdateEnabled)
			if newValue { tick() }
		}
	}

	var isAutoRenewEnabled: Bool {
		get { UserDefaults.standard.object(forKey: Keys.autoRenewEnabled) as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: Keys.autoRenewEnabled) }
	}

	var notificationsEnabled: Bool {
		get { UserDefaults.standard.object(forKey: Keys.notificationsEnabled) as? Bool ?? true }
		set {
			UserDefaults.standard.set(newValue, forKey: Keys.notificationsEnabled)
			if newValue { requestNotificationAuthorization() }
		}
	}

	var intervalHours: Double {
		get { UserDefaults.standard.object(forKey: Keys.intervalHours) as? Double ?? 6.0 }
		set { UserDefaults.standard.set(newValue, forKey: Keys.intervalHours) }
	}

	var renewThresholdDays: Int {
		get { UserDefaults.standard.object(forKey: Keys.renewThresholdDays) as? Int ?? 3 }
		set { UserDefaults.standard.set(newValue, forKey: Keys.renewThresholdDays) }
	}

	var lastCheckDate: Date? {
		get { UserDefaults.standard.object(forKey: Keys.lastCheck) as? Date }
		set { UserDefaults.standard.set(newValue, forKey: Keys.lastCheck) }
	}

	// MARK: - Init

	private init() {}

	/// Boots the periodic checker. Called once on app launch.
	func start() {
		_pathMonitor.pathUpdateHandler = { [weak self] path in
			Task { @MainActor [weak self] in
				self?._networkPath = path
			}
		}
		_pathMonitor.start(queue: DispatchQueue.global(qos: .utility))

		_timer?.invalidate()
		_timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
			Task { @MainActor [weak self] in
				self?.tick()
			}
		}
		tick()
	}

	/// Runs a check if the configured interval has elapsed and the
	/// network/time constraints allow it.
	func tick() {
		if UpdateManager.shared.lastCheckedDate != nil, let last = lastCheckDate, Date().timeIntervalSince(last) < intervalHours * 3600 {
			checkRenewals()
			return
		}

		guard _networkAllowed(), _withinWindow() else {
			checkRenewals()
			return
		}

		Task { await checkNow(notifyWhenClean: false) }
	}

	private func _networkAllowed() -> Bool {
		guard isWifiOnly else { return true }
		guard let path = _networkPath, path.status == .satisfied else { return true }
		return !path.isExpensive
	}

	private func _withinWindow() -> Bool {
		guard isNightWindowOnly else { return true }
		let hour = Calendar.current.component(.hour, from: Date())
		return hour >= 22 || hour < 6
	}

	// MARK: - Checking

	@discardableResult
	func checkNow(notifyWhenClean: Bool = true, silent: Bool = false, syncManagedSources: Bool = false) async -> Int {
		await checkCoordinator.run(syncManagedSources: syncManagedSources) {
			await self._performCheckNow(notifyWhenClean: notifyWhenClean, silent: silent, syncManagedSources: syncManagedSources)
		}
	}

	private func _performCheckNow(notifyWhenClean: Bool, silent: Bool, syncManagedSources: Bool) async -> Int {
		guard !isAutoChecking else { return UpdateManager.shared.updates.count }
		isAutoChecking = true
		defer {
			isAutoChecking = false
		}

		let sources = _fetchSources().filter { SourcePolicy.isEnabled(url: $0.sourceURL, identifier: $0.identifier) }
		let completed = await UpdateManager.shared.checkForUpdates(
			sources: sources,
			localApps: _fetchSignedApps().map { $0 as AppInfoPresentable }
				+ _fetchImportedApps().map { $0 as AppInfoPresentable },
			synchronizeSources: {
				if syncManagedSources { return try await SourceSynchronization.synchronizeManagedSources(sources) }
				return []
			},
			onSourcesSynchronized: { SourcesViewModel.shared.applySynchronizedRepositories($0) }
		)
		guard completed else { return UpdateManager.shared.updates.count }
		lastCheckDate = Date()

		checkRenewals()

		let updates = UpdateManager.shared.updates.values
			.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }

		let checkIncomplete = !UpdateManager.shared.checkIssues.isEmpty
		ActivityLog.shared.log(.checked, app: "SignOs", detail: checkIncomplete
			? .localized("%lld found; update check incomplete", arguments: updates.count)
			: (updates.isEmpty ? .localized("all apps up to date") : .localized("%lld found", arguments: updates.count)))

		if updates.isEmpty {
			_updateBadge(0)
			if notifyWhenClean && !silent && !checkIncomplete {
				notify(
					title: .localized("All Apps Up to Date"),
					body: .localized("Every app matches the latest version in its repository."),
					identifier: "signos.updates.clean"
				)
			}
			return 0
		}

		_updateBadge(updates.count)

		if !isAutoUpdateEnabled || !_networkAllowed() || !_withinWindow() {
			if silent { return updates.count }
			let body: String
			if
				updates.count == 1,
				let whatsNew = updates[0].whatsNew,
				!whatsNew.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			{
				let trimmed = whatsNew.count > 120 ? String(whatsNew.prefix(120)) + "…" : whatsNew
				body = "\(updates[0].appName) \(updates[0].remoteVersion): \(trimmed)"
			} else if updates.count == 1 {
				body = .localized("%@ has a new version available.", arguments: updates[0].appName)
			} else {
				body = .localized("%lld apps have new versions available.", arguments: updates.count)
			}
			notify(title: .localized("Updates Available"), body: body, identifier: "signos.updates.available")
			return updates.count
		}

		let disabledSourceURLs = _disabledSourceURLs()

		var started = 0
		for update in updates {
			guard isAutoUpdateEnabled(for: update.managedIdentifier ?? update.bundleIdentifier) else { continue }
			guard !_matchesDisabledSource(update.sourceURL, disabled: disabledSourceURLs) else { continue }
			let jobId = "\(Self.autoDownloadPrefix)_\(update.localUUID)"
			guard DownloadManager.shared.getDownload(by: jobId) == nil else { continue }

            guard AppOperations.update(update, automatic: true) else { continue }
			ActivityLog.shared.log(.downloaded, app: update.appName)
			started += 1
		}

		if started > 0 {
			notify(
				title: .localized("Updating Apps"),
				body: started == 1
					? .localized("Downloading %@ in the background.", arguments: updates.count == 1 ? updates[0].appName : String.localized("1 app"))
					: .localized("Downloading %lld app updates in the background.", arguments: started),
				identifier: "signos.updates.downloading"
			)
		}

		return updates.count
	}

	private func _updateBadge(_ count: Int) {
		let enabled = UserDefaults.standard.object(forKey: "SignOs.badgeUpdates") as? Bool ?? false
		UIApplication.shared.applicationIconBadgeNumber = enabled ? min(max(count, 0), 99) : 0
	}

	/// Recomputes the app-icon badge from current pending updates.
	func updateBadgeFromState() {
		_updateBadge(UpdateManager.shared.updates.count)
	}

	// MARK: - Per-source rules

	func isSourceAutoUpdateEnabled(_ source: AltSource) -> Bool {
		let overrides = UserDefaults.standard.dictionary(forKey: "SignOs.sourceAutoUpdate") as? [String: Bool] ?? [:]
		return overrides[source.identifier ?? ""] ?? true
	}

	func setSourceAutoUpdate(_ enabled: Bool, for source: AltSource) {
		var overrides = UserDefaults.standard.dictionary(forKey: "SignOs.sourceAutoUpdate") as? [String: Bool] ?? [:]
		overrides[source.identifier ?? ""] = enabled
		UserDefaults.standard.set(overrides, forKey: "SignOs.sourceAutoUpdate")
	}

	private func _disabledSourceURLs() -> Set<String> {
		let overrides = UserDefaults.standard.dictionary(forKey: "SignOs.sourceAutoUpdate") as? [String: Bool] ?? [:]
		return Set(
			_fetchSources()
				.filter { overrides[$0.identifier ?? ""] == false }
				.compactMap { $0.sourceURL?.absoluteString }
		)
	}

	private func _matchesDisabledSource(_ url: URL, disabled: Set<String>) -> Bool {
		var string = url.absoluteString
		if string.hasSuffix("/") {
			string = String(string.dropLast())
		}
		return disabled.contains(string)
	}

	// MARK: - Shortcuts

	/// Downloads every pending update through the automatic pipeline.
	func downloadAllPendingUpdates() async -> Int {
		await checkNow(notifyWhenClean: false)

		var started = 0
		for update in UpdateManager.shared.updates.values {
			let jobId = "\(Self.autoDownloadPrefix)_\(update.localUUID)"
			guard DownloadManager.shared.getDownload(by: jobId) == nil else { continue }

            guard AppOperations.update(update, automatic: true) else { continue }
			started += 1
		}
		return started
	}

	// MARK: - Per-app auto-update

	func isAutoUpdateEnabled(for identifier: String) -> Bool {
		guard isAutoUpdateEnabled else { return false }
		let overrides = UserDefaults.standard.dictionary(forKey: Keys.perAppAutoUpdate) as? [String: Bool]
		return overrides?[identifier] ?? true
	}

	func setAutoUpdate(_ enabled: Bool, for identifier: String) {
		var overrides = UserDefaults.standard.dictionary(forKey: Keys.perAppAutoUpdate) as? [String: Bool] ?? [:]
		overrides[identifier] = enabled
		UserDefaults.standard.set(overrides, forKey: Keys.perAppAutoUpdate)
	}

	// MARK: - Certificate renewal

	/// Re-signs apps whose certificate is about to expire (or was revoked)
	/// using the healthiest available certificate, so installs survive
	/// past the 7/365-day signing windows.
	func checkRenewals() {
		guard isAutoRenewEnabled else { return }

		// Self-Heal: re-verify revocation status against Apple's own
		// checks (throttled to once per 6h per certificate). Revoked
		// certificates immediately qualify for re-sign below.
		if isSelfHealEnabled {
			let now = Date()
			for cert in Storage.shared.getAllCertificates() where !cert.revoked {
				guard let uuid = cert.uuid else { continue }
				let key = "SignOs.lastRevocationCheck.\(uuid)"
				let last = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
				if now.timeIntervalSince(last) < 6 * 3600 { continue }
				UserDefaults.standard.set(now, forKey: key)
				Storage.shared.revokagedCertificate(for: cert)
			}
		}

		let threshold = Double(renewThresholdDays) * 86400
		var renewed = Set(UserDefaults.standard.stringArray(forKey: Keys.renewedUUIDs) ?? [])

		for app in AppInventory.applications(_fetchSignedApps().map { $0 as any AppInfoPresentable }).compactMap({ $0.latestSigned as? Signed }) {
			guard AppOperations.isAllowed(app) else { continue }
			guard let uuid = app.uuid, !renewed.contains(uuid) else { continue }

			let needsRenewal: Bool
			if let cert = app.certificate {
				if cert.revoked {
					needsRenewal = isSelfHealEnabled
				} else if let expiration = cert.expiration {
					needsRenewal = expiration.timeIntervalSinceNow <= threshold
				} else {
					needsRenewal = false
				}
			} else {
				needsRenewal = false
			}

			guard needsRenewal else { continue }

			// Only renew when a healthy replacement certificate exists.
			guard let replacement = _healthiestCertificate(excluding: app.certificate, bundleIdentifier: app.identifier),
                app.certificate.map({ AppOperations.compatible($0, replacement, bundleIdentifier: app.identifier) }) ?? false else { continue }

			renewed.insert(uuid)
			UserDefaults.standard.set(Array(renewed), forKey: Keys.renewedUUIDs)

			AutoSignManager.shared.enqueue(app: app, reason: .renewal, certificate: replacement)
		}
	}

	private func _healthiestCertificate(excluding: CertificatePair?, bundleIdentifier: String?) -> CertificatePair? {
		let certs = Storage.shared.getAllCertificates().filter { cert in
			guard !cert.revoked, cert != excluding else { return false }
			if let expiration = cert.expiration {
				return expiration.timeIntervalSinceNow > 86400
			}
			return true
		}
		let compatible = certs.filter { candidate in excluding.map { AppOperations.compatible($0, candidate, bundleIdentifier: bundleIdentifier) } ?? true }
		return compatible.first { $0.isDefault } ?? compatible.first
	}

	// MARK: - Notifications

	func requestNotificationAuthorization() {
		let install = UNNotificationAction(identifier: "SIGNOS_INSTALL_ACTION", title: .localized("Install"), options: [.foreground])
		let later = UNNotificationAction(identifier: "SIGNOS_LATER_ACTION", title: .localized("Later"), options: [])
		UNUserNotificationCenter.current().setNotificationCategories([
			UNNotificationCategory(identifier: "SIGNOS_INSTALL", actions: [install, later], intentIdentifiers: [])
		])

		UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
	}

	func notify(title: String, body: String, identifier: String = UUID().uuidString, category: String? = nil) {
		guard notificationsEnabled else { return }

		let content = UNMutableNotificationContent()
		content.title = title
		content.body = body
		content.sound = .default
		if let category {
			content.categoryIdentifier = category
		}

		let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
		UNUserNotificationCenter.current().add(request)
	}

	// MARK: - Background refresh

	#if !targetEnvironment(macCatalyst)
	func scheduleBackgroundRefresh() {
		let request = BGAppRefreshTaskRequest(identifier: "\(Bundle.main.bundleIdentifier!).refresh")
		request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
		do { try BGTaskScheduler.shared.submit(request) }
        catch { ActivityLog.shared.log(.failed, app: "后台刷新", detail: error.localizedDescription) }
	}

	static func registerBackgroundRefresh() {
		BGTaskScheduler.shared.register(
			forTaskWithIdentifier: "\(Bundle.main.bundleIdentifier!).refresh",
			using: nil
		) { task in
			let work = Task { @MainActor in
                let renewed = await PersonalSigning.shared.checkAutomatically()
                if !Task.isCancelled { await AutoUpdateManager.shared.checkNow(notifyWhenClean: false, silent: true) }
				AutoUpdateManager.shared.scheduleBackgroundRefresh()
				task.setTaskCompleted(success: renewed && !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
		}
	}
	#endif

	// MARK: - Fetch helpers

	private func _fetchSources() -> [AltSource] {
		let request: NSFetchRequest<AltSource> = AltSource.fetchRequest()
		request.sortDescriptors = [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)]
		return (try? Storage.shared.context.fetch(request)) ?? []
	}

	private func _fetchSignedApps() -> [Signed] {
		let request: NSFetchRequest<Signed> = Signed.fetchRequest()
		request.sortDescriptors = [NSSortDescriptor(keyPath: \Signed.date, ascending: false)]
		return (try? Storage.shared.context.fetch(request)) ?? []
	}

	private func _fetchImportedApps() -> [Imported] {
		let request: NSFetchRequest<Imported> = Imported.fetchRequest()
		request.sortDescriptors = [NSSortDescriptor(keyPath: \Imported.date, ascending: false)]
		return (try? Storage.shared.context.fetch(request)) ?? []
	}
}

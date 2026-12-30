//
//  OneViewInstallView.swift
//  Feather
//
//  One-view install: GET → downloading → installing → open,
//  the entire journey on a single screen.
//

import SwiftUI
import Combine
import CoreData
import AltSourceKit
import NimbleViews

// MARK: - Phase
extension OneViewPhase {
	var buttonTitle: String {
		switch self {
		case .idle: return "Get"
		case .downloading: return ""
		case .preparing: return "Installing"
		case .needsSign: return "Sign & Install"
		case .ready: return "Install"
		case .installed: return "Open"
		}
	}
}

// MARK: - Phase resolver
struct OneViewTracker {
	let sourceURL: URL?
	let source: ASRepository?
	let app: ASRepository.App
	var startedAt: Date

	@MainActor
	func phase(downloadManager: DownloadManager, autoSignManager: AutoSignManager, signed: [Signed], imported: [Imported]) -> OneViewPhase {
		let queueJobs = (autoSignManager.currentJob.map { [$0] } ?? []) + autoSignManager.queue

		let identifier = app.id
        let targetIdentifier = identifier.map { AppBundleIdentifierPreferences.shared.identifier(for: $0) }
		let provenance = source.flatMap { SourceAppProvenance(sourceURL: sourceURL, repository: $0, app: app) }
        let newestSigned = signed
            .filter { $0.identifier == targetIdentifier && AppOperations.matchesSourcePackage($0, provenance: provenance) && (provenance != nil || ($0.date ?? .distantPast) >= startedAt || $0.version == app.currentVersion) }
			.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
		let newestImported = imported
			.filter { $0.identifier == identifier && AppOperations.matchesSourcePackage($0, provenance: provenance) && (provenance != nil || ($0.date ?? .distantPast) >= startedAt || $0.version == app.currentVersion) }
			.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
		return .resolve(
			downloading: downloadManager.getDownload(by: app.currentUniqueId) != nil,
			queued: queueJobs.contains { $0.appIdentifier == targetIdentifier } || SourceAccessManager.shared.hasActiveApplication(identifier ?? "") || SourceAccessManager.shared.hasActiveApplication(targetIdentifier ?? ""),
			signed: newestSigned != nil,
			installed: newestSigned?.uuid.map { autoSignManager.confirmedInstallUUIDs.contains($0) } ?? false,
			imported: newestImported != nil
		)
	}
}

private struct SourceGetButton<Label: View>: View {
    let url: URL?
    let id: String
    let provenance: SourceAppProvenance?
    let onStart: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var choices: [SourceSigningChoice] = []
    @State private var choosing = false

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let available = AppOperations.sourceSigningChoices(for: provenance) ?? []
            if available.count > 1 {
                choices = available
                choosing = true
            } else {
                obtain(using: available.first)
            }
        } label: {
            label()
        }
        .disabled(url == nil)
        .confirmationDialog("选择签名方式", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(choices, id: \.self) { choice in
                if choice != .downloadOnly {
                    Button(AppOperations.signingChoiceTitle(choice)) { obtain(using: choice) }
                }
            }
            Button(.localized("Cancel"), role: .cancel) {}
        }
    }

    private func obtain(using choice: SourceSigningChoice?) {
        guard let url, AppOperations.obtain(url: url, id: id, provenance: provenance, signingChoice: choice) else { return }
        onStart()
    }
}

// MARK: - Inline Get button (lists & carousels)
struct WSOneViewGetButton: View {
	let idleTitle: String
	let sourceURL: URL?
	let source: ASRepository?
	let app: ASRepository.App

	init(sourceURL: URL?, source: ASRepository?, app: ASRepository.App, idleTitle: String = "Get") {
		self.idleTitle = idleTitle
		self.sourceURL = sourceURL
		self.source = source
		self.app = app
	}

	@ObservedObject private var updateManager = UpdateManager.shared
    @ObservedObject private var sourceAccess = SourceAccessManager.shared
	@ObservedObject private var downloadManager = DownloadManager.shared
	@ObservedObject private var autoSignManager = AutoSignManager.shared
	@State private var _tappedGet = false
	@State private var _installError: String?
	@FetchRequest(
		entity: Signed.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)],
		animation: .snappy
	) private var _signedApps: FetchedResults<Signed>
	@FetchRequest(
		entity: Imported.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)],
		animation: .snappy
	) private var _importedApps: FetchedResults<Imported>

	@State private var _startedAt = Date()
	@State private var _presentingInstall = false
	@State private var _presentingSign = false
	@State private var _pendingInstall: Signed?
	@State private var _needsSignChoices: [SourceSigningChoice] = []
	@State private var _choosingNeedsSign = false

	var body: some View {
		let tracker = OneViewTracker(sourceURL: sourceURL, source: source, app: app, startedAt: _startedAt)
		let phase = tracker.phase(
			downloadManager: downloadManager,
			autoSignManager: autoSignManager,
			signed: Array(_signedApps),
			imported: Array(_importedApps)
		)

		Group {
			let phase: OneViewPhase = (phase == .idle && _tappedGet) ? .preparing : phase
			switch phase {
			case .idle:
				SourceGetButton(url: app.currentDownloadUrl, id: app.currentUniqueId, provenance: _provenance(), onStart: {
					_tappedGet = true
					_startedAt = Date()
				}) {
					WSSearchCapsuleLabel(title: updateManager.hasUpdate(for: app, sourceURL: sourceURL) ? "Update" : idleTitle)
						.frame(minHeight: 44)
				}
				.buttonStyle(.borderless)
            case .downloading:
                if let download = downloadManager.getDownload(by: app.currentUniqueId) {
                    DownloadCompactProgressView(download: download)
                }
			case .preparing:
				VStack(spacing: 3) {
					ProgressView()
						.frame(width: 31, height: 31)
					Text(.localized("Installing"))
						.font(.system(size: 8, weight: .semibold))
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
				.frame(width: 56)
			case .needsSign:
				Button {
					_handleNeedsSign()
				} label: {
					Text(.localized("Sign & Install"))
						.lineLimit(0)
						.font(.headline.bold())
						.foregroundStyle(Color.accentColor)
						.padding(.horizontal, 20)
						.padding(.vertical, 6)
						.background(Color(uiColor: .quaternarySystemFill))
						.clipShape(Capsule())
				}
				.buttonStyle(.borderless)
			case .ready:
				Button {
                    if let signed = _newestSigned() { autoSignManager.enqueueInstall(app: signed) }
				} label: {
					WSSearchCapsuleLabel(title: "Install")
						.frame(minHeight: 44)
				}
				.buttonStyle(.borderless)
			case .installed:
				Button {
					UIApplication.openApp(with: _newestSigned()?.identifier ?? app.id ?? "")
				} label: {
					Text(.localized("Open"))
						.lineLimit(0)
						.font(.headline.bold())
						.foregroundStyle(Color.white)
						.padding(.horizontal, 20)
						.padding(.vertical, 6)
						.background(Color.green)
						.clipShape(Capsule())
				}
				.buttonStyle(.borderless)
			}
		}
		.animation(.easeInOut(duration: 0.3), value: phase)
		.onChange(of: autoSignManager.installErrors) { _, errors in
            guard let original = app.id else { return }
            let resolved = errors[AppBundleIdentifierPreferences.shared.identifier(for: original)] ?? errors[original]
			_installError = resolved
			if resolved != nil { _tappedGet = false }
		}
		.alert(.localized("Install"), isPresented: Binding(
			get: { _installError != nil },
			set: { if !$0 { _dismissInstallError() } }
		)) {
			Button(.localized("OK"), role: .cancel) { _dismissInstallError() }
		} message: {
			Text(_installError ?? "")
		}
		.confirmationDialog("选择签名方式", isPresented: $_choosingNeedsSign, titleVisibility: .visible) {
			ForEach(_needsSignChoices, id: \.self) { choice in
				if choice != .downloadOnly {
					Button(AppOperations.signingChoiceTitle(choice)) { _executeNeedsSign(using: choice) }
				}
			}
			Button(.localized("Cancel"), role: .cancel) {}
		}
        .disabled(phase != .installed && !SourcePolicy.isEnabled(url: sourceURL, identifier: source?.id))
		.sheet(isPresented: $_presentingInstall) {
			if let installed = _newestSigned() {
				InstallPreviewView(app: installed)
			}
		}
		.fullScreenCover(isPresented: $_presentingSign, onDismiss: {
            if let signed = _pendingInstall { autoSignManager.enqueueInstall(app: signed) }
            _pendingInstall = nil
        }) {
			if let imported = _newestImported() {
				SigningView(app: imported, purpose: .sourceInstall) { _pendingInstall = $0 }
			}
		}
		.onAppear {
			_startedAt = Date()
		}
		.onChange(of: phase) { newPhase in
			if newPhase == .installed || newPhase == .ready || newPhase == .needsSign { _tappedGet = false }
		}
        .onChange(of: downloadManager.downloads.map(\.id)) {
            if tracker.phase(downloadManager: downloadManager, autoSignManager: autoSignManager,
                             signed: Array(_signedApps), imported: Array(_importedApps)) == .idle {
                _tappedGet = false
            }
        }
	}

	private func _dismissInstallError() {
		_installError = nil
		guard let original = app.id else { return }
		autoSignManager.clearInstallError(for: AppBundleIdentifierPreferences.shared.identifier(for: original))
		autoSignManager.clearInstallError(for: original)
	}

	private func _provenance() -> SourceAppProvenance? {
		guard let source else { return nil }
		return SourceAppProvenance(sourceURL: sourceURL, repository: source, app: app)
	}

	private func _newestSigned() -> Signed? {
		let targetIdentifier = app.id.map { AppBundleIdentifierPreferences.shared.identifier(for: $0) }
		return _signedApps
			.filter { $0.identifier == targetIdentifier && AppOperations.matchesSourcePackage($0, provenance: _provenance()) && (_provenance() != nil || ($0.date ?? .distantPast) >= _startedAt || $0.version == app.currentVersion) }
			.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
	}

	private func _newestImported() -> Imported? {
		_importedApps
			.filter { $0.identifier == app.id && AppOperations.matchesSourcePackage($0, provenance: _provenance()) && (_provenance() != nil || ($0.date ?? .distantPast) >= _startedAt || $0.version == app.currentVersion) }
			.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
	}

	private func _handleNeedsSign() {
		guard let imported = _newestImported(), let uuid = imported.uuid else { return }
		if autoSignManager.rememberedSigningChoice(for: uuid) != nil {
			autoSignManager.requestSignAndInstall(app: imported)
			return
		}
		let available = AppOperations.directImportSigningChoices(for: imported, respectAutoSign: false) ?? []
		if available.count > 1 {
			_needsSignChoices = available
			_choosingNeedsSign = true
		} else if let single = available.first {
			_executeNeedsSign(using: single)
		} else {
			_presentingSign = true
		}
	}

	private func _executeNeedsSign(using choice: SourceSigningChoice) {
		guard let imported = _newestImported(), let uuid = imported.uuid else { return }
		switch choice {
		case .personal:
			autoSignManager.enqueueImported(uuid: uuid, force: true, signingChoice: choice)
		case .localCertificate:
			if autoSignManager.isAutoSignEnabled {
				autoSignManager.enqueueImported(uuid: uuid, force: true, signingChoice: choice)
			} else {
				_presentingSign = true
			}
		case .downloadOnly:
			if autoSignManager.isAutoSignEnabled {
				autoSignManager.requestSignAndInstall(app: imported)
			} else {
				_presentingSign = true
			}
		}
	}
}

// MARK: - The one-view sheet
struct OneViewInstallView: View {
	@Environment(\.dismiss) var dismiss

	let sourceURL: URL?
	let source: ASRepository?
	let app: ASRepository.App

	@ObservedObject private var updateManager = UpdateManager.shared
    @ObservedObject private var sourceAccess = SourceAccessManager.shared
	@ObservedObject private var downloadManager = DownloadManager.shared
	@ObservedObject private var autoSignManager = AutoSignManager.shared
	@FetchRequest(
		entity: Signed.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)],
		animation: .snappy
	) private var _signedApps: FetchedResults<Signed>
	@FetchRequest(
		entity: Imported.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)],
		animation: .snappy
	) private var _importedApps: FetchedResults<Imported>

	@State private var _startedAt = Date()
	@State private var _presentingInstall = false
	@State private var _signingApp: Imported?
	@State private var _pendingInstall: Signed?
	@State private var _tappedGet = false
	@State private var _installError: String?
	@State private var _pendingNeedsSignImport: Imported?
	@State private var _needsSignChoices: [SourceSigningChoice] = []
	@State private var _choosingNeedsSign = false

	private var tracker: OneViewTracker {
		OneViewTracker(sourceURL: sourceURL, source: source, app: app, startedAt: _startedAt)
	}

	private var _download: Download? {
		downloadManager.getDownload(by: app.currentUniqueId)
	}

	private var _newestInstalled: Signed? {
		let targetIdentifier = app.id.map { AppBundleIdentifierPreferences.shared.identifier(for: $0) }
		return _signedApps
			.filter { $0.identifier == targetIdentifier && AppOperations.matchesSourcePackage($0, provenance: _provenance()) && (_provenance() != nil || ($0.date ?? .distantPast) >= _startedAt || $0.version == app.currentVersion) }
			.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
	}

	private var _newestImported: Imported? {
		_importedApps
			.filter { $0.identifier == app.id && AppOperations.matchesSourcePackage($0, provenance: _provenance()) && (_provenance() != nil || ($0.date ?? .distantPast) >= _startedAt || $0.version == app.currentVersion) }
			.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
	}

	private var _phase: OneViewPhase {
		let resolved = tracker.phase(
			downloadManager: downloadManager,
			autoSignManager: autoSignManager,
			signed: Array(_signedApps),
			imported: Array(_importedApps)
		)
		return (resolved == .idle && _tappedGet) ? .preparing : resolved
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				VStack(spacing: 22) {
					VStack(spacing: 12) {
						WSAppIcon(url: app.iconURL, size: 100)
						Text(app.currentName)
							.font(.title2.weight(.bold))
							.multilineTextAlignment(.center)
						Text(verbatim: [
							app.currentVersion,
							source?.name
						].compactMap { $0 }.joined(separator: " • "))
							.font(.caption)
							.foregroundStyle(.secondary)
					}
					.frame(maxWidth: .infinity)

					_statusCard()

					if let whatsNew = app.currentAppVersion?.localizedDescription,
					   !whatsNew.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
						VStack(alignment: .leading, spacing: 8) {
							Text("What's New")
								.font(.headline)
							Text(whatsNew)
								.font(.subheadline)
								.foregroundStyle(.secondary)
						}
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(16)
						.background(
							RoundedRectangle(cornerRadius: 20, style: .continuous)
								.fill(Color(uiColor: .secondarySystemGroupedBackground))
						)
					}

					if let description = app.localizedDescription {
						VStack(alignment: .leading, spacing: 8) {
							Text("Description")
								.font(.headline)
							Text(description)
								.font(.subheadline)
								.foregroundStyle(.secondary)
						}
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(16)
						.background(
							RoundedRectangle(cornerRadius: 20, style: .continuous)
								.fill(Color(uiColor: .secondarySystemGroupedBackground))
						)
					}
				}
				.padding(16)
				.padding(.bottom, 24)
			}
			.background(Color(uiColor: .systemGroupedBackground))
			.navigationTitle(.localized("Install"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				NBToolbarButton(role: .dismiss)
			}
			.onChange(of: autoSignManager.installErrors) { _, errors in
                guard let original = app.id else { return }
                let resolved = errors[AppBundleIdentifierPreferences.shared.identifier(for: original)] ?? errors[original]
				_installError = resolved
				if resolved != nil { _tappedGet = false }
			}
			.alert(.localized("Install"), isPresented: Binding(
				get: { _installError != nil },
				set: { if !$0 { _dismissInstallError() } }
			)) {
				Button(.localized("OK"), role: .cancel) { _dismissInstallError() }
			} message: {
				Text(_installError ?? "")
			}
			.confirmationDialog("选择签名方式", isPresented: $_choosingNeedsSign, titleVisibility: .visible) {
				ForEach(_needsSignChoices, id: \.self) { choice in
					if choice != .downloadOnly {
						Button(AppOperations.signingChoiceTitle(choice)) { _executeNeedsSign(using: choice) }
					}
				}
				Button(.localized("Cancel"), role: .cancel) { _pendingNeedsSignImport = nil }
			}
			.sheet(isPresented: $_presentingInstall) {
				if let installed = _newestInstalled {
					InstallPreviewView(app: installed)
				}
			}
			.fullScreenCover(item: $_signingApp, onDismiss: {
                if let signed = _pendingInstall { autoSignManager.enqueueInstall(app: signed) }
                _pendingInstall = nil
            }) { imported in
				SigningView(app: imported, purpose: .sourceInstall) { _pendingInstall = $0 }
			}
			.onAppear { _startedAt = Date() }
            .onChange(of: downloadManager.downloads.map(\.id)) {
                if tracker.phase(downloadManager: downloadManager, autoSignManager: autoSignManager,
                                 signed: Array(_signedApps), imported: Array(_importedApps)) == .idle {
                    _tappedGet = false
                }
            }
			.onChange(of: _phase) { newPhase in
				if newPhase == .installed || newPhase == .ready || newPhase == .needsSign { _tappedGet = false }
			}
		}
	}
}

// MARK: - Status card
extension OneViewInstallView {
	@ViewBuilder
	private func _statusCard() -> some View {
		let phase = _phase

		VStack(spacing: 14) {
			switch phase {
			case .idle, .needsSign:
				let label = _prominentButton(
					title: phase == .needsSign ? "Sign & Install" :
						(updateManager.hasUpdate(for: app, sourceURL: sourceURL) ? "Update" : "Get"),
					systemImage: "arrow.down.circle.fill",
					color: .accentColor
				)
				Group {
					if phase == .needsSign, let imported = _newestImported {
						Button { _dismissAndPresentSign(imported) } label: { label }
					} else {
						SourceGetButton(url: app.currentDownloadUrl, id: app.currentUniqueId, provenance: _provenance(), onStart: {
							_tappedGet = true
							_startedAt = Date()
						}) { label }
					}
				}
				.buttonStyle(.plain)

				Text(phase == .needsSign
					? "已下载。可在「设置 → 自动签名与续签」中开启自动签名实现一键安装。"
					: "将自动下载、签名并准备安装。")
					.font(.caption)
					.foregroundStyle(.secondary)

            case .downloading:
                if let download = _download {
                    DownloadProgressContent(download: download)
                    Text("下载完成后将自动签名并准备安装。")
                        .font(.caption2).foregroundStyle(.tertiary)
                }

			case .preparing:
				HStack(spacing: 12) {
					ProgressView()
					VStack(alignment: .leading, spacing: 3) {
						Text("正在安装…")
							.font(.subheadline.weight(.semibold))
						Text("正在签名并准备安装包，完成后将提示安装。")
							.font(.caption)
							.foregroundStyle(.secondary)
					}
					Spacer()
				}

			case .ready:
				Button {
                    if let signed = _newestInstalled { autoSignManager.enqueueInstall(app: signed) }
				} label: {
					_prominentButton(title: "立即安装", systemImage: "square.and.arrow.down.fill", color: .accentColor)
				}
				.buttonStyle(.plain)
				Text("已签名就绪，轻点即可安装。")
					.font(.caption)
					.foregroundStyle(.secondary)

			case .installed:
				Button {
					UIApplication.openApp(with: _newestInstalled?.identifier ?? app.id ?? "")
				} label: {
					_prominentButton(title: "Open", systemImage: "app.badge.fill", color: .green)
				}
				.buttonStyle(.plain)
				Text("已安装到此设备。")
					.font(.caption)
					.foregroundStyle(.secondary)
			}
		}
		.padding(16)
		.frame(maxWidth: .infinity)
		.background(
			RoundedRectangle(cornerRadius: 22, style: .continuous)
				.fill(Color(uiColor: .secondarySystemGroupedBackground))
		)
		.animation(.smooth, value: phase)
	}

	private func _prominentButton(title: String, systemImage: String, color: Color) -> some View {
		HStack(spacing: 8) {
			Image(systemName: systemImage)
			Text(.localized(title))
				.font(.headline)
		}
		.foregroundStyle(.white)
		.frame(maxWidth: .infinity)
		.frame(minHeight: 48)
		.background(
			RoundedRectangle(cornerRadius: 15, style: .continuous)
				.fill(color)
		)
	}

	private func _dismissInstallError() {
		_installError = nil
		guard let original = app.id else { return }
		autoSignManager.clearInstallError(for: AppBundleIdentifierPreferences.shared.identifier(for: original))
		autoSignManager.clearInstallError(for: original)
	}

	private func _provenance() -> SourceAppProvenance? {
		guard let source else { return nil }
		return SourceAppProvenance(sourceURL: sourceURL, repository: source, app: app)
	}

	private func _dismissAndPresentSign(_ imported: Imported) {
		guard let uuid = imported.uuid else {
			_signingApp = imported
			return
		}
		if autoSignManager.rememberedSigningChoice(for: uuid) != nil {
			autoSignManager.requestSignAndInstall(app: imported)
			return
		}
		let available = AppOperations.directImportSigningChoices(for: imported, respectAutoSign: false) ?? []
		if available.count > 1 {
			_pendingNeedsSignImport = imported
			_needsSignChoices = available
			_choosingNeedsSign = true
		} else if let single = available.first {
			_pendingNeedsSignImport = imported
			_executeNeedsSign(using: single)
		} else {
			_signingApp = imported
		}
	}

	private func _executeNeedsSign(using choice: SourceSigningChoice) {
		guard let imported = _pendingNeedsSignImport ?? _newestImported, let uuid = imported.uuid else { return }
		_pendingNeedsSignImport = nil
		switch choice {
		case .personal:
			autoSignManager.enqueueImported(uuid: uuid, force: true, signingChoice: choice)
		case .localCertificate:
			if autoSignManager.isAutoSignEnabled {
				autoSignManager.enqueueImported(uuid: uuid, force: true, signingChoice: choice)
			} else {
				_signingApp = imported
			}
		case .downloadOnly:
			if autoSignManager.isAutoSignEnabled {
				autoSignManager.requestSignAndInstall(app: imported)
			} else {
				_signingApp = imported
			}
		}
	}
}

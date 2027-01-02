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
	let installTarget: String?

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
			queued: queueJobs.contains { $0.appIdentifier == targetIdentifier || (installTarget != nil && $0.appIdentifier == installTarget) }
                || SourceAccessManager.shared.hasActiveApplication(identifier ?? "")
                || SourceAccessManager.shared.hasActiveApplication(targetIdentifier ?? "")
                || installTarget.map { SourceAccessManager.shared.hasActiveApplication($0) } == true,
			signed: newestSigned != nil,
			installed: newestSigned?.uuid.map { autoSignManager.confirmedInstallUUIDs.contains($0) } ?? false,
			imported: newestImported != nil
		)
	}
}

private struct SourceInstallButton<Label: View>: View {
    let app: ASRepository.App
    let provenance: SourceAppProvenance?
    let cached: (any AppInfoPresentable)?
    let isUpdate: Bool
    let onStart: (String?) -> Void
    @ViewBuilder let label: () -> Label

    @State private var confirming = false

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if isUpdate, let url = app.currentDownloadUrl {
                if AppOperations.obtain(url: url, id: app.currentUniqueId, provenance: provenance, signingChoice: nil) {
                    onStart(nil)
                }
            } else {
                confirming = true
            }
        } label: {
            label()
        }
        .disabled(cached == nil && app.currentDownloadUrl == nil)
        .sheet(isPresented: $confirming) {
            SourceInstallConfirmation(app: app, cached: cached) { identifier, choice in
                let signer = AutoSignManager.shared
                if let cached {
                    if let choice {
                        signer.enqueueSourceInstall(app: cached, identifier: identifier, choice: choice)
                    } else if let signed = cached as? Signed, signed.identifier == identifier {
                        signer.enqueueInstall(app: signed)
                    }
                } else if let url = app.currentDownloadUrl {
                    _ = DownloadManager.shared.startDownload(
                        from: url, id: app.currentUniqueId, sourceProvenance: provenance,
                        signingChoice: choice, installIdentifier: choice == .downloadOnly ? nil : identifier
                    )
                }
                onStart(identifier)
            }
        }
    }
}

private struct SourceInstallConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    let app: ASRepository.App
    let cached: (any AppInfoPresentable)?
    let confirm: (String, SourceSigningChoice?) -> Void
    let choices: [SourceSigningChoice]
    let offerSignedPackage: Bool
    @State private var identifier: String
    @State private var choice: SourceSigningChoice?

    init(app: ASRepository.App, cached: (any AppInfoPresentable)?, confirm: @escaping (String, SourceSigningChoice?) -> Void) {
        self.app = app
        self.cached = cached
        self.confirm = confirm
        let target = AppOperations.sourceInstallIdentifier(for: cached, sourceIdentifier: app.id)
        let signed = cached as? Signed
        let cachedChoice = signed.flatMap { UpdateSigningIdentity($0)?.choice }
        let previous = signed?.identifier == target ? cachedChoice :
            AppOperations.installed(for: target).flatMap { UpdateSigningIdentity($0)?.choice }
        let methods = AppOperations.sourceInstallChoices(bundle: app.id ?? target, target: target, app: cached)
        let preferred = SigningChoiceMemory.load(for: cached?.uuid) ?? previous ?? methods.first {
            if case .localCertificate = $0 { return true }
            return false
        }
        offerSignedPackage = signed != nil && !methods.contains { $0 == cachedChoice }
        let canReuse = offerSignedPackage && signed?.identifier == target
        let allowDownload = cached == nil && (methods.isEmpty || !AutoSignManager.shared.isAutoSignEnabled)
        choices = allowDownload ? methods + [.downloadOnly] : methods
        _identifier = State(initialValue: target)
        _choice = State(initialValue: canReuse ? nil : choices.first { $0 == preferred } ?? choices.first)
    }

    private var target: String { identifier.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var issue: String? {
        if choice == .downloadOnly { return nil }
        if let error = AppBundleIdentifierPreferences.validationError(for: target) { return error }
        if choice == nil && offerSignedPackage && target != cached?.identifier && !choices.isEmpty {
            return "修改 Bundle ID 后需要重新签名，请选择签名方式。"
        }
        if choice == nil && (!offerSignedPackage || target != cached?.identifier) {
            return "请先导入有效证书，或登录 Apple 账号并完成设备配对。"
        }
        if case .personal = choice, !AppOperations.supportsPersonalIdentifier(target) {
            return "此 Bundle ID 不支持个人签名，请更换签名方式或修改 Bundle ID。"
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("签名方式") {
                    if offerSignedPackage {
                        method("使用已签名包", nil)
                    }
                    ForEach(choices, id: \.self) { item in
                        method(AppOperations.signingChoiceTitle(item), item)
                    }
                    if choices == [.downloadOnly] {
                        Text("暂无可用签名方式。下载后可导入证书，或登录 Apple 账号并完成设备配对。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextField("com.example.app", text: $identifier, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .disabled(choice == .downloadOnly)
                        .accessibilityIdentifier("source.install.identifier")
                } header: {
                    Text("Bundle ID")
                } footer: {
                    if let issue {
                        Text(issue).foregroundStyle(.orange)
                    } else if choice != .downloadOnly {
                        Text("使用新的 Bundle ID 可另装一份。修改仅对本次安装生效。")
                    }
                }
            }
            .navigationTitle(app.currentName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(choice == .downloadOnly ? "下载" : "安装") {
                        dismiss()
                        confirm(target, choice)
                    }
                    .disabled(issue != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func method(_ title: String, _ item: SourceSigningChoice?) -> some View {
        Button { choice = item } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if choice == item { Image(systemName: "checkmark") }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(choice == item ? .isSelected : [])
    }
}

// MARK: - Inline Get button (lists & carousels)
struct WSOneViewGetButton: View {
	let idleTitle: String
	let showsOpen: Bool
	let sourceURL: URL?
	let source: ASRepository?
	let app: ASRepository.App

	init(sourceURL: URL?, source: ASRepository?, app: ASRepository.App, idleTitle: String = "Get", showsOpen: Bool = true) {
		self.idleTitle = idleTitle
		self.showsOpen = showsOpen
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
	@State private var _installTarget: String?

	var body: some View {
		let tracker = OneViewTracker(sourceURL: sourceURL, source: source, app: app, startedAt: _startedAt, installTarget: _installTarget)
		let resolved = tracker.phase(
			downloadManager: downloadManager,
			autoSignManager: autoSignManager,
			signed: Array(_signedApps),
			imported: Array(_importedApps)
		)

		let phase: OneViewPhase = !showsOpen && resolved == .installed ? .ready : resolved
		Group {
			let phase: OneViewPhase = (phase == .idle && _tappedGet) ? .preparing : phase
			switch phase {
			case .idle, .needsSign, .ready:
                let update = phase == .idle && updateManager.hasUpdate(for: app, sourceURL: sourceURL)
                let cached: (any AppInfoPresentable)? = phase == .ready ? _newestSigned() : _newestImported()
                SourceInstallButton(app: app, provenance: _provenance(), cached: cached, isUpdate: update) { target in
                    _installTarget = target
                    _startedAt = Date()
                    _tappedGet = downloadManager.getDownload(by: app.currentUniqueId) != nil
                } label: {
                    WSSearchCapsuleLabel(title: update ? "Update" : phase == .idle ? idleTitle : phase.buttonTitle)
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
            let resolved = _installTarget.flatMap { errors[$0] } ?? errors[AppBundleIdentifierPreferences.shared.identifier(for: original)] ?? errors[original]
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
        .disabled(phase != .installed && !SourcePolicy.isEnabled(url: sourceURL, identifier: source?.id))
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
        autoSignManager.clearInstallError(for: _installTarget)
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
	@State private var _tappedGet = false
	@State private var _installError: String?
	@State private var _installTarget: String?

	private var tracker: OneViewTracker {
		OneViewTracker(sourceURL: sourceURL, source: source, app: app, startedAt: _startedAt, installTarget: _installTarget)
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
                let resolved = _installTarget.flatMap { errors[$0] } ?? errors[AppBundleIdentifierPreferences.shared.identifier(for: original)] ?? errors[original]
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
			case .idle, .needsSign, .ready:
                let update = phase == .idle && updateManager.hasUpdate(for: app, sourceURL: sourceURL)
                let cached: (any AppInfoPresentable)? = phase == .ready ? _newestInstalled : _newestImported
                SourceInstallButton(app: app, provenance: _provenance(), cached: cached, isUpdate: update) { target in
                    _installTarget = target
                    _startedAt = Date()
                    _tappedGet = _download != nil
                } label: {
                    _prominentButton(title: update ? "Update" : phase.buttonTitle, systemImage: "arrow.down.circle.fill", color: .accentColor)
                }
                .buttonStyle(.plain)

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
        autoSignManager.clearInstallError(for: _installTarget)
	}

	private func _provenance() -> SourceAppProvenance? {
		guard let source else { return nil }
		return SourceAppProvenance(sourceURL: sourceURL, repository: source, app: app)
	}
}

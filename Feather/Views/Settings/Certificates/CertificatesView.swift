//
//  CertificatesView.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import SwiftUI
import CoreData
import NimbleViews

// MARK: - View
struct CertificatesView: View {
	@AppStorage("feather.selectedCert") private var _storedSelectedCert: Int = 0
	@Environment(\.dismiss) private var _dismiss

	@State private var _isAddingPresenting = false
	@State private var _isRenamingPresenting = false
	@State private var _isSelectedInfoPresenting: CertificatePair?
	@State private var _certToRename: CertificatePair?
	@State private var _newNickname: String = ""
	@State private var _renewMessage: String?
	@State private var _revocationMessage: String?
	@State private var _reinstallEverything = false

	// MARK: Fetch
	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var _certificates: FetchedResults<CertificatePair>

	@FetchRequest(
		entity: Signed.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)],
		animation: .snappy
	) private var _signedApps: FetchedResults<Signed>

	private var _bindingSelectedCert: Binding<Int>?
	private var _selectedCertBinding: Binding<Int> {
		_bindingSelectedCert ?? $_storedSelectedCert
	}
	private var _isSelectionMode: Bool { _bindingSelectedCert != nil }

	init(selectedCert: Binding<Int>? = nil) {
		self._bindingSelectedCert = selectedCert
	}

	private var _eligibleLatestSignedApps: [Signed] {
		AppInventory.applications(_signedApps.map { $0 as any AppInfoPresentable })
			.compactMap { $0.latestSigned as? Signed }
			.filter(AppOperations.isAllowed)
	}

	private var _bestCertificate: CertificatePair? {
		_certificates
			.filter { !$0.revoked && ($0.expiration.map { $0.timeIntervalSinceNow > 86400 } ?? true) }
			.max { ($0.expiration ?? .distantPast) < ($1.expiration ?? .distantPast) }
	}

	// MARK: Body
	var body: some View {
		Group {
			if _isSelectionMode {
				_selectionList
			} else {
				_managementForm
			}
		}
		.navigationTitle(_isSelectionMode ? .localized("Certificates") : "证书与健康")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			if !_isSelectionMode {
				NBToolbarButton(
					systemImage: "plus",
					style: .icon,
					placement: .topBarTrailing
				) {
					_isAddingPresenting = true
				}
			}
		}
		.sheet(item: $_isSelectedInfoPresenting) { cert in
			CertificatesInfoView(cert: cert)
		}
		.sheet(isPresented: $_isAddingPresenting) {
			CertificatesAddView()
				.presentationDetents([.medium])
		}
		.alert(.localized("Change Nickname"), isPresented: $_isRenamingPresenting, presenting: _certToRename) { cert in
			TextField(.localized("Nickname"), text: $_newNickname)
			Button(.localized("Cancel"), role: .cancel) { }
			Button(.localized("OK")) {
				cert.nickname = _newNickname.isEmpty ? nil : _newNickname
				Storage.shared.saveContext()
			}
		}
	}
}

// MARK: - Selection Mode (pushed from SigningView)
extension CertificatesView {
	private var _selectionList: some View {
		NBGrid {
			ForEach(Array(_certificates.enumerated()), id: \.element.uuid) { index, cert in
				_selectionCellButton(for: cert, at: index)
			}
		}
		.overlay {
			if _certificates.isEmpty {
				_emptyOverlay
			}
		}
	}

	@ViewBuilder
	private func _selectionCellButton(for cert: CertificatePair, at index: Int) -> some View {
		let cornerRadius = {
			if #available(iOS 26.0, *) {
				28.0
			} else {
				10.5
			}
		}()

		Button {
			_selectedCertBinding.wrappedValue = index
			_dismiss()
		} label: {
			CertificatesCellView(cert: cert)
				.padding()
				.background(
					RoundedRectangle(cornerRadius: cornerRadius)
						.fill(Color(uiColor: .quaternarySystemFill))
				)
				.overlay(
					RoundedRectangle(cornerRadius: cornerRadius)
						.strokeBorder(
							_selectedCertBinding.wrappedValue == index ? Color.accentColor : Color.clear,
							lineWidth: 2
						)
				)
				.contextMenu {
					_contextActions(for: cert)
				}
				.transaction {
					$0.animation = nil
				}
		}
		.buttonStyle(.plain)
	}
}

// MARK: - Management Mode (Settings -> Certificates & Health)
extension CertificatesView {
	private var _managementForm: some View {
		let activeApps = _eligibleLatestSignedApps
		return Form {
			if _certificates.isEmpty {
				Section {
					_emptyOverlay
						.frame(maxWidth: .infinity)
						.padding(.vertical, 20)
				}
			} else {
				Section {
					ForEach(Array(_certificates.enumerated()), id: \.element.uuid) { index, cert in
						_managementRow(cert: cert, index: index, activeApps: activeApps)
							.contextMenu {
								_contextActions(for: cert)
								if cert.isDefault != true {
									Divider()
									_deleteAction(for: cert)
								}
							}
					}
				} header: {
					Text("已导入证书")
				} footer: {
					Text("点击证书可查看权限、设备和描述文件详情；点击右侧按钮切换默认签名证书。更改默认证书不会批量重签已有应用。")
				}

				Section {
					Button {
						_checkRevocations()
					} label: {
						Label("立即检查撤销状态", systemImage: "shield.lefthalf.filled")
					}
					.disabled(_certificates.isEmpty)

					Button {
						_renewAll(activeApps)
					} label: {
						Label("用最优证书续签全部应用", systemImage: "checkmark.seal.fill")
					}
					.disabled(_bestCertificate == nil || activeApps.isEmpty)

					Button {
						_reinstallEverything = true
					} label: {
						Label("重新安装全部启用源应用", systemImage: "arrow.clockwise.circle.fill")
					}
					.disabled(activeApps.isEmpty)
					.confirmationDialog(
						.localized("Reinstall all apps?"),
						isPresented: $_reinstallEverything,
						titleVisibility: .visible
					) {
						Button(String.localized("Reinstall %lld apps", arguments: activeApps.count)) {
							for app in activeApps {
								AutoSignManager.shared.enqueueInstall(app: app)
							}
							_revocationMessage = nil
							_renewMessage = "已将 \(activeApps.count) 个应用的最新签名包加入安装队列。"
						}
						Button(.localized("Cancel"), role: .cancel) {}
					} message: {
						Text("将使用当前已签名包重新准备安装这 \(activeApps.count) 个启用来源的应用，不包含历史旧副本。")
					}
				} header: {
					Text("维护与健康")
				} footer: {
					Text("证书到期自动续签与撤销自动重签可在「设置 → 自动签名与续签」中开启或调整。")
				}

				if let message = _revocationMessage ?? _renewMessage {
					Section {
						Text(message)
							.font(.footnote)
							.foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
			}
		}
	}

	@ViewBuilder
	private func _managementRow(cert: CertificatePair, index: Int, activeApps: [Signed]) -> some View {
		let days = cert.expiration.map { Int($0.timeIntervalSinceNow / 86400) }
		let isSelected = _selectedCertBinding.wrappedValue == index
		let appCount = activeApps.filter { $0.certificate == cert }.count

		HStack(spacing: 12) {
			Button {
				_isSelectedInfoPresenting = cert
			} label: {
				HStack(spacing: 12) {
					CertHealthView.ExpiryRingView(
						fraction: _ringFraction(days: days, revoked: cert.revoked),
						color: _ringColor(days: days, revoked: cert.revoked)
					)
					VStack(alignment: .leading, spacing: 3) {
						HStack(spacing: 6) {
							Text(cert.nickname ?? .localized("Certificate"))
								.font(.body.weight(.semibold))
								.foregroundStyle(.primary)
								.lineLimit(1)
							if cert.ppQCheck == true {
								Text("PPQ")
									.font(.caption2.weight(.semibold))
									.foregroundStyle(.red)
									.padding(.horizontal, 5)
									.padding(.vertical, 1)
									.background(Capsule().fill(Color.red.opacity(0.12)))
							}
						}
						if cert.revoked {
							Text("已撤销")
								.font(.caption.weight(.semibold))
								.foregroundStyle(.red)
						} else if let days {
							Text(days < 0 ? "已过期" : "剩余 \(days) 天")
								.font(.caption)
								.foregroundStyle(days <= 3 ? .orange : .secondary)
						} else {
							Text("无到期信息")
								.font(.caption)
								.foregroundStyle(.secondary)
						}
						Text(appCount == 0 ? "暂无应用使用" : "\(appCount) 个应用正在使用")
							.font(.caption2)
							.foregroundStyle(.tertiary)
					}
					Spacer(minLength: 4)
				}
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)

			Button {
				_selectedCertBinding.wrappedValue = index
			} label: {
				if isSelected {
					Label("默认", systemImage: "checkmark.circle.fill")
						.font(.caption.weight(.semibold))
						.foregroundStyle(.tint)
						.padding(.horizontal, 10)
						.padding(.vertical, 6)
						.background(Capsule().fill(Color.accentColor.opacity(0.12)))
				} else {
					Text("设为默认")
						.font(.caption.weight(.medium))
						.foregroundStyle(.secondary)
						.padding(.horizontal, 10)
						.padding(.vertical, 6)
						.background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
				}
			}
			.buttonStyle(.plain)
		}
		.padding(.vertical, 3)
	}

	@ViewBuilder
	private var _emptyOverlay: some View {
		ContentUnavailableView {
			Label(.localized("No Certificates"), systemImage: "questionmark.folder.fill")
		} description: {
			Text(.localized("Get started signing by importing your first certificate."))
		} actions: {
			Button {
				_isAddingPresenting = true
			} label: {
				NBButton(.localized("Import"), style: .text)
			}
		}
	}

	private func _ringFraction(days: Int?, revoked: Bool) -> Double {
		if revoked { return 0.02 }
		guard let days, days > 0 else { return 0.02 }
		return min(Double(days) / 30.0, 1.0)
	}

	private func _ringColor(days: Int?, revoked: Bool) -> Color {
		if revoked { return .red }
		guard let days else { return .secondary }
		if days <= 0 { return .red }
		if days <= 3 { return .orange }
		return .green
	}

	private func _checkRevocations() {
		UIImpactFeedbackGenerator(style: .medium).impactOccurred()
		let certs = Storage.shared.getAllCertificates()
		for cert in certs {
			Storage.shared.revokagedCertificate(for: cert)
		}
		_renewMessage = nil
		_revocationMessage = certs.isEmpty
			? .localized("No certificates to check.")
			: "已向 Apple 发起 \(certs.count) 张证书的撤销状态检查，如有变更将自动更新状态。"
	}

	private func _renewAll(_ apps: [Signed]) {
		guard let best = _bestCertificate else { return }
		UIImpactFeedbackGenerator(style: .medium).impactOccurred()

		var queued = 0
		var skipped: [String] = []
		for app in apps {
			let options = AppOperations.signingOptions(for: app, base: .defaultOptions, updating: app)
			if let issue = AppOperations.signingError(for: app, certificate: best, targetIdentifier: options.appIdentifier) {
				skipped.append("\(app.name ?? app.identifier ?? "应用")：\(issue)")
				continue
			}
			AutoSignManager.shared.enqueue(app: app, reason: .renewal, certificate: best, options: options, force: true)
			queued += 1
		}

		_revocationMessage = nil
		if skipped.isEmpty {
			_renewMessage = queued == 0
				? "没有可续签的应用。"
				: "已将 \(queued) 个应用加入重签队列。"
		} else {
			let summary = queued > 0 ? "已将 \(queued) 个应用加入重签队列，跳过 \(skipped.count) 个不兼容应用：" : "以下 \(skipped.count) 个应用与所选证书不兼容，未重签："
			_renewMessage = ([summary] + skipped).joined(separator: "\n")
		}
	}

	@ViewBuilder
	private func _deleteAction(for cert: CertificatePair) -> some View {
		Button(.localized("Delete"), systemImage: "trash", role: .destructive) {
			Storage.shared.deleteCertificate(for: cert)
		}
	}

	@ViewBuilder
	private func _contextActions(for cert: CertificatePair) -> some View {
		Button(.localized("Get Info"), systemImage: "info.circle") {
			_isSelectedInfoPresenting = cert
		}
		Button(.localized("Change Nickname"), systemImage: "pencil") {
			_newNickname = cert.nickname ?? ""
			_certToRename = cert
			_isRenamingPresenting = true
		}
		Divider()
		Button(.localized("Check Revokage"), systemImage: "person.text.rectangle") {
			Storage.shared.revokagedCertificate(for: cert)
		}
	}
}

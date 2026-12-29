//
//  OnDevicePairingSheet.swift
//  Feather (Remote Pairing)
//

import SwiftUI
import UIKit

struct OnDevicePairingSheet: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var scenePhase
	@ObservedObject private var remote = RemotePairingInstallation.shared
	@StateObject private var host = RemotePairingOnDeviceHost()
	@State private var copiedPin = false
	@State private var shortcutHint = ""
	@State private var hasExported = false
	@State private var exportFeedback = ""
	@State private var exportFailed = false
	@State private var confirmingDiscard = false

	let mode: RemotePairingOnDeviceHost.Mode
	let onConnectAfterSuccess: () -> Void

	init(
		mode: RemotePairingOnDeviceHost.Mode = .saveToSignOs,
		onConnectAfterSuccess: @escaping () -> Void = {}
	) {
		self.mode = mode
		self.onConnectAfterSuccess = onConnectAfterSuccess
	}

	private var hostName: String {
		mode.hostName
	}

	private var hasUnexportedResult: Bool {
		guard !mode.savesToKeychain, !hasExported else { return false }
		if case .succeeded = host.phase { return host.exportedPairData != nil }
		return false
	}

	private var currentStep: Int {
		switch host.phase {
		case .idle, .starting, .listening:
			return 1
		case .handshaking, .pinReady:
			return 2
		case .succeeded:
			return 3
		case .failed:
			return 0
		}
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				VStack(spacing: 16) {
					statusCard

					if !mode.savesToKeychain && host.isActive {
						calloutCard(
							icon: "square.and.arrow.up.on.square",
							tint: .accentColor,
							title: "独立配对模式",
							message: "本次生成的配对文件仅用于导出给本机其他工具（如 OpenMinis），不会覆盖或断开 SignOs 当前配对。"
						)
					}

					if let retryHint = host.retryHint, host.isActive {
						calloutCard(
							icon: "arrow.clockwise.circle.fill",
							tint: .orange,
							title: "请重新选择「\(hostName)」",
							message: retryHint
						)
					}

					if host.isActive && host.notificationStatus == .denied {
						VStack(alignment: .leading, spacing: 10) {
							calloutCard(
								icon: "bell.slash.fill",
								tint: .secondary,
								title: "通知权限未开启",
								message: "在系统「设置」中点选「\(hostName)」后，可切回本页查看并复制 6 位配对码；也可开启通知以直接通过顶部横幅显示。"
							)
							Button("前往开启 SignOs 通知") {
								if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
									UIApplication.shared.open(url)
								}
							}
							.font(.footnote.weight(.medium))
							.padding(.horizontal, 4)
						}
					}

					if host.isActive {
						stepsCard
					}
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 20)
			}
			.background(Color(uiColor: .systemGroupedBackground))
			.navigationTitle(mode.savesToKeychain ? "本机免电脑配对" : "新建独立配对并导出")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					if case .succeeded = host.phase {
						EmptyView()
					} else {
						Button("取消") {
							Task {
								await host.cancel()
								dismiss()
							}
						}
					}
				}
				ToolbarItem(placement: .confirmationAction) {
					if case .succeeded = host.phase {
						Button(hasUnexportedResult ? "关闭" : "完成") {
							if hasUnexportedResult {
								confirmingDiscard = true
							} else {
								dismiss()
							}
						}
					}
				}
			}
			.confirmationDialog(
				"尚未导出本次生成的配对文件，关闭后临时数据将被清除。",
				isPresented: $confirmingDiscard,
				titleVisibility: .visible
			) {
				Button("放弃并关闭", role: .destructive) {
					dismiss()
				}
				Button("继续导出", role: .cancel) {}
			}
			.safeAreaInset(edge: .bottom) {
				bottomActions
			}
		}
		.interactiveDismissDisabled(host.isActive || hasUnexportedResult)
		.task {
			await host.start(mode: mode)
		}
		.onChange(of: scenePhase) { _, phase in
			if phase == .active {
				Task { await host.refreshNotificationStatus() }
			}
		}
		.onDisappear {
			Task { await host.cleanupAfterDismiss() }
		}
	}

	@ViewBuilder
	private var statusCard: some View {
		VStack(spacing: 14) {
			switch host.phase {
			case .idle, .starting:
				ProgressView()
					.controlSize(.large)
					.padding(.top, 6)
				Text("正在准备本机配对广播…")
					.font(.headline)
				Text("正在初始化本地网络服务与后台保活，请稍候。")
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)

			case .listening(let hostName, _, let advertising):
				Image(systemName: "iphone.radiowaves.left.and.right")
					.font(.system(size: 44, weight: .medium))
					.foregroundStyle(advertising ? Color.accentColor : Color.secondary)
					.symbolEffect(.variableColor.iterative, isActive: advertising)
					.padding(.top, 4)

				Text(advertising ? "等待系统发起配对" : "正在开启本地配对广播…")
					.font(.headline)

				Text(
					advertising
						? "已广播为「\(hostName)」，后台保活运行中。现在可直接切到系统「设置」完成配对。"
						: "正在向本地网络注册「\(hostName)」，若系统弹出“本地网络”权限提示请点允许。"
				)
				.font(.subheadline)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)

			case .handshaking:
				ProgressView()
					.controlSize(.large)
					.padding(.top, 6)
				Text("已收到设备连接，正在握手…")
					.font(.headline)
				Text("请保持系统「设置」页面打开，配对码即将生成。")
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)

			case .pinReady(let pin):
				Text("请在系统「设置」中输入配对码")
					.font(.subheadline.weight(.medium))
					.foregroundStyle(.secondary)

				Text(RemotePairingOnDevicePolicy.formatPin(pin))
					.font(.system(size: 40, weight: .bold, design: .rounded))
					.monospacedDigit()
					.tracking(2)
					.foregroundStyle(.primary)
					.padding(.vertical, 6)
					.padding(.horizontal, 20)
					.background(
						RoundedRectangle(cornerRadius: 14, style: .continuous)
							.fill(Color(uiColor: .tertiarySystemGroupedBackground))
					)

				Button {
					UIPasteboard.general.string = pin
					UINotificationFeedbackGenerator().notificationOccurred(.success)
					copiedPin = true
					Task {
						try? await Task.sleep(for: .seconds(2))
						copiedPin = false
					}
				} label: {
					Label(copiedPin ? "已复制配对码" : "复制配对码", systemImage: copiedPin ? "checkmark" : "doc.on.doc")
						.font(.subheadline.weight(.medium))
				}
				.buttonStyle(.bordered)
				.controlSize(.small)

				Text("配对码已同步通过通知推送，无需来回切换即可在「设置」顶部查看。")
					.font(.footnote)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)

			case .succeeded(let deviceName, _):
				Image(systemName: "checkmark.circle.fill")
					.font(.system(size: 52))
					.foregroundStyle(.green)
					.padding(.top, 4)

				if mode.savesToKeychain {
					Text("本机配对完成")
						.font(.title3.weight(.semibold))

					Text(
						deviceName.map { "已将「\($0)」的 Remote Pairing 配对文件安全保存到本机钥匙串。" }
							?? "已将 Remote Pairing 配对文件安全保存到本机钥匙串。"
					)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)

					if remote.connected {
						Label("Remote Pairing 隧道已自动连通", systemImage: "bolt.horizontal.circle.fill")
							.font(.footnote.weight(.medium))
							.foregroundStyle(.green)
							.padding(.top, 2)
					} else {
						Text("开启 Quantumult X 或 LocalDevVPN 等回环 VPN 后，点击下方按钮即可建立隧道。")
							.font(.footnote)
							.foregroundStyle(.secondary)
							.multilineTextAlignment(.center)
					}
				} else {
					Text("独立配对完成")
						.font(.title3.weight(.semibold))

					Text(
						deviceName.map { "已为「\($0)」生成独立的 Remote Pairing 配对文件，未修改 SignOs 当前配对。请立即导出到「文件」App（如“我的 iPhone → Minis”），关闭此页后临时数据将自动清除。" }
							?? "已生成独立的 Remote Pairing 配对文件，未修改 SignOs 当前配对。请立即导出到「文件」App，关闭此页后临时数据将自动清除。"
					)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)

					if !exportFeedback.isEmpty {
						Label(
							exportFeedback,
							systemImage: exportFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
						)
						.font(.footnote.weight(.medium))
						.foregroundStyle(exportFailed ? Color.orange : Color.green)
						.padding(.top, 2)
					}
				}

			case .failed(let message):
				Image(systemName: "exclamationmark.triangle.fill")
					.font(.system(size: 46))
					.foregroundStyle(.orange)
					.padding(.top, 4)

				Text("本机配对未完成")
					.font(.headline)

				Text(message)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
			}
		}
		.frame(maxWidth: .infinity)
		.padding(20)
		.background(
			RoundedRectangle(cornerRadius: 16, style: .continuous)
				.fill(Color(uiColor: .secondarySystemGroupedBackground))
		)
	}

	private var stepsCard: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text("操作步骤")
				.font(.subheadline.weight(.semibold))
				.foregroundStyle(.secondary)

			stepRow(
				number: 1,
				title: "在「开发者模式」中选择「Pair with \(hostName)」",
				detail: "点击下方「打开『开发者模式』」（或前往「设置 → 隐私与安全 → 开发者模式」），确保已开启开发者模式，在「其他设备」中轻点「Pair with \(hostName)」并点「配对」。"
			)
			Divider()
			stepRow(
				number: 2,
				title: "先输锁屏密码，再输 6 位配对码",
				detail: mode.savesToKeychain
					? "系统会先验证你的 iPhone 锁屏密码；通过后顶部会弹出 \(hostName) 的 6 位配对码通知，再输入这 6 位数字即可自动保存。"
					: "系统会先验证你的 iPhone 锁屏密码；通过后顶部会弹出 \(hostName) 的 6 位配对码通知，输入完成后切回 SignOs 导出 pairing.plist。"
			)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(16)
		.background(
			RoundedRectangle(cornerRadius: 16, style: .continuous)
				.fill(Color(uiColor: .secondarySystemGroupedBackground))
		)
	}

	private func stepRow(number: Int, title: String, detail: String) -> some View {
		let isCurrent = currentStep == number
		let isCompleted = currentStep > number
		return HStack(alignment: .top, spacing: 12) {
			ZStack {
				Circle()
					.fill(isCompleted ? Color.green : isCurrent ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
					.frame(width: 24, height: 24)
				if isCompleted {
					Image(systemName: "checkmark")
						.font(.caption.weight(.bold))
						.foregroundStyle(.white)
				} else {
					Text("\(number)")
						.font(.caption.weight(.bold))
						.foregroundStyle(isCurrent ? .white : .secondary)
				}
			}
			.padding(.top, 1)

			VStack(alignment: .leading, spacing: 3) {
				Text(title)
					.font(.subheadline.weight(.semibold))
					.foregroundStyle(isCurrent || isCompleted ? .primary : .secondary)
				Text(detail)
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
		}
	}

	private func calloutCard(icon: String, tint: Color, title: String, message: String) -> some View {
		HStack(alignment: .top, spacing: 12) {
			Image(systemName: icon)
				.font(.title3)
				.foregroundStyle(tint)
				.padding(.top, 1)
			VStack(alignment: .leading, spacing: 3) {
				Text(title)
					.font(.subheadline.weight(.semibold))
				Text(message)
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(14)
		.background(
			RoundedRectangle(cornerRadius: 14, style: .continuous)
				.fill(Color(uiColor: .secondarySystemGroupedBackground))
		)
	}

	@ViewBuilder
	private var bottomActions: some View {
		VStack(spacing: 10) {
			switch host.phase {
			case .idle, .starting:
				EmptyView()

			case .listening, .handshaking, .pinReady:
				Button {
					Task { await openDeveloperModeSettings() }
				} label: {
					Label("打开「开发者模式」", systemImage: "gear")
						.font(.body.weight(.semibold))
						.frame(maxWidth: .infinity)
						.padding(.vertical, 6)
				}
				.buttonStyle(.borderedProminent)

				HStack(spacing: 14) {
					Button("获取 / 更新「\(HotspotLink.name)」") {
						shareConnectorShortcut()
					}
					.font(.footnote.weight(.medium))
				}

				Text(
					shortcutHint.isEmpty
						? "通过「\(HotspotLink.name)」直达「设置 → 隐私与安全 → 开发者模式」；若尚未更新或未安装该快捷指令，请手动前往并选择「Pair with \(hostName)」。"
						: shortcutHint
				)
				.font(.caption)
				.foregroundStyle(shortcutHint.isEmpty ? Color.secondary : Color.orange)
				.multilineTextAlignment(.center)

			case .succeeded:
				if !mode.savesToKeychain {
					Button {
						exportGeneratedPair()
					} label: {
						Label(
							hasExported ? "再次导出配对文件（pairing.plist）" : "导出配对文件（pairing.plist）",
							systemImage: "square.and.arrow.up"
						)
						.font(.body.weight(.semibold))
						.frame(maxWidth: .infinity)
						.padding(.vertical, 6)
					}
					.buttonStyle(.borderedProminent)
					.disabled(host.exportedPairData == nil)

					Text("配对文件含设备私钥，仅限本机受信任工具使用，切勿发给他人。")
						.font(.caption)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
				} else if remote.connected {
					Button {
						dismiss()
					} label: {
						Text("完成")
							.font(.body.weight(.semibold))
							.frame(maxWidth: .infinity)
							.padding(.vertical, 6)
					}
					.buttonStyle(.borderedProminent)
				} else {
					Button {
						dismiss()
						onConnectAfterSuccess()
					} label: {
						Label("立即一键重连", systemImage: "bolt.horizontal.fill")
							.font(.body.weight(.semibold))
							.frame(maxWidth: .infinity)
							.padding(.vertical, 6)
					}
					.buttonStyle(.borderedProminent)

					Button("稍后连接") {
						dismiss()
					}
					.font(.subheadline)
					.foregroundStyle(.secondary)
				}

			case .failed:
				Button {
					Task { await host.start(mode: mode) }
				} label: {
					Label("重新开始本机配对", systemImage: "arrow.clockwise")
						.font(.body.weight(.semibold))
						.frame(maxWidth: .infinity)
						.padding(.vertical, 6)
				}
				.buttonStyle(.borderedProminent)
			}
		}
		.padding(.horizontal, 16)
		.padding(.top, 10)
		.padding(.bottom, 12)
		.background(.bar)
	}

	private func openDeveloperModeSettings() async {
		shortcutHint = ""
		guard UIApplication.shared.canOpenURL(HotspotLink.appSchemeURL),
			let url = HotspotLink.runURL(.developerMode)
		else {
			shortcutHint = "未检测到「快捷指令」App，请手动打开系统「设置 → 隐私与安全 → 开发者模式」。"
			return
		}
		let opened = await UIApplication.shared.open(url)
		if !opened {
			shortcutHint = "无法唤起「快捷指令」，请手动打开系统「设置 → 隐私与安全 → 开发者模式」。"
		}
	}

	private func shareConnectorShortcut() {
		do {
			let url = try HotspotLink.shareableShortcutURL()
			UIActivityViewController.show(activityItems: [url])
		} catch {
			shortcutHint = error.localizedDescription
		}
	}

	private func exportGeneratedPair() {
		guard let data = host.exportedPairData else {
			exportFailed = true
			exportFeedback = "未找到可导出的配对数据，请重新配对。"
			return
		}
		exportFailed = false
		exportFeedback = ""
		do {
			try RemotePairingInstallation.presentPairExportSheet(for: data) { completed in
				if completed {
					hasExported = true
					exportFailed = false
					exportFeedback = "已导出 pairing.plist"
				}
			}
		} catch {
			exportFailed = true
			exportFeedback = "导出失败：\(error.localizedDescription)"
		}
	}
}

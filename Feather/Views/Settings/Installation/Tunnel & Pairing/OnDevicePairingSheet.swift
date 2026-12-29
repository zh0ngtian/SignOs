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

	let onConnectAfterSuccess: () -> Void

	private var currentStep: Int {
		switch host.phase {
		case .idle, .starting:
			return 1
		case .listening:
			return remote.network == .wifi ? 2 : 1
		case .handshaking, .pinReady:
			return 3
		case .succeeded:
			return 4
		case .failed:
			return 0
		}
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				VStack(spacing: 16) {
					statusCard

					if let retryHint = host.retryHint, host.isActive {
						calloutCard(
							icon: "arrow.clockwise.circle.fill",
							tint: .orange,
							title: "请重新选择「SignOs」",
							message: retryHint
						)
					}

					if host.isActive && remote.network != .wifi {
						calloutCard(
							icon: "wifi.exclamationmark",
							tint: .orange,
							title: "当前网络为「\(remote.network.rawValue)」，请连接 Wi-Fi",
							message: "iOS 限制首次本机配对不能通过纯蜂窝网络完成。请先连接 Wi-Fi 完成这一次配对；配对成功后，后续纯蜂窝下可通过「一键重连」正常使用。"
						)
					}

					if host.isActive && host.notificationStatus == .denied {
						VStack(alignment: .leading, spacing: 10) {
							calloutCard(
								icon: "bell.slash.fill",
								tint: .secondary,
								title: "通知权限未开启",
								message: "在系统「设置」中点选「SignOs」后，可切回本页查看并复制 6 位配对码；也可开启通知以直接通过顶部横幅显示。"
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
			.navigationTitle("本机免电脑配对")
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
						Button("完成") {
							dismiss()
						}
					}
				}
			}
			.safeAreaInset(edge: .bottom) {
				bottomActions
			}
		}
		.interactiveDismissDisabled(host.isActive)
		.task {
			await host.start()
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

				Text(advertising ? "等待系统发起配对" : "正在开启局域网广播…")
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
				title: "确认 Wi-Fi 与开发者模式已开启",
				detail: "保持 Wi-Fi 开启，并确保已在「设置 → 隐私与安全」中开启开发者模式。"
			)
			Divider()
			stepRow(
				number: 2,
				title: "在系统「设置」中选择「Pair with SignOs」",
				detail: "切到系统「设置 → 隐私与安全 → 开发者模式」，在「其他设备」中轻点「Pair with SignOs」并点「配对」。"
			)
			Divider()
			stepRow(
				number: 3,
				title: "先输锁屏密码，再输 6 位配对码",
				detail: "系统会先验证你的 iPhone 锁屏密码；通过后顶部会弹出 SignOs 的 6 位配对码通知，再输入这 6 位数字即可自动保存。"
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
						? "通过「\(HotspotLink.name)」直达「设置 → 隐私与安全 → 开发者模式」；若尚未更新或未安装该快捷指令，请手动前往并选择「Pair with SignOs」。"
						: shortcutHint
				)
				.font(.caption)
				.foregroundStyle(shortcutHint.isEmpty ? Color.secondary : Color.orange)
				.multilineTextAlignment(.center)

			case .succeeded:
				if remote.connected {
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
					Task { await host.start() }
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
}

//
//  TunnelView.swift
//  Feather (Remote Pairing)
//

import SwiftUI
import NimbleViews

// MARK: - View
struct TunnelView: View {
	private enum ActiveSheet: Identifiable {
		case importPairing
		case onDevicePairing
		case exportNewPairing
		var id: Self { self }
	}

	@ObservedObject private var remote = RemotePairingInstallation.shared
	@State private var activeSheet: ActiveSheet?
	@State private var showingImportResult = false
	@State private var isExportingCurrentPair = false
	@State private var isRemovingPair = false
	@State private var isLocalDevVpnAvailable = false
	@State private var info = ""
	@State private var working = false

	private var supportsOnDevicePairing: Bool {
		RemotePairingOnDevicePolicy.isSupported(
			majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
		)
	}

	private var pairStatusText: String {
		guard remote.hasImportedPair else { return "未配对" }
		if let name = remote.pairedDeviceName, !name.isEmpty {
			return "已配对 · \(name)"
		}
		return "已导入"
	}

	// MARK: Body
	var body: some View {
		Group {
			Section {
				Label(
					remote.status,
					systemImage: remote.connected
						? "checkmark.circle.fill"
						: remote.hasImportedPair ? "link" : "link.badge.plus"
				)
				.font(.headline)
				.foregroundStyle(
					remote.connected
						? Color.green
						: remote.hasImportedPair ? Color.primary : Color.orange
				)
				.sheet(item: $activeSheet) { sheet in
					switch sheet {
					case .importPairing:
						FileImporterRepresentableView(allowedContentTypes: [.data], asCopy: true) { urls in
							activeSheet = nil
							if let url = urls.first {
								importPickedPair(url)
							}
						}
						.ignoresSafeArea()
					case .onDevicePairing:
						OnDevicePairingSheet(mode: .saveToSignOs) {
							reconnectNow()
						}
					case .exportNewPairing:
						OnDevicePairingSheet(mode: .exportOnly())
					}
				}
				.alert("Remote Pairing 配对文件", isPresented: $showingImportResult) {
					Button("好", role: .cancel) {}
				} message: {
					Text(info)
				}
				LabeledContent("当前网络", value: remote.network.rawValue)
				Text(remote.detail)
					.font(.footnote)
					.foregroundStyle(.secondary)

				if remote.hasImportedPair {
					Button {
						reconnectNow()
					} label: {
						HStack {
							if remote.busy || working {
								ProgressView()
									.padding(.trailing, 4)
							}
							Text(remote.connected ? "验证 / 重建隧道" : remote.busy ? "正在重连…" : "一键重连")
						}
					}
					.disabled(remote.busy || working)

					if remote.connected {
						Button("断开连接", role: .destructive) {
							run { await remote.disconnect() }
						}
						.disabled(remote.busy || working)
					}
				} else {
					if supportsOnDevicePairing {
						Button {
							activeSheet = .onDevicePairing
						} label: {
							Label("本机免电脑配对", systemImage: "iphone.radiowaves.left.and.right")
						}
						.disabled(remote.busy || working)
					} else {
						Button {
							activeSheet = .importPairing
						} label: {
							Label("导入 Remote Pairing 配对文件", systemImage: "square.and.arrow.down")
						}
						.disabled(remote.busy || working)
					}
				}
			} header: {
				Text("Remote Pairing 隧道")
			} footer: {
				Text("通过回环 VPN（Quantumult X 或 LocalDevVPN）连接本机 10.7.0.1:49152。Wi-Fi 下静默直连；纯蜂窝网络下打开应用或回前台时会自动调用「\(HotspotLink.name)」短暂关闭蜂窝数据约 3 秒完成重连并恢复蜂窝，不影响通话与蓝牙。隧道建立后可持续复用。")
			}

			Section {
				LabeledContent("配对状态") {
					Text(pairStatusText)
						.font(.caption)
						.foregroundStyle(remote.hasImportedPair ? Color.green : Color.secondary)
				}
				if remote.hasImportedPair && supportsOnDevicePairing {
					Button("本机重新配对（免电脑）", systemImage: "iphone.radiowaves.left.and.right") {
						activeSheet = .onDevicePairing
					}
					.disabled(remote.busy || working)
				} else if !supportsOnDevicePairing {
					Text("当前系统为 iOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)，升级到 iOS 27 及以上可支持免电脑本机配对。")
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
				if remote.hasImportedPair || supportsOnDevicePairing {
					Button("导入 Remote Pairing 配对文件", systemImage: "square.and.arrow.down") {
						activeSheet = .importPairing
					}
					.disabled(remote.busy || working)
				}
				if supportsOnDevicePairing {
					Button("新建独立配对并导出", systemImage: "square.and.arrow.up.on.square") {
						activeSheet = .exportNewPairing
					}
					.disabled(remote.busy || working)
				}
				if remote.hasImportedPair {
					Button("导出当前配对文件", systemImage: "square.and.arrow.up") {
						isExportingCurrentPair = true
					}
					.disabled(remote.busy || working)
					.confirmationDialog(
						supportsOnDevicePairing
							? "配对文件包含本机私钥，仅限本机受信任工具使用，切勿发给他人。建议优先使用「新建独立配对并导出」，避免与其他工具共用同一配对记录。"
							: "配对文件包含本机私钥，仅限本机受信任工具使用，切勿发给他人。",
						isPresented: $isExportingCurrentPair,
						titleVisibility: .visible
					) {
						Button("导出 pairing.plist") {
							exportCurrentPair()
						}
						Button("取消", role: .cancel) {}
					}
				}
				RemotePairingGuide(supportsOnDevicePairing: supportsOnDevicePairing)
				if remote.hasImportedPair {
					Button("移除 Remote Pairing 配对文件", systemImage: "trash", role: .destructive) {
						isRemovingPair = true
					}
					.disabled(remote.busy || working)
					.confirmationDialog("移除后需要重新配对或导入 Remote Pairing 配对文件才能使用此方式安装。", isPresented: $isRemovingPair, titleVisibility: .visible) {
						Button("移除配对文件", role: .destructive) {
							run { try await remote.removePair() }
						}
					}
				}
				if !info.isEmpty {
					Text(info)
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			} header: {
				Text("Remote Pairing 配对")
			} footer: {
				Text("此配对文件用于本地回环（Remote Pairing）下的应用安装、状态查询与个人签名，与「免 VPN 直连」使用的传统 Lockdown 配对文件独立存储、互不覆盖。如需给 OpenMinis 等本机工具提供配对文件，可使用「新建独立配对并导出」保存到「文件」App，不会影响 SignOs 自身配对。")
			}

			Section {
				Button("获取 \(HotspotLink.name)", systemImage: "square.and.arrow.up") {
					shareConnectorShortcut()
				}
				.alert("尚未安装「\(HotspotLink.name)」", isPresented: $remote.missingShortcutPrompt) {
					Button("获取 \(HotspotLink.name)") {
						shareConnectorShortcut()
					}
					Button("取消", role: .cancel) {}
				} message: {
					Text("未在“快捷指令”中找到「\(HotspotLink.name)」。请先获取并添加到“快捷指令”且保留原名，再重试一键重连。")
				}
				if isLocalDevVpnAvailable {
					Button(.localized("Connect to LocalDevVPN"), systemImage: "link") {
						UIApplication.open("localdevvpn://enable?scheme=feather")
					}
				} else {
					Button(.localized("Download LocalDevVPN"), systemImage: "arrow.down.app") {
						UIApplication.open("https://apps.apple.com/us/app/localdevvpn/id6755608044")
					}
				}
			} header: {
				Text("连接助手与回环 VPN")
			} footer: {
				Text("「\(HotspotLink.name)」已合并个人热点控制、蜂窝数据重连与直达开发者模式跳转。存储到“文件”并打开添加，保留原名即可。如使用 Quantumult X，保持开启本机回环即可，无需另行切换 LocalDevVPN。")
			}

			if !remote.events.isEmpty {
				Section("本次连接记录") {
					ForEach(remote.events) { event in
						Text(event.text)
							.font(.footnote.monospacedDigit())
							.foregroundStyle(.secondary)
					}
				}
			}
		}
		.onAppear {
			if let url = URL(string: "localdevvpn://") {
				isLocalDevVpnAvailable = UIApplication.shared.canOpenURL(url)
			} else {
				isLocalDevVpnAvailable = false
			}
		}
		.onChange(of: remote.connected) { _, isConnected in
			if isConnected {
				info = ""
			}
		}
	}

	private func shareConnectorShortcut() {
		do {
			let url = try HotspotLink.shareableShortcutURL()
			UIActivityViewController.show(activityItems: [url])
		} catch {
			info = error.localizedDescription
		}
	}

	private func exportCurrentPair() {
		info = ""
		do {
			let data = try RemotePairingInstallation.pair()
			try RemotePairingInstallation.presentPairExportSheet(for: data) { completed in
				if completed {
					info = "已导出当前 Remote Pairing 配对文件（pairing.plist）。"
				}
			}
		} catch {
			info = "导出失败：\(error.localizedDescription)"
		}
	}

	private func importPickedPair(_ url: URL) {
		working = true
		info = "正在读取并检查配对文件…"
		Task {
			defer { working = false }
			do {
				try await remote.importPairCopy(url)
				info = "已导入 Remote Pairing 配对文件，开启回环 VPN 后即可一键重连。"
			} catch {
				info = "导入失败。\(error.localizedDescription)"
			}
			showingImportResult = true
		}
	}

	private func reconnectNow() {
		run {
			if remote.connected {
				let ok = await remote.probe()
				if !ok {
					try await remote.reconnect(interactive: true)
				}
			} else {
				try await remote.reconnect(interactive: true)
			}
		}
	}

	private func run(_ work: @escaping @MainActor () async throws -> Void) {
		guard !working else { return }
		working = true
		info = ""
		Task {
			defer { working = false }
			do {
				try await work()
			} catch {
				info = error.localizedDescription
			}
		}
	}
}

private struct RemotePairingGuide: View {
	let supportsOnDevicePairing: Bool

	var body: some View {
		DisclosureGroup("如何获取 Remote Pairing 配对文件？") {
			if supportsOnDevicePairing {
				step(
					"方式一：本机免电脑配对（推荐，iOS 27+）",
					"直接点击上方「本机免电脑配对」，SignOs 会在本地网络广播为「SignOs」。切到系统「设置 → 隐私与安全 → 开发者模式」，轻点「Pair with SignOs」并先输入 iPhone 锁屏密码，随后输入顶部通知推送的 6 位配对码即可自动保存，无需电脑或数据线。"
				)
			}
			step(
				supportsOnDevicePairing ? "方式二：通过电脑导出后导入" : "1. 在电脑上生成并导出",
				"使用数据线连接电脑并信任设备，在电脑上打开 iLoader 或 idevice_pair，选择这台设备并导出 Remote Pairing（RPPairing）配对文件。不能使用传统 Lockdown 配对文件。"
			)
			step(
				supportsOnDevicePairing ? "传回并导入" : "2. 传回设备并导入",
				"用隔空投送保存到「文件」App 的“我的 iPhone”，再点击上方「导入 Remote Pairing 配对文件」。配对文件含设备私钥，仅限本机使用，切勿分享。"
			)
		}
	}

	private func step(_ title: String, _ detail: String) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			Text(title).font(.headline)
			Text(detail).font(.subheadline).foregroundStyle(.secondary)
		}
		.accessibilityElement(children: .combine)
	}
}

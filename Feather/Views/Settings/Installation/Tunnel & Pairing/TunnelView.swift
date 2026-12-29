//
//  TunnelView.swift
//  Feather (Remote Pairing)
//

import SwiftUI
import NimbleViews

// MARK: - View
struct TunnelView: View {
	@ObservedObject private var remote = RemotePairingInstallation.shared
	@State private var isImportingPairing = false
	@State private var showingImportResult = false
	@State private var isRemovingPair = false
	@State private var isLocalDevVpnAvailable = false
	@State private var info = ""
	@State private var working = false

	// MARK: Body
	var body: some View {
		Group {
			Section {
				Label(remote.status, systemImage: remote.connected ? "checkmark.circle.fill" : "link")
					.font(.headline)
					.foregroundStyle(remote.connected ? Color.green : Color.primary)
				LabeledContent("当前网络", value: remote.network.rawValue)
				Text(remote.detail)
					.font(.footnote)
					.foregroundStyle(.secondary)
				Button {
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
				} label: {
					HStack {
						if remote.busy || working {
							ProgressView()
								.padding(.trailing, 4)
						}
						Text(remote.connected ? "验证 / 重建隧道" : remote.busy ? "正在重连…" : "一键重连")
					}
				}
				.disabled(remote.busy || working || !remote.hasImportedPair)

				if remote.connected {
					Button("断开连接", role: .destructive) {
						run { await remote.disconnect() }
					}
					.disabled(remote.busy || working)
				}
			} header: {
				Text("Remote Pairing 隧道")
			} footer: {
				Text("通过回环 VPN（Quantumult X 或 LocalDevVPN）连接本机 10.7.0.1:49152。Wi-Fi 下直接建连；蜂窝网络下会调用「\(HotspotLink.name)」开启飞行模式约 3 秒完成配对认证并自动恢复蜂窝，期间通话与数据会短暂中断。隧道建立后可在蜂窝下持续复用，锁屏断开后点按一键重连即可。")
			}

			Section {
				LabeledContent("配对文件") {
					Text(remote.hasImportedPair ? "已导入" : "未导入")
						.font(.caption)
						.foregroundStyle(remote.hasImportedPair ? Color.green : Color.secondary)
				}
				Button("导入 Remote Pairing 配对文件", systemImage: "square.and.arrow.down") {
					isImportingPairing = true
				}
				.disabled(remote.busy || working)
				.sheet(isPresented: $isImportingPairing) {
					FileImporterRepresentableView(allowedContentTypes: [.data], asCopy: true) { urls in
						isImportingPairing = false
						if let url = urls.first {
							importPickedPair(url)
						}
					}
					.ignoresSafeArea()
				}
				.alert("Remote Pairing 配对文件", isPresented: $showingImportResult) {
					Button("好", role: .cancel) {}
				} message: {
					Text(info)
				}
				if remote.hasImportedPair {
					Button("移除 Remote Pairing 配对文件", systemImage: "trash", role: .destructive) {
						isRemovingPair = true
					}
					.disabled(remote.busy || working)
					.confirmationDialog("移除后需要重新导入 Remote Pairing 配对文件才能使用此方式安装。", isPresented: $isRemovingPair, titleVisibility: .visible) {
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
				Text("此配对文件用于设备配对安装（Remote Pairing）下的应用安装、状态查询与个人签名，与「免 VPN 直连」使用的传统 Lockdown 配对文件独立存储、互不覆盖。")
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
				Text("「\(HotspotLink.name)」已合并个人热点控制与飞行模式重连功能。存储到“文件”并打开添加，保留原名即可。如使用 Quantumult X，保持开启本机回环即可，无需另行切换 LocalDevVPN。")
			}

			if !remote.events.isEmpty {
				Section("本次连接记录") {
					ForEach(remote.events.indices, id: \.self) { index in
						Text(remote.events[index])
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
	}

	private func shareConnectorShortcut() {
		do {
			let url = try HotspotLink.shareableShortcutURL()
			UIActivityViewController.show(activityItems: [url])
		} catch {
			info = error.localizedDescription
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

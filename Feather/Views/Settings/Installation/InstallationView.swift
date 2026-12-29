//
//  InstallationView.swift
//  Feather
//
//  Created by samara on 3.06.2025.
//

import SwiftUI
import NimbleViews

// MARK: - View
struct InstallationView: View {
	@AppStorage("Feather.installationMethod") private var _installationMethod: Int = 0
	@ObservedObject private var _direct = DirectInstallation.shared
	@State private var _showMethodChangedAlert = false

	private let _installationMethods: [String] = [
		.localized("Server"),
		.localized("idevice"),
        "免 VPN 直连"
	]
	
	// MARK: Body
	var body: some View {
		NBList("安装与设备连接") {
			Section {
				Picker(.localized("Installation Type"), systemImage: "arrow.down.app", selection: $_installationMethod) {
					ForEach(_installationMethods.indices, id: \.description) { index in
						Text(_installationMethods[index]).tag(index)
					}
				}
			} footer: {
				Text("服务端（推荐）：通过本机服务与 itms-services:// 发起安装，支持 Semi Local 与 Fully Local。\n\nIDevice（高级）：使用回环 VPN 与配对文件直连 installd。\n\n免 VPN 直连：通过本机 Wi-Fi 或个人热点配合 Lockdown 配对文件直接安装，无需 VPN，个人签名也会使用此通道。")
			}
			
			if _installationMethod == 0 {
				ServerView()
			} else if _installationMethod == 1 {
				TunnelView()
            } else if _installationMethod == 2 {
                DirectSettings()
			}

			if _installationMethod != 2 {
				Section {
					NavigationLink {
						DirectConnectionSettingsView()
					} label: {
						LabeledContent("免 VPN 直连与热点") {
							Text(_direct.hasImportedPair ? "已导入配对文件" : "未配置")
								.font(.caption)
								.foregroundStyle(_direct.hasImportedPair ? Color.green : Color.secondary)
						}
					}
				} header: {
					Text("设备直连（状态检测与个人签名共用）")
				} footer: {
					Text("即使使用服务端或 IDevice 安装，也可以在这里统一管理 Lockdown 配对文件与热点助手，供应用页安装状态查询与个人签名共用。")
				}
			}
		}
		.onChange(of: _installationMethod) { newValue in
			guard newValue == 1 else { return }
			_showMethodChangedAlert = true
		}
		.alert(.localized("Advanced Installation Method"), isPresented: $_showMethodChangedAlert) {
			Button(.localized("Switch Back"), role: .destructive) {
				_installationMethod = 0
			}
			Button(.localized("OK"), role: .cancel) {}
		} message: {
			Text(.localized("idevice warning"))
		}


		.animation(.smooth, value: _installationMethod)
	}
}


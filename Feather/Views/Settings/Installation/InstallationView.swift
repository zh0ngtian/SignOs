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
				Text("本地服务器（推荐）：通过本机服务与 itms-services:// 发起安装，支持 Semi Local 与 Fully Local。\n\n设备配对安装（高级）：通过回环 VPN（Quantumult X / LocalDevVPN）与 Remote Pairing 建立持久隧道，同时支持应用安装、状态查询与个人签名；纯蜂窝网络下配合「\(HotspotLink.name)」短暂切换飞行模式即可重连。\n\n免 VPN 直连：通过本机 Wi-Fi 或个人热点配合 Lockdown 配对文件直接安装，无需 VPN；选择此方式时个人签名也会使用此通道。")
			}
			
			if _installationMethod == 0 {
				ServerView()
			} else if _installationMethod == 1 {
				TunnelView()
            } else if _installationMethod == 2 {
                DirectSettings()
			}
		}
		.animation(.smooth, value: _installationMethod)
	}
}


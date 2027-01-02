import SwiftUI

struct AutomationSettingsView: View {
	@AppStorage("SignOs.autoSignEnabled") private var autoSignEnabled = true
	@AppStorage("SignOs.autoDeleteOldVersions") private var autoDeleteOldVersions = true
	@AppStorage("SignOs.installChargingOnly") private var installChargingOnly = false
	@AppStorage("SignOs.notificationsEnabled") private var notificationsEnabled = true
	@AppStorage("SignOs.badgeUpdates") private var badgeUpdates = false
	@AppStorage("SignOs.autoRenewEnabled") private var autoRenewEnabled = true
	@AppStorage("SignOs.renewThresholdDays") private var renewThresholdDays = 3
	@AppStorage("SignOs.selfHealRevoked") private var selfHealRevoked = true

	var body: some View {
		Form {
			Section {
				Toggle("下载后自动签名并准备安装", isOn: $autoSignEnabled)
				Toggle("安装结束后清理旧版本包", isOn: $autoDeleteOldVersions)
				Toggle("仅在充电时自动安装", isOn: $installChargingOnly)
			} header: {
				Text("自动签名与安装")
			} footer: {
				Text("关闭自动签名后，可在软件源安装时选择“仅下载”，稍后手动签名。明确选择签名方式并确认安装后，将按本次选择签名。旧版本包只会在观察到安装结束信号后清理。")
			}

			Section {
				Toggle("启用通知提醒", isOn: $notificationsEnabled)
				Toggle("应用图标显示可更新角标", isOn: $badgeUpdates)
			} header: {
				Text("通知与角标")
			} footer: {
				Text("用于在后台下载完成、签名失败或等待确认安装时发出系统通知。")
			}

			Section {
				Toggle("证书到期前自动续签", isOn: $autoRenewEnabled)
				Stepper("提前 \(renewThresholdDays) 天续签", value: $renewThresholdDays, in: 1...14)
					.disabled(!autoRenewEnabled)
				Toggle("证书撤销时自动重签", isOn: $selfHealRevoked)
			} header: {
				Text("签名证书续签与自愈")
			} footer: {
				Text("仅作用于已导入的签名证书，且仅在存在兼容且健康的替代证书时自动重签。Apple 账号个人签名（7 天）的续签策略请在「设置 → Apple 账号与个人签名」中单独调整。")
			}
		}
		.navigationTitle("自动签名与续签")
		.navigationBarTitleDisplayMode(.inline)
		.onChange(of: notificationsEnabled) { _, enabled in
			if enabled { AutoUpdateManager.shared.requestNotificationAuthorization() }
		}
		.onChange(of: badgeUpdates) { _, _ in
			AutoUpdateManager.shared.updateBadgeFromState()
		}
	}
}

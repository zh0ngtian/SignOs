import SwiftUI

struct AutomationSettingsView: View {
	@AppStorage("SignOs.autoUpdateEnabled") private var autoUpdateEnabled = true
	@AppStorage("SignOs.autoUpdateInterval") private var autoUpdateInterval = 6.0
	@AppStorage("SignOs.autoUpdateWifiOnly") private var autoUpdateWifiOnly = false
	@AppStorage("SignOs.autoUpdateNightOnly") private var autoUpdateNightOnly = false
	@AppStorage("SignOs.autoSignEnabled") private var autoSignEnabled = true
	@AppStorage("SignOs.autoDeleteOldVersions") private var autoDeleteOldVersions = true
	@AppStorage("SignOs.installChargingOnly") private var installChargingOnly = false
	@AppStorage("SignOs.notificationsEnabled") private var notificationsEnabled = true
	@AppStorage("SignOs.badgeUpdates") private var badgeUpdates = false
	@AppStorage("SignOs.autoRenewEnabled") private var autoRenewEnabled = true
	@AppStorage("SignOs.renewThresholdDays") private var renewThresholdDays = 3
	@AppStorage("SignOs.selfHealRevoked") private var selfHealRevoked = true

	private let intervals: [(label: String, hours: Double)] = [
		("每 1 小时", 1.0),
		("每 3 小时", 3.0),
		("每 6 小时", 6.0),
		("每 12 小时", 12.0),
		("每 24 小时", 24.0)
	]

	var body: some View {
		Form {
			Section {
				Toggle("自动下载并更新应用", isOn: $autoUpdateEnabled)
				Picker("检查间隔", selection: $autoUpdateInterval) {
					ForEach(intervals, id: \.hours) { option in
						Text(option.label).tag(option.hours)
					}
				}
				Toggle("仅在 Wi-Fi 下自动检查和下载", isOn: $autoUpdateWifiOnly)
				Toggle("仅在夜间（22:00–06:00）自动更新", isOn: $autoUpdateNightOnly)
			} header: {
				Text("自动更新")
			} footer: {
				Text("开启后会自动检查启用的软件源并下载新版本；具体应用的更新开关可在应用详情中单独调整。")
			}

			Section {
				Toggle("下载后自动签名并准备安装", isOn: $autoSignEnabled)
				Toggle("安装结束后清理旧版本包", isOn: $autoDeleteOldVersions)
				Toggle("仅在充电时自动安装", isOn: $installChargingOnly)
			} header: {
				Text("自动签名与安装")
			} footer: {
				Text("关闭自动签名后，从软件源下载的应用会停留在“签名并安装”，便于手动调整签名选项。旧版本包只会在观察到安装结束信号后清理。")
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
		.navigationTitle("自动更新与签名")
		.navigationBarTitleDisplayMode(.inline)
		.onChange(of: autoUpdateEnabled) { _, enabled in
			if enabled { AutoUpdateManager.shared.tick() }
		}
		.onChange(of: notificationsEnabled) { _, enabled in
			if enabled { AutoUpdateManager.shared.requestNotificationAuthorization() }
		}
		.onChange(of: badgeUpdates) { _, _ in
			AutoUpdateManager.shared.updateBadgeFromState()
		}
	}
}

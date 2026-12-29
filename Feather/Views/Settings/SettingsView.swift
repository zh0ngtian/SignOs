//
//  SettingsView.swift
//  Feather
//
//  Production-grade settings, Apple Settings-style icon tiles.
//

import SwiftUI
import NimbleViews
import UIKit
import IDeviceSwift
import LocalAuthentication

// MARK: - Icon tile (Settings.app style colored square)
struct WSIconTile: View {
	let systemImage: String
	var color: Color = .accentColor

	var body: some View {
		Image(systemName: systemImage)
			.font(.system(size: 14, weight: .semibold))
			.foregroundStyle(.white)
			.frame(width: 28, height: 28)
			.background(
				RoundedRectangle(cornerRadius: 6.5, style: .continuous)
					.fill(color)
			)
	}
}

// MARK: - View
struct SettingsView: View {
	@AppStorage("SignOs.biometricLock") private var _biometricLock: Bool = false
	@AppStorage("SignOs.defaultTab") private var _defaultTabRaw: String = TabEnum.sources.rawValue
	@State private var _biometricError: String?

	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("Settings")) {
			Form {
				_profile()
				_identity()
				_installationAndAutomation()
				_appearanceAndSecurity()
				_dataAndDiagnostics()
				_danger()
				_footer()
			}
		}
		.alert("无法启用应用锁", isPresented: Binding(
			get: { _biometricError != nil },
			set: { if !$0 { _biometricError = nil } }
		)) {
			Button("好", role: .cancel) { _biometricError = nil }
		} message: {
			Text(_biometricError ?? "")
		}
	}
}

// MARK: - Sections
extension SettingsView {
	@ViewBuilder
	private func _profile() -> some View {
		Section {
			NavigationLink(destination: AboutView()) {
				HStack(spacing: 16) {
					FRAppIconView(size: 58)

					VStack(alignment: .leading, spacing: 3) {
						Text("SignOs")
							.font(.title2.weight(.bold))
						Text(.localized("Made By @ihateios / @zh0ngtian"))
							.font(.subheadline)
							.foregroundStyle(.secondary)
					}

					Spacer()

					Text(verbatim: Bundle.main.version)
						.font(.caption.weight(.bold))
						.foregroundStyle(.tint)
						.padding(.horizontal, 9)
						.padding(.vertical, 4)
						.background(Capsule().fill(Color.accentColor.opacity(0.12)))
				}
				.padding(.vertical, 6)
			}
		}
	}

	@ViewBuilder
	private func _identity() -> some View {
		Section {
			NavigationLink(destination: CertificatesView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "checkmark.seal.fill", color: .green)
					Text("证书与健康")
				}
			}
			.accessibilityIdentifier("settings-certificates")

			NavigationLink(destination: PersonalSettings()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "person.badge.key.fill", color: .indigo)
					Text("Apple 账号与个人签名")
				}
			}
			.accessibilityIdentifier("settings-personal-signing")
		} header: {
			Text("签名身份")
		} footer: {
			Text("管理导入的签名证书、到期健康与批量续签，或配置 Apple 账号个人签名。")
		}
	}

	@ViewBuilder
	private func _installationAndAutomation() -> some View {
		Section {
			NavigationLink(destination: InstallationView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "arrow.down.circle.fill", color: .blue)
					Text("安装与设备连接")
				}
			}
			.accessibilityIdentifier("settings-installation")

			NavigationLink(destination: AutomationSettingsView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "arrow.triangle.2.circlepath.circle.fill", color: .cyan)
					Text("自动签名与续签")
				}
			}
			.accessibilityIdentifier("settings-automation")

			NavigationLink(destination: ConfigurationView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "slider.horizontal.3", color: .purple)
					Text("签名与高级选项")
				}
			}
			.accessibilityIdentifier("settings-signing-options")
		} header: {
			Text("安装与自动化")
		} footer: {
			Text("统一管理安装方式、本地回环与设备连接、自动签名、证书续签与默认签名参数。")
		}
	}

	@ViewBuilder
	private func _appearanceAndSecurity() -> some View {
		Section {
			Picker(selection: $_defaultTabRaw) {
				Text(.localized("Sources")).tag(TabEnum.sources.rawValue)
				Text("应用").tag(TabEnum.library.rawValue)
				Text(.localized("Settings")).tag(TabEnum.settings.rawValue)
			} label: {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "rectangle.on.rectangle", color: .blue)
					Text(.localized("Launch Tab"))
				}
			}

			NavigationLink(destination: AppearanceView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "paintbrush.fill", color: .pink)
					Text(.localized("Appearance"))
				}
			}

			Toggle(isOn: Binding(
				get: { _biometricLock },
				set: { enable in
					if !enable {
						_biometricLock = false
						return
					}
					let context = LAContext()
					var authError: NSError?
					guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
						_biometricError = "当前设备未设置面容 ID、触控 ID 或锁屏密码，无法启用应用锁。"
						return
					}
					context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "验证身份以启用 SignOs 应用锁") { success, error in
						DispatchQueue.main.async {
							if success {
								_biometricLock = true
							} else if let error {
								let code = (error as NSError).code
								if code != LAError.userCancel.rawValue && code != LAError.systemCancel.rawValue {
									_biometricError = error.localizedDescription
								}
							}
						}
					}
				}
			)) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "faceid", color: .blue)
					Text(.localized("Face ID Lock"))
				}
			}
			.tint(.accentColor)
		} header: {
			Text("外观与安全")
		} footer: {
			Text("配置启动默认页、界面主题色，以及进入 SignOs 时的面容 ID / 锁屏密码验证。")
		}
	}

	@ViewBuilder
	private func _dataAndDiagnostics() -> some View {
		Section {
			NavigationLink(destination: StorageView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "internaldrive.fill", color: .blue)
					Text("存储与文件")
				}
			}

			NavigationLink(destination: BackupRestoreView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "arrow.up.arrow.down.square.fill", color: .brown)
					Text(.localized("Backup & Restore"))
				}
			}

			NavigationLink(destination: LogsView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "doc.text.magnifyingglass", color: .teal)
					Text("日志与活动")
				}
			}
			.accessibilityIdentifier("settings-logs")
		} header: {
			Text("数据与诊断")
		} footer: {
			Text("查看并清理本地安装包与归档目录，导出或恢复配置备份，排查运行日志与后台活动。")
		}
	}

	@ViewBuilder
	private func _danger() -> some View {
		Section {
			NavigationLink(destination: ResetView()) {
				HStack(spacing: 12) {
					WSIconTile(systemImage: "trash.fill", color: .red)
					Text(.localized("Reset"))
						.foregroundStyle(.red)
				}
			}
		}
	}

	@ViewBuilder
	private func _footer() -> some View {
		Section {
			Text(verbatim: "SignOs \(Bundle.main.version) • \(String.localized("Made By @ihateios / @zh0ngtian"))")
				.font(.footnote)
				.foregroundStyle(.tertiary)
				.frame(maxWidth: .infinity, alignment: .center)
				.listRowBackground(Color.clear)
		}
	}
}

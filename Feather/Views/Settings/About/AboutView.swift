//
//  AboutView.swift
//  Feather
//
//  Created by samara on 30.04.2025.
//

import SwiftUI
import NimbleViews
import NimbleJSON

// MARK: - Extension: Model
extension AboutView {
	struct CreditsModel: Codable, Hashable {
		let name: String?
		let desc: String?
		let github: String
	}
}

// MARK: - View
struct AboutView: View {
	@State private var _credits: [CreditsModel] = [
		.init(name: "claration", desc: .localized("Feather Developer"), github: "claration"),
		.init(name: "Asami", desc: .localized("Feather Developer"), github: "Nyasami"),
		.init(name: "Lakhan Lothiyi", desc: .localized("AltStore Repositories"), github: "llsc12"),
	]

	@State private var _handleCopied = false

	// MARK: Body
	var body: some View {
		NBList(.localized("About")) {
			Section {
				VStack(spacing: 10) {
					FRAppIconView(size: 96)

					Text(verbatim: "SignOs")
						.font(.largeTitle.weight(.bold))
						.foregroundStyle(Color.accentColor)

					HStack(spacing: 4) {
						Text(.localized("Version"))
						Text(Bundle.main.version)
					}
					.font(.footnote)
					.foregroundStyle(.secondary)
				}
			}
			.frame(maxWidth: .infinity)
			.listRowBackground(EmptyView())

			Section {
				Button {
					UIPasteboard.general.string = "@ihateios / @zh0ngtian"
					UIImpactFeedbackGenerator(style: .light).impactOccurred()
					_handleCopied = true
					DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
						_handleCopied = false
					}
				} label: {
					HStack {
						Image(systemName: "signature")
							.font(.title3)
							.foregroundStyle(.tint)
							.frame(width: 45)

						NBTitleWithSubtitleView(
							title: "@ihateios / @zh0ngtian",
							subtitle: _handleCopied
								? .localized("Copied to Clipboard")
								: .localized("Made By @ihateios / @zh0ngtian — tap to copy")
						)

						Spacer()

						if _handleCopied {
							Image(systemName: "checkmark.circle.fill")
								.foregroundStyle(.green)
								.transition(.scale.combined(with: .opacity))
						}
					}
				}
				.animation(.smooth, value: _handleCopied)
			}

			Section {
				DisclosureGroup {
					VStack(alignment: .leading, spacing: 12) {
						Text("用 Mac 为 SignOs 主应用配置免 VPN 直连，无需 iLoader。")
						Text("1. 在 Mac 上安装完整的 Xcode 26 或更高版本。用数据线只连接要配对的 iPhone，解锁并按提示信任。")
						Text("2. 在访达中选择 iPhone，在“通用”中勾选“接入 Wi-Fi 时显示此 iPhone”并点“应用”。在 iPhone 上开启开发者模式，连接 Wi-Fi 或开启个人热点。")
						Text("3. 在 Mac 终端进入 SignOs 仓库根目录，运行以下命令。已安装命令时可直接运行 `signos-pair`。")
						Text(verbatim: "./scripts/signos-pair")
							.font(.body.monospaced())
							.textSelection(.enabled)
						Text("4. 保持 SignOs 在前台并解锁，允许访问本地网络。终端显示“配对成功”后即可拔线。")
						Text("在“设置 → 安装与设备连接”中选择“免 VPN 直连”，轻点“测试直连”即可验证。")
					}
					.font(.subheadline)
				} label: {
					Label("Mac 一键配对", systemImage: "terminal")
				}
			}

			NBSection(.localized("Thanks To")) {
				ForEach(_credits, id: \.github) { credit in
					_credit(name: credit.name, desc: credit.desc, github: credit.github)
				}
			} footer: {
				Text(.localized("Thank you to the Feather team — SignOs is built on their open-source work."))
			}
		}
	}
}

// MARK: - Extension: view
extension AboutView {
	@ViewBuilder
	private func _credit(
		name: String?,
		desc: String?,
		github: String
	) -> some View {
		Button {
			UIApplication.open("https://github.com/\(github)")
		} label: {
			HStack {
				FRIconCellView(
					title: name ?? github,
					subtitle: desc ?? "",
					iconUrl: URL(string: "https://github.com/\(github).png")!,
					size: 45,
					isCircle: true
				)

				Image(systemName: "arrow.up.right")
					.foregroundColor(.secondary.opacity(0.65))
			}
		}
	}
}

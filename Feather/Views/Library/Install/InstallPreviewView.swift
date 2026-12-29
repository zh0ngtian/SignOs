//
//  InstallPreview.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import SwiftUI
import NimbleViews
import IDeviceSwift
import OSLog

// MARK: - View
private final class ServerInstallerHolder: ObservableObject {
	let installer: ServerInstaller?
	let initError: String?

	init(app: AppInfoPresentable, viewModel: InstallerStatusViewModel) {
		do {
			self.installer = try ServerInstaller(app: app, viewModel: viewModel)
			self.initError = nil
		} catch {
			self.installer = nil
			self.initError = error.localizedDescription
		}
	}
}

struct InstallPreviewView: View {
	@Environment(\.dismiss) var dismiss

	@AppStorage("Feather.useShareSheetForArchiving") private var _useShareSheet: Bool = false
	@AppStorage("Feather.installationMethod") private var _installationMethod: Int = 0
	@AppStorage("Feather.serverMethod") private var _serverMethod: Int = InstallationDefaults.serverMethod
	@StateObject private var browserSession: InstallationBrowserSession
	
	var app: AppInfoPresentable
	@StateObject var viewModel: InstallerStatusViewModel
	@StateObject private var installerHolder: ServerInstallerHolder
	
	@State var isSharing: Bool

	private var installer: ServerInstaller? { installerHolder.installer }
	private var installerInitError: String? { installerHolder.initError }
	
	init(app: AppInfoPresentable, isSharing: Bool = false) {
		self.app = app
		self.isSharing = isSharing
		let viewModel = InstallerStatusViewModel(isIdevice: UserDefaults.standard.integer(forKey: "Feather.installationMethod") != 0)
		self._viewModel = StateObject(wrappedValue: viewModel)
		self._browserSession = StateObject(wrappedValue: InstallationBrowserSession(viewModel: viewModel))
		self._installerHolder = StateObject(wrappedValue: ServerInstallerHolder(app: app, viewModel: viewModel))
	}
	
	// MARK: Body
	var body: some View {
		let cornerRadius = {
			if #available(iOS 26.0, *) {
				28.0
			} else {
				10.5
			}
		}()
		
		ZStack {
			InstallProgressView(app: app, viewModel: viewModel)
			_status()
			_button()
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
		.background(Color(UIColor.secondarySystemBackground))
		.cornerRadius(cornerRadius)
		.padding()
		.sheet(isPresented: $browserSession.isPresented) {
			if let endpoint = installer?.pageEndpoint {
				SafariRepresentableView(url: endpoint).ignoresSafeArea()
			}
		}
		.onReceive(viewModel.$status) { newStatus in
			if _installationMethod == 0 {
				if case .ready = newStatus, let installer {
					if _serverMethod == 0 {
						if let url = URL(string: installer.iTunesLink) {
							UIApplication.shared.open(url)
						}
					} else if _serverMethod == 1 {
						browserSession.present()
					}
				}
				
				switch newStatus {
				case .completed, .broken(_):
					#if !targetEnvironment(macCatalyst)
					BackgroundAudioManager.shared.stop()
					#endif
				default:
					break
				}
			}
		}
		.onAppear(perform: _install)
		
		#if !targetEnvironment(macCatalyst)
		.onAppear {
			BackgroundAudioManager.shared.start()
		}
		#endif
		
		.onDisappear {
			#if !targetEnvironment(macCatalyst)
			BackgroundAudioManager.shared.stop()
			#endif
		}
	}
	
	@ViewBuilder
	private func _status() -> some View {
		Label(viewModel.statusLabel, systemImage: viewModel.statusImage)
			.padding()
			.labelStyle(.titleAndIcon)
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
			.animation(.smooth, value: viewModel.statusImage)
	}
	
	@ViewBuilder
	private func _button() -> some View {
		ZStack {
			if viewModel.isCompleted {
				Button {
					UIApplication.openApp(with: app.identifier ?? "")
				} label: {
					NBButton("Open", systemImage: "", style: .text)
				}
				.padding()
				.compatTransition()
			} else if case .broken = viewModel.status {
				Button {
					dismiss()
				} label: {
					NBButton(.localized("Close"), systemImage: "", style: .text)
				}
				.padding()
				.compatTransition()
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
		.animation(.easeInOut(duration: 0.3), value: viewModel.isCompleted)
	}
	
	private func _install() {
        guard isSharing || AppOperations.isAllowed(app) else {
			UIAlertController.showAlertWithOk(
				title: "无法继续",
				message: "来源已禁用，请先启用软件源。",
				action: { dismiss() }
			)
			return
		}
		guard isSharing || app.identifier != Bundle.main.bundleIdentifier! || _installationMethod != 0 else {
			UIAlertController.showAlertWithOk(
				title: .localized("Install"),
				message: .localized("You cannot update ‘%@‘ with itself, please use an alternative tool to update it.", arguments: Bundle.main.name),
				action: { dismiss() }
			)
			return
		}
		if !isSharing && _installationMethod == 0 && !PersonalSigning.shared.requiresDirect(app.uuid) && installer == nil {
			let message = installerInitError ?? "无法启动本地安装服务，请重试。"
			viewModel.status = .broken(NSError(domain: "SignOs.Install", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
			UIAlertController.showAlertWithOk(
				title: .localized("Install"),
				message: message,
				action: { dismiss() }
			)
			return
		}
				
        if !isSharing { Storage.shared.protectPackagesAwaitingInstallation(for: app) }
        SourceAccessManager.shared.beginUse(app)
		Task.detached(priority: .userInitiated) {
            defer { Task { @MainActor in SourceAccessManager.shared.endUse(app) } }
			do {
				let handler = await ArchiveHandler(app: app, viewModel: viewModel)
				try await handler.move()
				
				let packageUrl = try await handler.archive()
				
				if await !isSharing {
                    guard await AppOperations.isAllowed(app) else { return }
                    let method = await MainActor.run { _installationMethod }
                    let isPersonal = await MainActor.run { PersonalSigning.shared.requiresDirect(app.uuid) }
                    if method == 0 && !isPersonal {
						await MainActor.run {
							installer?.packageUrl = packageUrl
							viewModel.status = .ready
						}
                    } else {
                        let useRemotePairing = await MainActor.run {
                            isPersonal ? PersonalSigning.shared.installsViaRemotePairing(for: method) : (method == 1)
                        }
                        if useRemotePairing {
                            try await RemotePairingInstallation.shared.install(packageUrl, app: app, interactive: true)
                        } else {
                            try await DirectInstallation.shared.install(packageUrl, app: app, interactive: true)
                        }
                        await MainActor.run {
                            if isPersonal { PersonalSigning.shared.installed(app) }
                            Storage.shared.finishInstallCleanup(for: app)
                            viewModel.status = .completed(.success(()))
                        }
                    }
				} else {
					let package = try await handler.moveToArchive(packageUrl, shouldOpen: !_useShareSheet)
					
					if await !_useShareSheet {
						await MainActor.run {
							dismiss()
						}
					} else {
						if let package {
							await MainActor.run {
								dismiss()
								UIActivityViewController.show(activityItems: [package])
							}
						}
					}
				}
			} catch {
				await MainActor.run {
					UIAlertController.showAlertWithOk(
						title: .localized("Install"),
						message: error.localizedDescription,
						action: {
							dismiss()
						}
					)
				}
			}
		}
	}
	
}

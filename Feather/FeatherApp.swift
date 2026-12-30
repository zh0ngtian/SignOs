//
//  FeatherApp.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import SwiftUI
import Nuke
import IDeviceSwift
import OSLog

@main
struct FeatherApp: App {
	@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
	@Environment(\.scenePhase) private var scenePhase

	let heartbeat = HeartbeatManager.shared
    @ObservedObject private var direct = DirectInstallation.shared
    @ObservedObject private var remote = RemotePairingInstallation.shared
    @ObservedObject private var personal = PersonalSigning.shared
    @ObservedObject private var signing = AutoSignManager.shared
    @State private var showReminder = false
    @State private var _pendingSigningChoice: AutoSignManager.PendingSigningChoice?

	@StateObject var downloadManager = DownloadManager.shared
	@StateObject private var autoUpdateManager = AutoUpdateManager.shared
	@AppStorage("SignOs.biometricLock") private var _biometricLock = false
	@State private var _isLocked = false
	let storage = Storage.shared

	private var _canPresentPendingSigningChoice: Bool {
		scenePhase == .active && !_isLocked && !showReminder && _pendingSigningChoice == nil && !signing.pendingSigningChoices.isEmpty
	}

	var body: some Scene {
		WindowGroup {
			VStack {
				DownloadHeaderView(downloadManager: downloadManager)
					.transition(.move(edge: .top).combined(with: .opacity))
				VariedTabbarView()
					.environment(\.managedObjectContext, storage.context)
					.transition(.move(edge: .top).combined(with: .opacity))
			}
			.onOpenURL(perform: _handleURL)
			.animation(.smooth, value: downloadManager.manualDownloads.description)
			.onReceive(NotificationCenter.default.publisher(for: .heartbeatInvalidHost)) { _ in
				DispatchQueue.main.async {
					UIAlertController.showAlertWithOk(
						title: .localized("Invalid pairing file"),
						message: .localized("Your pairing file is invalid and is incompatible with your device, please import a valid pairing file.")
					)
				}
			}
			// dear god help me
			.fullScreenCover(isPresented: $_isLocked) {
				WSLockView(onUnlock: { _isLocked = false })
			}
			.task {
				await storage.migrateOfficialCloudSource()
				AppOperations.preserveSigningIdentities()
				if !_biometricLock {
					await remote.autoConnectIfNeeded()
				}
			}
			.onAppear {
				if let style = UIUserInterfaceStyle(rawValue: UserDefaults.standard.integer(forKey: "Feather.userInterfaceStyle")) {
					UIApplication.topViewController()?.view.window?.overrideUserInterfaceStyle = style
				}

				UIApplication.topViewController()?.view.window?.tintColor = UIColor(Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#0a84ff"))

				autoUpdateManager.requestNotificationAuthorization()
				autoUpdateManager.start()
                if !_biometricLock {
                    Task { await personal.checkAutomatically() }
                    Task { await RemotePairingInstallation.shared.autoConnectIfNeeded() }
                }

				if _biometricLock {
					_isLocked = true
				}
			}
			.onChange(of: direct.remind && !direct.installing && !personal.busy && signing.currentJob == nil && signing.queue.isEmpty && direct.waiting == nil) { _, ready in
                if ready { showReminder = true }
            }
            .alert("还需要个人热点吗？", isPresented: $showReminder) {
                Button("保持开启", role: .cancel) { direct.remind = false }
                Button("关闭热点", role: .destructive) {
                    direct.remind = false
                    Task {
                        do { try await direct.shortcut(.off) }
                        catch { AppOperations.showError(error.localizedDescription) }
                    }
                }
            } message: { Text("关闭热点会中断其他设备的连接。") }
            .task(id: "\(_canPresentPendingSigningChoice)|\(signing.pendingSigningChoices.map(\.id).joined(separator: ","))") {
                guard _canPresentPendingSigningChoice else { return }
                while !Task.isCancelled {
                    guard _canPresentPendingSigningChoice else { return }
                    let root = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .flatMap(\.windows)
                        .first(where: \.isKeyWindow)?.rootViewController
                    if root?.presentedViewController == nil {
                        if let next = signing.nextPendingSigningChoice() {
                            _pendingSigningChoice = next
                        }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            .confirmationDialog(
                "选择签名方式",
                isPresented: Binding(
                    get: { _pendingSigningChoice != nil },
                    set: { isPresented in
                        if !isPresented, let pending = _pendingSigningChoice {
                            _pendingSigningChoice = nil
                            signing.cancelPendingSigningChoice(id: pending.id)
                        }
                    }
                ),
                titleVisibility: .visible,
                presenting: _pendingSigningChoice
            ) { pending in
                ForEach(pending.choices, id: \.self) { choice in
                    switch choice {
                    case .personal:
                        Button("Apple 账号个人签名") {
                            _pendingSigningChoice = nil
                            signing.resolvePendingSigningChoice(id: pending.id, choice: choice)
                        }
                    case .localCertificate:
                        Button("本地证书签名") {
                            _pendingSigningChoice = nil
                            signing.resolvePendingSigningChoice(id: pending.id, choice: choice)
                        }
                    case .downloadOnly:
                        EmptyView()
                    }
                }
                Button(.localized("Cancel"), role: .cancel) {
                    _pendingSigningChoice = nil
                    signing.cancelPendingSigningChoice(id: pending.id)
                }
            } message: { pending in
                Text("为「\(pending.appName)」选择本次签名方式。")
            }
            .onChange(of: _isLocked) { _, value in
                direct.locked = value
                RemotePairingInstallation.shared.locked = value
                if !value {
                    Task { await RemotePairingInstallation.shared.autoConnectIfNeeded() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if DirectInstallation.shared.waiting == nil && RemotePairingInstallation.shared.waiting == nil && !_isLocked {
                    Task { await RemotePairingInstallation.shared.autoConnectIfNeeded() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
				switch phase {
				case .active:
					if DirectInstallation.shared.waiting == nil && RemotePairingInstallation.shared.waiting == nil {
                        autoUpdateManager.tick()
                        Task { await PersonalSigning.shared.checkAutomatically() }
                        if !_isLocked {
                            Task { await RemotePairingInstallation.shared.autoConnectIfNeeded() }
                        }
                    }
				case .background:
					RemotePairingInstallation.shared.handleDidEnterBackground()
					if _biometricLock {
						_isLocked = true
					}
				default:
					break
				}
			}
		}
	}

	private func _handleURL(_ url: URL) {
		if DirectInstallation.shared.handle(url) { return }
		if RemotePairingInstallation.shared.handle(url) { return }
		if url.scheme == "signos" || url.scheme == "feather" {
			/// feather://import-certificate?p12=<base64>&mobileprovision=<base64>&password=<base64>
			if url.host == "import-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
					let queryItems = components.queryItems
				else {
					return
				}
				
				func queryValue(_ name: String) -> String? {
					queryItems.first(where: { $0.name == name })?.value?.removingPercentEncoding
				}
				
				guard
					let p12Base64 = queryValue("p12"),
					let provisionBase64 = queryValue("mobileprovision"),
					let passwordBase64 = queryValue("password"),
					let passwordData = Data(base64Encoded: passwordBase64),
					let password = String(data: passwordData, encoding: .utf8)
				else {
					return
				}
				
				let generator = UINotificationFeedbackGenerator()
				generator.prepare()
				
				guard
					let p12URL = FileManager.default.decodeAndWrite(base64: p12Base64, pathComponent: ".p12"),
					let provisionURL = FileManager.default.decodeAndWrite(base64: provisionBase64, pathComponent: ".mobileprovision"),
					FR.checkPasswordForCertificate(for: p12URL, with: password, using: provisionURL)
				else {
					generator.notificationOccurred(.error)
					return
				}
				
				FR.handleCertificateFiles(
					p12URL: p12URL,
					provisionURL: provisionURL,
					p12Password: password
				) { error in
					if let error = error {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
					} else {
						generator.notificationOccurred(.success)
					}
				}
				
				return
			}
			/// feather://export-certificate?callback_template=<template>
			/// ?callback_template=: This is how we callback to the application requesting the certificate, this will be a url scheme
			/// 	example: livecontainer%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29
			/// 	decoded: livecontainer://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)
			/// $(BASE64_CERT) and $(PASSWORD) must be presenting in the callback template so we can replace them with the proper content
			if url.host == "export-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
				else {
					return
				}
				
				let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
				guard let callbackTemplate = queryItems["callback_template"]?.removingPercentEncoding else { return }
				
				FR.exportCertificateAndOpenUrl(using: callbackTemplate)
			}
			/// feather://source/<url>
			if let fullPath = url.validatedScheme(after: "/source/") {
				FR.handleSource(fullPath) { }
			}
			/// feather://install/<url.ipa>
			if
				let fullPath = url.validatedScheme(after: "/install/"),
				let downloadURL = URL(string: fullPath)
			{
				_ = DownloadManager.shared.startDownload(from: downloadURL)
			}
		} else {
			if url.pathExtension == "ipa" || url.pathExtension == "tipa" {
				if FileManager.default.isFileFromFileProvider(at: url) {
					guard url.startAccessingSecurityScopedResource() else { return }
					FR.handlePackageFile(url) { _ in }
				} else {
					FR.handlePackageFile(url) { _ in }
				}
				
				return
			}
		}
	}
}

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
	) -> Bool {
		_ = ActivityLog.shared
		Logger.misc.info("SignOs 启动：\(Bundle.main.version)（\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")）")
		_createPipeline()
		_createDocumentsDirectories()
		ResetView.clearWorkCache()
		_addDefaultCertificates()
		_addDefaultSource()

		UNUserNotificationCenter.current().delegate = self

		return true
	}

	func userNotificationCenter(
		_ center: UNUserNotificationCenter,
		willPresent notification: UNNotification
	) async -> UNNotificationPresentationOptions {
		[.banner, .sound]
	}

	func userNotificationCenter(
		_ center: UNUserNotificationCenter,
		didReceive response: UNNotificationResponse
	) async {
		let action = response.actionIdentifier
		guard
			action == UNNotificationDefaultActionIdentifier || action == "SIGNOS_INSTALL_ACTION",
			response.notification.request.identifier.hasPrefix("signos.install.")
		else { return }
		let identifier = response.notification.request.identifier
		let uuid = String(identifier.dropFirst("signos.install.".count))

		NotificationCenter.default.post(
			name: Notification.Name("SignOs.autoInstallRequested"),
			object: nil,
			userInfo: ["uuid": uuid]
		)
	}
	
	private func _createPipeline() {
		DataLoader.sharedUrlCache.diskCapacity = 0
		
		let pipeline = ImagePipeline(delegate: CloudSourceImagePipelineDelegate()) {
			let dataLoader: DataLoader = {
				let config = URLSessionConfiguration.default
				config.urlCache = nil
				return DataLoader(configuration: config)
			}()
			let dataCache = try? DataCache(name: "com.signos.app.datacache") // disk cache
			let imageCache = Nuke.ImageCache() // memory cache
			dataCache?.sizeLimit = 500 * 1024 * 1024
			imageCache.costLimit = 100 * 1024 * 1024
			$0.dataCache = dataCache
			$0.imageCache = imageCache
			$0.dataLoader = CloudSourceImageDataLoader(base: dataLoader)
			$0.dataCachePolicy = .automatic
			$0.isStoringPreviewsInMemoryCache = false
		}
		
		ImagePipeline.shared = pipeline
		CloudSourceAuth.registerIconCacheCleaner { _, urls in
			for url in urls {
				let request = ImageRequest(url: url)
				ImagePipeline.shared.cache.removeCachedImage(for: request)
				ImagePipeline.shared.cache.removeCachedData(for: request)
			}
		}
	}
	
	private func _createDocumentsDirectories() {
		let fileManager = FileManager.default

		let directories: [URL] = [
			fileManager.archives,
			fileManager.certificates,
			fileManager.signed,
			fileManager.unsigned
		]
		
		for url in directories {
			try? fileManager.createDirectoryIfNeeded(at: url)
		}
	}
	
	/// Ships with the SignOs repository so the app can update itself.
	private func _addDefaultSource() {
		guard UserDefaults.standard.bool(forKey: "SignOs.didAddDefaultSource") == false else { return }
		UserDefaults.standard.set(true, forKey: "SignOs.didAddDefaultSource")
		FR.handleSource("https://raw.githubusercontent.com/ihateios/SignOs/main/app-repo.json", silent: true) { }
	}

	private func _addDefaultCertificates() {
		guard
			UserDefaults.standard.bool(forKey: "feather.didImportDefaultCertificates") == false,
			let signingAssetsURL = Bundle.main.url(forResource: "signing-assets", withExtension: nil)
		else {
			return
		}
		
		do {
			let folderContents = try FileManager.default.contentsOfDirectory(
				at: signingAssetsURL,
				includingPropertiesForKeys: nil,
				options: .skipsHiddenFiles
			)
			
			for folderURL in folderContents {
				guard folderURL.hasDirectoryPath else { continue }
				
				let certName = folderURL.lastPathComponent
				
				let p12Url = folderURL.appendingPathComponent("cert.p12")
				let provisionUrl = folderURL.appendingPathComponent("cert.mobileprovision")
				let passwordUrl = folderURL.appendingPathComponent("cert.txt")
				
				guard
					FileManager.default.fileExists(atPath: p12Url.path),
					FileManager.default.fileExists(atPath: provisionUrl.path),
					FileManager.default.fileExists(atPath: passwordUrl.path)
				else {
					Logger.misc.warning("Skipping \(certName): missing required files")
					continue
				}
				
				let password = try String(contentsOf: passwordUrl, encoding: .utf8)
				
				FR.handleCertificateFiles(
					p12URL: p12Url,
					provisionURL: provisionUrl,
					p12Password: password,
					certificateName: certName,
					isDefault: true
				) { _ in
					
				}
			}
			UserDefaults.standard.set(true, forKey: "feather.didImportDefaultCertificates")
		} catch {
			Logger.misc.error("Failed to list signing-assets: \(error)")
		}
	}

}

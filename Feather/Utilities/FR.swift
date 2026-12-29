//
//  FR.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import Foundation.NSURL
import UIKit.UIImage
import Zsign
import NimbleJSON
import AltSourceKit
import IDeviceSwift

enum FR {
	static func handlePackageFile(
		_ ipa: URL,
		download: Download? = nil,
		sourceProvenance: SourceAppProvenance? = nil,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached(priority: .userInitiated) {
			AppLogger(category: "导入").info("开始导入：\(ipa.lastPathComponent)")
			let handler = AppFileHandler(
				file: ipa,
				download: download,
				sourceProvenance: sourceProvenance
			)
			
			do {
				try await handler.copy()
				try await handler.extract()
				try await handler.move()
				try await handler.addToDatabase()
				try? await handler.clean()
				AppLogger(category: "导入").info("导入完成：\(ipa.lastPathComponent)")
				await MainActor.run {
					completion(nil)
				}
			} catch {
				try? await handler.clean()
				AppLogger(category: "导入").error("导入失败：\(ipa.lastPathComponent)\n\(error.localizedDescription)")
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func signPackageFile(
		_ app: AppInfoPresentable,
		using options: Options,
		icon: UIImage?,
		certificate: CertificatePair?,
		completion: @escaping (Error?) -> Void
	) {
        Task.detached(priority: .userInitiated) {
            let (name, error) = await MainActor.run {
                let name = app.name ?? app.identifier ?? "应用"
                let error = AppOperations.signingError(for: app, certificate: certificate, targetIdentifier: options.appIdentifier)
                if error == nil { SourceAccessManager.shared.beginUse(app) }
                return (name, error)
            }
            AppLogger(category: "签名").info("开始签名：\(name)")
            if let error {
                AppLogger(category: "签名").error("签名检查失败：\(name)\n\(error)")
                await MainActor.run { completion(NSError(domain: "SignOs.Signing", code: 1, userInfo: [NSLocalizedDescriptionKey: error])) }
                return
            }
            let handler = SigningHandler(app: app, options: options)
			handler.appCertificate = certificate
			handler.appIcon = icon
			
			do {
				try await handler.copy()
				try await handler.modify()
				try? await handler.clean()
				AppLogger(category: "签名").info("签名完成：\(name)")
				await MainActor.run {
                    SourceAccessManager.shared.endUse(app)
                    completion(nil)
                }
            } catch {
                try? await handler.clean()
                AppLogger(category: "签名").error("签名失败：\(name)\n\(error.localizedDescription)")
                await MainActor.run {
                    SourceAccessManager.shared.endUse(app)
                    completion(error)
                }
            }
        }
    }

    static func handleCertificateFiles(
		p12URL: URL,
		provisionURL: URL,
		p12Password: String,
		certificateName: String = "",
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached(priority: .userInitiated) {
			let handler = CertificateFileHandler(
				key: p12URL,
				provision: provisionURL,
				password: p12Password,
				nickname: certificateName.isEmpty ? nil : certificateName,
				isDefault: isDefault
			)
			
			do {
				try await handler.copy()
				try await handler.addToDatabase()
				await MainActor.run {
					completion(nil)
				}
			} catch {
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func checkPasswordForCertificate(
		for key: URL,
		with password: String,
		using provision: URL
	) -> Bool {
		defer {
			password_check_fix_WHAT_THE_FUCK_free(provision.path)
		}
		
		password_check_fix_WHAT_THE_FUCK(provision.path)
		
		if (!p12_password_check(key.path, password)) {
			return false
		}
		
		return true
	}
	
	static func movePairing(_ url: URL) {
		let fileManager = FileManager.default
		let dest = URL.documentsDirectory.appendingPathComponent("pairingFile.plist")
		
		try? fileManager.removeFileIfNeeded(at: dest)
		
		try? fileManager.copyItem(at: url, to: dest)
		
		HeartbeatManager.shared.start(true)
	}
	
	static func downloadSSLCertificates(
		from urlString: String,
		completion: @escaping (Bool) -> Void
	) {
		let generator = UINotificationFeedbackGenerator()
		generator.prepare()
		
		NBFetchService().fetch(from: urlString) { (result: Result<ServerView.ServerPackModel, Error>) in
			switch result {
			case .success(let pack):
				do {
					try FileManager.forceWrite(content: pack.key, to: "server.pem")
					try FileManager.forceWrite(content: pack.cert, to: "server.crt")
					try FileManager.forceWrite(content: pack.info.domains.commonName, to: "commonName.txt")
					generator.notificationOccurred(.success)
					completion(true)
				} catch {
					completion(false)
				}
			case .failure(_):
				completion(false)
			}
		}
	}
	
	static func handleSource(
		_ urlString: String,
		silent: Bool = false,
		onFailure: ((String) -> Void)? = nil,
		competion: @escaping () -> Void
	) {
		let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let url = URL(string: trimmed),
			  let scheme = url.scheme?.lowercased(),
			  scheme == "http" || scheme == "https"
		else {
			let message = "请输入有效的 http 或 https 软件源地址。"
			if let onFailure {
				DispatchQueue.main.async { onFailure(message) }
			} else if !silent {
				DispatchQueue.main.async {
					UIAlertController.showAlertWithOk(title: .localized("Error"), message: message)
				}
			}
			return
		}
		
		Task {
			do {
				let request = CloudSourceAuth.authorizedRequest(for: url, kind: .feed)
				let (raw, response) = try await URLSession.shared.data(for: request, delegate: CloudSourceAuth.redirectDelegate)
				guard (response as? HTTPURLResponse)?.statusCode == 200 else {
					throw URLError(.badServerResponse)
				}
				let data = try JSONDecoder().decode(ASRepository.self, from: raw)
				let id = data.id ?? url.absoluteString
				
				await MainActor.run {
					if !Storage.shared.sourceExists(id) {
						Storage.shared.addSource(url, repository: data, id: id) { _ in
							DispatchQueue.main.async {
								competion()
							}
						}
					} else {
						let message = String.localized("Repository already added.")
						if let onFailure {
							onFailure(message)
						} else if !silent {
							UIAlertController.showAlertWithOk(title: .localized("Error"), message: message)
						}
					}
				}
			} catch {
				await MainActor.run {
					if let onFailure {
						onFailure(error.localizedDescription)
					} else if !silent {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
					}
				}
			}
		}
	}
	
	static func exportCertificateAndOpenUrl(using template: String) {
		// Helper that performs the export for a given certificate
		func performExport(for certificate: CertificatePair) {
			guard
				let certificateKeyFile = Storage.shared.getFile(.certificate, from: certificate),
				let certificateKeyFileData = try? Data(contentsOf: certificateKeyFile)
			else {
				return
			}
			
			let base64encodedCert = certificateKeyFileData.base64EncodedString()
			
			var allowedQueryParamAndKey = NSCharacterSet.urlQueryAllowed
			allowedQueryParamAndKey.remove(charactersIn: ";/?:@&=+$, ")
			
			guard let encodedCert = base64encodedCert.addingPercentEncoding(withAllowedCharacters: allowedQueryParamAndKey) else {
				return
			}
			
			let urlStr = template
				.replacingOccurrences(of: "$(BASE64_CERT)", with: encodedCert)
				.replacingOccurrences(of: "$(PASSWORD)", with: certificate.password ?? "")
			
			guard let callbackUrl = URL(string: urlStr) else {
				return
			}
			
			UIApplication.shared.open(callbackUrl)
		}
		
		let certificates = Storage.shared.getAllCertificates()
		guard !certificates.isEmpty else { return }
		
		DispatchQueue.main.async {
			var selectionActions: [UIAlertAction] = []
			
			for cert in certificates {
				var title: String
				let decoded = Storage.shared.getProvisionFileDecoded(for: cert)
				
				title = cert.nickname ?? decoded?.Name ?? .localized("Unknown")
				
				if let getTaskAllow = decoded?.Entitlements?["get-task-allow"]?.value as? Bool, getTaskAllow == true {
					title = "\(title) (Debug)"
				}
				
				let selectAction = UIAlertAction(title: title, style: .default) { _ in
					performExport(for: cert)
				}
				selectionActions.append(selectAction)
			}
			
			UIAlertController.showAlertWithCancel(
				title: .localized("Export Certificate"),
				message: .localized("Do you want to export your certificate to an external app? That app will be able to sign apps using your certificate."),
				style: .alert,
				actions: selectionActions
			)
		}
	}
}

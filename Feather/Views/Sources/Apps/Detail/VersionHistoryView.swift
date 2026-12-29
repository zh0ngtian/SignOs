//
//  VersionHistoryView.swift
//  Feather
//
//  Created by Nagata Asami on 27/7/25.
//

import SwiftUI
import AltSourceKit

// MARK: - VersionHistoryView
struct VersionHistoryView: View {
	@Environment(\.dismiss) var dismiss
	@ObservedObject private var sourceAccess = SourceAccessManager.shared
	@State private var pendingVersion: ASRepository.App.Version?
	@State private var signingChoices: [SourceSigningChoice] = []
	@State private var choosingSigning = false
	
	let sourceURL: URL?
	let source: ASRepository
	let app: ASRepository.App
	let versions: [ASRepository.App.Version]

	private var isSourceEnabled: Bool {
		SourcePolicy.isEnabled(url: sourceURL, identifier: source.id)
	}
    
	var body: some View {
		ScrollView {
			LazyVStack(spacing: 12) {
				ForEach(versions) { version in
					HStack(alignment: .top, spacing: 12) {
						AppVersionInfo(
							version: version.version,
							date: version.date?.date,
							description: version.localizedDescription ?? .localized("No release notes available")
						)
						if version.downloadURL != nil {
							WSSearchCapsuleButton(
								title: "下载",
								isDisabled: !isSourceEnabled
							) {
								_requestDownload(version)
							}
							.fixedSize()
						}
					}
					.padding(.horizontal)
					.background(Color(.systemBackground))
					.contextMenu {
						if let downloadURL = version.downloadURL {
							Button {
								_requestDownload(version)
							} label: {
								Label("下载 \(version.version)", systemImage: "arrow.down")
							}
							.disabled(!isSourceEnabled)
                            
							Button {
								UIPasteboard.general.string = downloadURL.absoluteString
							} label: {
								Label(.localized("Copy Download URL"), systemImage: "doc.on.clipboard")
							}
						}
					}
                    
					Divider().padding(.horizontal)
				}
			}
			.padding(.top, 8)
		}
		.confirmationDialog("选择签名方式", isPresented: $choosingSigning, titleVisibility: .visible) {
			ForEach(signingChoices, id: \.self) { choice in
				switch choice {
				case .personal:
					Button("Apple 账号个人签名") { _executeDownload(using: choice) }
				case .localCertificate:
					Button("本地证书签名") { _executeDownload(using: choice) }
				case .downloadOnly:
					EmptyView()
				}
			}
			Button(.localized("Cancel"), role: .cancel) { pendingVersion = nil }
		}
	}

	private func _requestDownload(_ version: ASRepository.App.Version) {
		guard isSourceEnabled, version.downloadURL != nil else { return }
		let provenance = SourceAppProvenance(
			sourceURL: sourceURL,
			repository: source,
			app: app,
			version: version
		)
		let available = AppOperations.sourceSigningChoices(for: provenance) ?? []
		if available.count > 1 {
			pendingVersion = version
			signingChoices = available
			choosingSigning = true
		} else {
			_startDownload(version, provenance: provenance, signingChoice: available.first)
		}
	}

	private func _executeDownload(using choice: SourceSigningChoice) {
		guard let version = pendingVersion else { return }
		pendingVersion = nil
		let provenance = SourceAppProvenance(
			sourceURL: sourceURL,
			repository: source,
			app: app,
			version: version
		)
		_startDownload(version, provenance: provenance, signingChoice: choice)
	}

	private func _startDownload(
		_ version: ASRepository.App.Version,
		provenance: SourceAppProvenance?,
		signingChoice: SourceSigningChoice?
	) {
		guard let downloadURL = version.downloadURL else { return }
		if AppOperations.obtain(
			url: downloadURL,
			id: app.currentUniqueId,
			provenance: provenance,
			signingChoice: signingChoice
		) {
			dismiss()
		}
	}
}

//
//  SourcesAddView.swift
//  Feather
//
//  Created by samara on 1.05.2025.
//

import SwiftUI
import NimbleViews
import AltSourceKit
import NimbleJSON
import OSLog
import UIKit.UIImpactFeedbackGenerator

// MARK: - View
struct SourcesAddView: View {
	typealias RepositoryDataHandler = Result<ASRepository, Error>
	@Environment(\.dismiss) var dismiss

	private let _dataService = NBFetchService()
	
	@State private var _filteredRecommendedSourcesData: [(url: URL, data: ASRepository)] = []
	private func _refreshFilteredRecommendedSourcesData() {
		let filtered = recommendedSourcesData
			.filter { (url, data) in
				let id = data.id ?? url.absoluteString
				return !Storage.shared.sourceExists(id)
			}
			.sorted { lhs, rhs in
				let lhsName = lhs.data.name ?? ""
				let rhsName = rhs.data.name ?? ""
				return lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
			}
		_filteredRecommendedSourcesData = filtered
	}
	
	@State var recommendedSourcesData: [(url: URL, data: ASRepository)] = []
	let recommendedSources: [URL] = [
		"https://raw.githubusercontent.com/claration/Feather/refs/heads/main/app-repo.json",
		"https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json",
		"https://github.com/chachillie/Flycast-iOS/raw/main/flycast-ios.json",
		"https://xitrix.github.io/iTorrent/AltStore.json",
		"https://altstore.oatmealdome.me/",
		"https://raw.githubusercontent.com/LiveContainer/LiveContainer/refs/heads/main/apps.json",
		"https://pokemmo.com/altstore",
		"https://provenance-emu.com/apps.json",
		"https://community-apps.sidestore.io/sidecommunity.json",
		"https://alt.getutm.app",
		"https://raw.githubusercontent.com/paigely/Navic/refs/heads/master/app-repo.json",
		"https://stikdebug.xyz/index.json",
		"https://apps.manicemu.site/altstore",
		"https://alt.crystall1ne.dev"
	].map { URL(string: $0)! }
	
	@State private var _isImporting = false
	@State private var _sourceURL = ""
	@State private var _errorMessage: String?
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("Add Source"), displayMode: .inline) {
			Form {
				NBSection(.localized("Source URL")) {
					TextField(.localized("Enter Source URL"), text: $_sourceURL)
						.keyboardType(.URL)
						.textInputAutocapitalization(.never)
				} footer: {
					Text(.localized("The only supported repositories are AltStore repositories."))
					Link(String.localized("Learn more about how to setup a repository..."), destination: URL(string: "https://faq.altstore.io/developers/make-a-source")!)
				}
				
				Section {
					Button(.localized("Import"), systemImage: "square.and.arrow.down") {
						_isImporting = true
						_errorMessage = nil
						_fetchImportedRepositories(UIPasteboard.general.string) {
							_isImporting = false
							dismiss()
						} onFailure: { message in
							_isImporting = false
							_errorMessage = message
						}
					}
					.disabled(_isImporting)
					
					Button(.localized("Export"), systemImage: "doc.on.doc") {
						let urls = Storage.shared.getSources().compactMap { $0.sourceURL?.absoluteString }
						guard !urls.isEmpty else {
							UIAlertController.showAlertWithOk(
								title: .localized("Error"),
								message: .localized("No sources to export")
							)
							return
						}
						UIPasteboard.general.string = urls.joined(separator: "\n")
						UIAlertController.showAlertWithOk(
							title: .localized("Success"),
							message: .localized("Sources copied to clipboard")
						) {
							dismiss()
						}
					}
				} footer: {
					Text(.localized("Supports importing from KravaSign/MapleSign and ESign."))
				}

				if let errorMessage = _errorMessage {
					Section {
						Label(errorMessage, systemImage: "exclamationmark.circle")
							.font(.footnote)
							.foregroundStyle(.orange)
					}
				}
				
				if !_filteredRecommendedSourcesData.isEmpty {
					NBSection(.localized("Featured")) {
						ForEach(_filteredRecommendedSourcesData, id: \.url) { (url, source) in
							HStack(spacing: 2) {
								FRIconCellView(
									title: source.name ?? .localized("Unknown"),
									subtitle: url.absoluteString,
									iconUrl: source.currentIconURL
								)
								Button {
									Storage.shared.addSource(url, repository: source) { _ in
										_refreshFilteredRecommendedSourcesData()
									}
								} label: {
									NBButton(.localized("Add"), systemImage: "arrow.down", style: .text)
								}
							}
						}
					} footer: {
						Text(.localized("Open an [issue](https://github.com/claration/Feather/issues) on GitHub if you want your source to be featured."))
					}
				}
			}
			.toolbar {
				NBToolbarButton(role: .cancel)
				
				if !_isImporting {
					NBToolbarButton(
						.localized("Save"),
						style: .text,
						placement: .confirmationAction,
						isDisabled: _sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
					) {
						_isImporting = true
						_errorMessage = nil
						FR.handleSource(_sourceURL, onFailure: { message in
							_isImporting = false
							_errorMessage = message
						}) {
							_isImporting = false
							dismiss()
						}
					}
				} else {
					ToolbarItem(placement: .confirmationAction) {
						ProgressView()
					}
				}
			}
			.animation(.smooth, value: _filteredRecommendedSourcesData.map { $0.data.id ?? "" })
			.task {
				await _fetchRecommendedRepositories()
			}
		}
	}
	
	private func _fetchRecommendedRepositories() async {
		let fetched = await _concurrentFetchRepositories(from: recommendedSources)
		await MainActor.run {
			recommendedSourcesData = fetched
			_refreshFilteredRecommendedSourcesData()
		}
	}
	
	private func _fetchImportedRepositories(
		_ code: String?,
		competion: @escaping () -> Void,
		onFailure: @escaping (String) -> Void
	) {
		guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
			onFailure("剪贴板为空，请先复制软件源地址或导入码。")
			return
		}
		
		let handler = ASDeobfuscator(with: code)
		let repoUrls = handler.decode().compactMap { URL(string: $0) }
		guard !repoUrls.isEmpty else {
			onFailure("剪贴板中没有可识别的软件源地址。")
			return
		}
		
		Task {
			let fetched = await _concurrentFetchRepositories(from: repoUrls)
			guard !fetched.isEmpty else {
				await MainActor.run {
					onFailure("无法加载剪贴板中的软件源，请检查网络或地址后重试。")
				}
				return
			}
			
			let dict = Dictionary(fetched, uniquingKeysWith: { first, _ in first })

			await MainActor.run {
				Storage.shared.addSources(repos: dict) { _ in
					competion()
				}
			}
		}
	}
	
	private func _concurrentFetchRepositories(
		from urls: [URL]
	) async -> [(url: URL, data: ASRepository)] {
		var results: [(url: URL, data: ASRepository)] = []
		
		await withTaskGroup(of: (URL, ASRepository)?.self) { group in
			for url in urls {
				group.addTask {
					do {
						let request = CloudSourceAuth.authorizedRequest(for: url, kind: .feed)
						let (data, response) = try await URLSession.shared.data(for: request, delegate: CloudSourceAuth.redirectDelegate)
						guard (response as? HTTPURLResponse)?.statusCode == 200 else {
							throw URLError(.badServerResponse)
						}
						let repo = try JSONDecoder().decode(ASRepository.self, from: data)
						return (url, repo)
					} catch {
						Logger.misc.error("Failed to fetch \(url): \(error.localizedDescription)")
						return nil
					}
				}
			}
			for await item in group {
				if let item { results.append(item) }
			}
		}
		
		return results
	}

}

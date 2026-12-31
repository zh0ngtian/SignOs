//
//  SourcesViewModel.swift
//  Feather
//
//  Created by samara on 30.04.2025.
//

import Foundation
import AltSourceKit
import SwiftUI
import NimbleJSON
import CoreData

// MARK: - Class
final class SourcesViewModel: ObservableObject {
	static let shared = SourcesViewModel()
	
	typealias RepositoryDataHandler = Result<ASRepository, Error>
	
	private let _dataService = NBFetchService()
	
	var isFinished = true
	@Published var sources: [AltSource: ASRepository] = [:]
	@MainActor private var _revision = 0
	@MainActor private var _synchronizationTask: Task<Void, Never>?
	@Published private(set) var isSynchronizingSources = false
	@Published private(set) var sourceRefreshIssues: [String] = []

    /// Keep manual synchronization alive when SwiftUI cancels the refresh waiter.
    @MainActor
    func synchronizeAndRefreshSources() async {
        if let task = _synchronizationTask {
            await task.value
            return
        }
        let task = Task { @MainActor in
            defer {
                self._synchronizationTask = nil
                self.isSynchronizingSources = false
            }
            self.isSynchronizingSources = true
            self.sourceRefreshIssues = []
            // Do not let an older browsing fetch overwrite the manual refresh.
            self._revision += 1
            let revision = self._revision
            let sources = Storage.shared.getSources().filter { !$0.isDeleted }
            let enabled = sources.filter { SourcePolicy.isEnabled(url: $0.sourceURL, identifier: $0.identifier) }
            do {
                self.sourceRefreshIssues = try await SourceSynchronization.synchronizeManagedSources(enabled)
            } catch {
                self.sourceRefreshIssues = [error.localizedDescription]
            }
            let activeSources = sources.filter { !$0.isDeleted && $0.managedObjectContext != nil }
            let snapshots: [(index: Int, name: String, url: URL?)] = activeSources.enumerated().map {
                ($0.offset, $0.element.name ?? .localized("Source"), $0.element.sourceURL)
            }
            let fetched = await Self._fetchRepositoriesConcurrently(snapshots, maxConcurrency: 6)
            guard self._revision == revision else { return }
            var dates = UserDefaults.standard.dictionary(forKey: "SignOs.sourceRefreshDates") as? [String: Date] ?? [:]
            var didUpdateIcon = false
            for (index, outcome) in fetched {
                let source = activeSources[index]
                guard !source.isDeleted, source.managedObjectContext != nil else { continue }
                switch outcome {
                case .success(let (repository, authInvalid)):
                    if authInvalid {
                        let notice = CloudSourceAuth.invalidAuthMessage(for: source.name ?? source.sourceURL?.host)
                        if !self.sourceRefreshIssues.contains(notice) { self.sourceRefreshIssues.append(notice) }
                    }
                    if source.iconURL != repository.currentIconURL {
                        source.iconURL = repository.currentIconURL
                        didUpdateIcon = true
                    }
                    dates[source.identifier ?? ""] = Date()
                    self.sources[source] = repository
                case .failure(let error):
                    self.sourceRefreshIssues.append("\(snapshots[index].name): \(error.localizedDescription)")
                }
            }
            UserDefaults.standard.set(dates, forKey: "SignOs.sourceRefreshDates")
            if didUpdateIcon { Storage.shared.saveContext() }
        }
        _synchronizationTask = task
        await task.value
    }

	/// Replace the browsing cache with the exact snapshot used by the update check.
	@MainActor
	func applySynchronizedRepositories(_ repositories: [(AltSource, ASRepository)]) {
		_revision += 1
		var refreshed: [AltSource: ASRepository] = [:]
		var dates = UserDefaults.standard.dictionary(forKey: "SignOs.sourceRefreshDates") as? [String: Date] ?? [:]
		var didUpdateIcon = false
		for (source, repository) in repositories {
			guard !source.isDeleted, source.managedObjectContext != nil else { continue }
			refreshed[source] = repository
			dates[source.identifier ?? ""] = Date()
			if source.iconURL != repository.currentIconURL {
				source.iconURL = repository.currentIconURL
				didUpdateIcon = true
			}
		}
		UserDefaults.standard.set(dates, forKey: "SignOs.sourceRefreshDates")
		sources = refreshed
		if didUpdateIcon { Storage.shared.saveContext() }
	}
	
    /// Refresh only this subscription, retaining its last successful data on failure.
    @MainActor
    func refreshSource(_ source: AltSource) async throws {
        guard let url = source.sourceURL else { throw URLError(.badURL) }
        let revision = _revision
        let (repository, authInvalid) = try await Self._fetchRepository(from: url)
        try Task.checkCancellation()
        guard _revision == revision, !source.isDeleted, source.managedObjectContext != nil else { return }
        if authInvalid {
            let notice = CloudSourceAuth.invalidAuthMessage(for: source.name ?? url.host)
            if !sourceRefreshIssues.contains(notice) { sourceRefreshIssues.append(notice) }
        }
        if source.iconURL != repository.currentIconURL {
            source.iconURL = repository.currentIconURL
            Storage.shared.saveContext()
        }
        var dates = UserDefaults.standard.dictionary(forKey: "SignOs.sourceRefreshDates") as? [String: Date] ?? [:]
        dates[source.identifier ?? ""] = Date()
        UserDefaults.standard.set(dates, forKey: "SignOs.sourceRefreshDates")
        sources[source] = repository
    }

    nonisolated private static func _fetchRepository(from url: URL) async throws -> (ASRepository, Bool) {
        let request = CloudSourceAuth.authorizedRequest(for: url, kind: .feed)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: CloudSourceAuth.redirectDelegate)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let authInvalid = CloudSourceAuth.isInvalidAuthResponse(response)
        if authInvalid { CloudSourceAuth.markAuthInvalid(for: url) }
        else { CloudSourceAuth.clearAuthInvalid(for: url) }
        let repository = try JSONDecoder().decode(ASRepository.self, from: data)
        return (repository, authInvalid)
    }

    nonisolated private static func _fetchRepositoriesConcurrently(
        _ snapshots: [(index: Int, name: String, url: URL?)],
        maxConcurrency: Int
    ) async -> [(Int, Result<(ASRepository, Bool), Error>)] {
        guard !snapshots.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Result<(ASRepository, Bool), Error>).self) { group in
            var iterator = snapshots.makeIterator()
            func enqueue(_ item: (index: Int, name: String, url: URL?)) {
                group.addTask {
                    guard let url = item.url else { return (item.index, .failure(URLError(.badURL))) }
                    do {
                        return (item.index, .success(try await _fetchRepository(from: url)))
                    } catch {
                        return (item.index, .failure(error))
                    }
                }
            }
            for _ in 0..<min(maxConcurrency, snapshots.count) {
                if let next = iterator.next() { enqueue(next) }
            }
            var results: [(Int, Result<(ASRepository, Bool), Error>)] = []
            results.reserveCapacity(snapshots.count)
            while let result = await group.next() {
                results.append(result)
                if let next = iterator.next() { enqueue(next) }
            }
            return results.sorted { $0.0 < $1.0 }
        }
    }

	func fetchSources(_ sources: FetchedResults<AltSource>, refresh: Bool = false, batchSize: Int = 4) async {
		if let task = await MainActor.run(body: { self._synchronizationTask }) { await task.value }
		guard isFinished else { return }
		
		// check if sources to be fetched are the same as before, if yes, return
		// also skip check if refresh is true
		if !refresh, sources.allSatisfy({ self.sources[$0] != nil }) { return }
		
		// isfinished is used to prevent multiple fetches at the same time
		isFinished = false
		defer { isFinished = true }
		
		let revision = await MainActor.run {
			guard self._synchronizationTask == nil else { return nil as Int? }
			self.sources = [:]
			return self._revision as Int?
		}
		guard let revision else { return }
		
		let sourcesArray = Array(sources)
		
		for startIndex in stride(from: 0, to: sourcesArray.count, by: batchSize) {
			let endIndex = min(startIndex + batchSize, sourcesArray.count)
			let batch = sourcesArray[startIndex..<endIndex]
			
			let batchResults = await withTaskGroup(of: (AltSource, ASRepository?, Bool).self, returning: [(AltSource, ASRepository, Bool)].self) { group in
				for source in batch {
					group.addTask {
						guard let url = source.sourceURL else {
							return (source, nil, false)
						}
						do {
							let request = CloudSourceAuth.authorizedRequest(for: url, kind: .feed)
							let (data, response) = try await URLSession.shared.data(for: request, delegate: CloudSourceAuth.redirectDelegate)
							guard (response as? HTTPURLResponse)?.statusCode == 200 else {
								return (source, nil, false)
							}
							let authInvalid = CloudSourceAuth.isInvalidAuthResponse(response)
							if authInvalid { CloudSourceAuth.markAuthInvalid(for: url) }
							else { CloudSourceAuth.clearAuthInvalid(for: url) }
							let repo = try JSONDecoder().decode(ASRepository.self, from: data)
							return (source, repo, authInvalid)
						} catch {
							return (source, nil, false)
						}
					}
				}
				
				var results: [(AltSource, ASRepository, Bool)] = []
				for await (source, repo, authInvalid) in group {
					if let repo {
						results.append((source, repo, authInvalid))
					}
				}
				return results
			}
			
			await MainActor.run {
				// An update check may have synchronized newer data while this fetch was running.
				guard self._revision == revision else { return }
				var didUpdateIcon = false
				for (source, repo, authInvalid) in batchResults {
					guard !source.isDeleted, source.managedObjectContext != nil else { continue }
					if authInvalid {
						let notice = CloudSourceAuth.invalidAuthMessage(for: source.name ?? source.sourceURL?.host)
						if !self.sourceRefreshIssues.contains(notice) { self.sourceRefreshIssues.append(notice) }
					}
					if source.iconURL != repo.currentIconURL {
						source.iconURL = repo.currentIconURL
						didUpdateIcon = true
					}
					var dates = UserDefaults.standard.dictionary(forKey: "SignOs.sourceRefreshDates") as? [String: Date] ?? [:]
                    dates[source.identifier ?? ""] = Date()
                    UserDefaults.standard.set(dates, forKey: "SignOs.sourceRefreshDates")
                    self.sources[source] = repo
				}
				if didUpdateIcon {
					Storage.shared.saveContext()
				}
			}
		}
	}
}

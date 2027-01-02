import Foundation
import Observation

@Observable @MainActor
final class CloudSourceStore {
    private(set) var snapshot: CloudSourceSnapshot?
    private(set) var isBusy = false
    var errorMessage: String?
    private(set) var endpoint: URL?
    @ObservationIgnored private var token = ""
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var expectedIdentifier: String?

    init(session: URLSession = .shared) { self.session = session }

    var sourceURL: URL? {
        guard let endpoint, let id = snapshot?.settings.id else { return nil }
        return endpoint.appendingPathComponent("sources/\(id).json")
    }

    func connect(address: String, token: String, expectedIdentifier: String? = nil) async {
        await perform {
            let endpoint = try CloudSourceEndpoint.baseURL(address)
            self.endpoint = endpoint
            self.expectedIdentifier = expectedIdentifier
            self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
            try await self.load()
            try CloudSourceCredentials.save(self.token, for: endpoint)
            CloudSourceAuth.clearAuthInvalid(for: endpoint)
            self.onAuthChanged?()
        }
    }

    func disconnect() {
        if let endpoint {
            CloudSourceCredentials.remove(for: endpoint)
            CloudSourceAuth.clearAuthInvalid(for: endpoint)
            CloudSourceAuth.clearProtectedIcons(for: endpoint)
        }
        snapshot = nil
        token = ""
        endpoint = nil
        expectedIdentifier = nil
        onAuthChanged?()
    }

    func refresh() async { await perform { try await self.load() } }

    var workingIDs: [String] { snapshot?.entries.filter(\.isWorking).map(\.id) ?? [] }

    private static let pollIntervalsMs = [300, 500, 800, 1200, 2000]

    func pollSubscriptions() async {
        var step = 0
        while !workingIDs.isEmpty {
            let delay = snapshot?.entries.contains(where: \.isActivelySyncing) == true ? Self.pollIntervalsMs[step] : 2000
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            await perform { try await self.loadStatus(ids: self.workingIDs) }
            step = min(step + 1, Self.pollIntervalsMs.count - 1)
        }
    }

    private func loadStatus(ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        guard var state = snapshot, state.supportsBatchSubscriptions == true else { return try await load() }
        struct Status: Decodable {
            let refresh: Bool?
            let identifier: String?
            let revision: Int?
            let entries: [CloudSourceEntry]?
        }
        let data = try await request("POST", "/api/entries/status", body: ["ids": ids, "revision": state.revision])
        let result = try JSONDecoder().decode(Status.self, from: data)
        guard result.refresh != true, result.identifier == state.settings.identifier,
              let revision = result.revision, let entries = result.entries,
              entries.count == ids.count, Set(entries.map(\.id)) == Set(ids) else { return try await load() }
        let updates = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        for i in state.entries.indices {
            guard var entry = updates[state.entries[i].id] else { continue }
            entry.history = state.entries[i].history
            state.entries[i] = entry
        }
        state.revision = revision
        snapshot = state
    }

    func discover(config: CloudSourceConfiguration) async throws -> [CloudSourceCandidate] {
        struct Result: Decodable { let candidates: [CloudSourceCandidate] }
        let data = try await request("POST", "/api/discover", body: ["config": try object(config)])
        return try JSONDecoder().decode(Result.self, from: data).candidates
    }

    func save(config: CloudSourceConfiguration, entryID: String?) async -> Bool {
        if entryID == nil, snapshot?.supportsBatchSubscriptions == true {
            return await save(configurations: [config]).count == 1
        }
        var succeeded = false
        await perform {
            let path = entryID.map { "/api/entries/\($0)" } ?? "/api/entries"
            _ = try await self.request(entryID == nil ? "POST" : "PATCH", path, body: ["revision": self.snapshot?.revision ?? 0, "config": try self.object(config)])
            try await self.load()
            succeeded = true
        }
        return succeeded
    }

    private func createBatch(_ configs: [CloudSourceConfiguration], state: CloudSourceSnapshot) async throws -> [String?] {
        struct Batch: Decodable {
            let revision: Int
            let entries: [CloudSourceEntry]
        }
        let known = Set(state.entries.map(\.id))
        var acknowledged = false
        do {
            let data = try await request("POST", "/api/entries/batch", body: [
                "revision": state.revision, "configs": try configs.map { try object($0) }
            ])
            acknowledged = true
            let result = try JSONDecoder().decode(Batch.self, from: data)
            let ids = result.entries.map(\.id)
            guard ids.count == configs.count, Set(ids).count == ids.count, known.isDisjoint(with: ids) else {
                throw URLError(.badServerResponse)
            }
            var updated = state
            updated.revision = result.revision
            updated.entries += result.entries
            snapshot = updated
            return ids
        } catch {
            let failure = error as NSError
            if failure.domain == "CloudSource" && (400..<500).contains(failure.code) { throw error }
            // A lost response may follow an atomic commit. Never replay the POST.
            if (try? await load()) != nil, let snapshot {
                let added = snapshot.entries.filter { !known.contains($0.id) }
                let ids = configs.compactMap { config -> String? in
                    let matches = added.filter { $0.config.matchesSubscription(config) }
                    return matches.count == 1 ? matches[0].id : nil
                }
                if Set(ids).count == configs.count { return ids }
            }
            if acknowledged { return Array(repeating: nil, count: configs.count) }
            throw error
        }
    }

    /// One ID per created subscription in selection order. A malformed success response
    /// still counts as saved even if the catalog cannot recover its ID.
    func save(configurations: [CloudSourceConfiguration]) async -> [String?] {
        var savedIDs: [String?] = []
        await perform {
            if let state = self.snapshot, state.supportsBatchSubscriptions == true {
                savedIDs = try await self.createBatch(configurations, state: state)
                return
            }
            struct Result: Decodable {
                struct Entry: Decodable { let id: String }
                let revision: Int
                let entry: Entry
            }
            var revision = self.snapshot?.revision ?? 0
            var knownIDs = Set(self.snapshot?.entries.map(\.id) ?? [])
            for config in configurations {
                try Task.checkCancellation()
                var acknowledged = false
                do {
                    let data = try await self.request("POST", "/api/entries", body: ["revision": revision, "config": try self.object(config)])
                    acknowledged = true
                    let result = try JSONDecoder().decode(Result.self, from: data)
                    savedIDs.append(result.entry.id)
                    revision = result.revision
                    knownIDs.insert(result.entry.id)
                } catch {
                    // A timed-out POST may have succeeded. Only link a result to
                    // an unambiguous new entry, never a pre-existing subscription.
                    let failure = error as NSError
                    let rejected = failure.domain == "CloudSource" && (400..<500).contains(failure.code)
                    var recoveredID: String?
                    if (try? await self.load()) != nil, !rejected {
                        let matches = self.snapshot?.entries.filter {
                            !knownIDs.contains($0.id) && $0.config.matchesSubscription(config)
                        } ?? []
                        if matches.count == 1 { recoveredID = matches[0].id }
                    }
                    if acknowledged || recoveredID != nil { savedIDs.append(recoveredID) }
                    if recoveredID != nil && savedIDs.count == configurations.count { return }
                    throw error
                }
            }
            try await self.load()
        }
        let savedCount = savedIDs.count
        if savedCount > 0, savedCount < configurations.count, let errorMessage {
            self.errorMessage = "已添加 \(savedCount) 个订阅，剩余 \(configurations.count - savedCount) 个未添加。\(errorMessage)"
        }
        return savedIDs
    }

    func confirm(_ entry: CloudSourceEntry) async {
        await perform {
            _ = try await self.request("POST", "/api/entries/\(entry.id)/confirm", body: ["revision": self.snapshot?.revision ?? 0])
            try await self.load()
            self.onAuthChanged?()
        }
    }

    func synchronize(_ entry: CloudSourceEntry? = nil) async {
        await perform {
            let path = entry.map { "/api/entries/\($0.id)/sync" } ?? "/api/sync"
            let body: [String: Any] = entry == nil ? ["force": true] : [:]
            _ = try await self.request("POST", path, body: body)
            try await self.load()
        }
    }

    /// Manual update checks wait for remote parsing before downloading the public feed.
    func synchronizeAndWait(address: String, token: String, expectedIdentifier: String?) async throws -> [String] {
        guard !isBusy else { throw URLError(.resourceUnavailable) }
        isBusy = true
        defer { isBusy = false }
        let baseEndpoint = try CloudSourceEndpoint.baseURL(address)
        endpoint = baseEndpoint
        self.token = token
        self.expectedIdentifier = expectedIdentifier
        try await load()
        let activeEntries = snapshot?.entries.filter { !$0.config.paused } ?? []
        guard !activeEntries.isEmpty else { return [] }

        // Prefer a single forced bulk sync; fall back to bounded concurrent per-entry syncs
        // when connected to an older aggregator worker that does not acknowledge `forced: true`.
        let bulkForced = try await triggerBulkForcedSync()
        if !bulkForced {
            try await triggerPerEntrySyncs(activeEntries.map(\.id), endpoint: baseEndpoint, token: token)
        }

        try await load()
        let deadline = Date().addingTimeInterval(60)
        var pollStep = 0
        while snapshot?.entries.contains(where: { !$0.config.paused && $0.isActivelySyncing }) == true {
            guard Date() < deadline else {
                throw NSError(domain: "CloudSource", code: 3, userInfo: [NSLocalizedDescriptionKey: "远端同步尚未完成，请稍后在更新页下拉重试。"])
            }
            let delayMs = Self.pollIntervalsMs[min(pollStep, Self.pollIntervalsMs.count - 1)]
            pollStep += 1
            try await Task.sleep(for: .milliseconds(delayMs))
            try await loadStatus(ids: workingIDs)
        }
        try Task.checkCancellation()
        return snapshot?.entries.filter { !$0.config.paused && ($0.status == "failed" || $0.status == "retrying") }.map {
            "\($0.title): \($0.error?.message ?? $0.statusText)"
        } ?? []
    }

    private func triggerBulkForcedSync() async throws -> Bool {
        struct BulkResponse: Decodable { let forced: Bool? }
        do {
            let data = try await request("POST", "/api/sync", body: ["force": true])
            let response = try? JSONDecoder().decode(BulkResponse.self, from: data)
            return response?.forced == true
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            let code = (error as NSError).code
            if (error as NSError).domain == "CloudSource" && (code == 401 || code == 403) {
                throw error
            }
            return false
        }
    }

    private func triggerPerEntrySyncs(_ entryIDs: [String], endpoint: URL, token: String) async throws {
        let session = self.session
        let maxConcurrency = 6
        let emptyBody = Data("{}".utf8)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = entryIDs.makeIterator()
            for _ in 0..<min(maxConcurrency, entryIDs.count) {
                guard let id = iterator.next() else { break }
                group.addTask {
                    try Task.checkCancellation()
                    _ = try await Self.performRequest(
                        session: session, endpoint: endpoint, token: token,
                        method: "POST", path: "/api/entries/\(id)/sync", bodyData: emptyBody
                    )
                }
            }
            while try await group.next() != nil {
                if let id = iterator.next() {
                    group.addTask {
                        try Task.checkCancellation()
                        _ = try await Self.performRequest(
                            session: session, endpoint: endpoint, token: token,
                            method: "POST", path: "/api/entries/\(id)/sync", bodyData: emptyBody
                        )
                    }
                }
            }
        }
    }

    var onEntryDeleted: ((CloudSourceEntry, URL?, String?) -> Void)?
    var onBackupRestored: ((URL?, String?) -> Void)?
    var onAuthChanged: (() -> Void)?

    func delete(_ entry: CloudSourceEntry) async {
        await perform {
            _ = try await self.request("DELETE", "/api/entries/\(entry.id)", body: ["revision": self.snapshot?.revision ?? 0])
            self.onEntryDeleted?(entry, self.sourceURL, self.snapshot?.settings.identifier)
            try await self.load()
        }
    }

    func updateSettings(name: String, description: String) async {
        await perform {
            _ = try await self.request("PATCH", "/api/settings", body: ["revision": self.snapshot?.revision ?? 0, "name": name, "description": description])
            try await self.load()
        }
    }

    func exportBackup() async throws -> Data { try await request("GET", "/api/export") }

    func restoreBackup(_ data: Data) async {
        await perform {
            let backup = try JSONSerialization.jsonObject(with: data)
            _ = try await self.request("POST", "/api/restore", body: ["revision": self.snapshot?.revision ?? 0, "backup": backup])
            self.onBackupRestored?(self.sourceURL, self.snapshot?.settings.identifier)
            try await self.load()
        }
    }

    func rotateToken() async -> String? {
        let newToken = UUID().uuidString + UUID().uuidString
        var succeeded = false
        await perform {
            _ = try await self.request("POST", "/api/token", body: ["token": newToken])
            self.token = newToken
            if let endpoint = self.endpoint {
                try CloudSourceCredentials.save(newToken, for: endpoint)
                CloudSourceAuth.clearAuthInvalid(for: endpoint)
            }
            self.onAuthChanged?()
            succeeded = true
        }
        return succeeded ? newToken : nil
    }

    private func load() async throws {
        let data = try await request("GET", "/api/catalog")
        let loaded = try JSONDecoder().decode(CloudSourceSnapshot.self, from: data)
        guard expectedIdentifier == nil || loaded.settings.identifier == expectedIdentifier else {
            snapshot = nil
            throw NSError(domain: "CloudSource", code: 2, userInfo: [NSLocalizedDescriptionKey: "管理服务返回的软件源与当前订阅不一致。"])
        }
        snapshot = loaded
    }

    private func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Data {
        guard let endpoint else { throw URLError(.badURL) }
        let bodyData = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await Self.performRequest(
            session: session, endpoint: endpoint, token: token,
            method: method, path: path, bodyData: bodyData
        )
    }

    nonisolated private static func performRequest(
        session: URLSession, endpoint: URL, token: String,
        method: String, path: String, bodyData: Data? = nil
    ) async throws -> Data {
        var request = URLRequest(url: endpoint.appendingPathComponent(String(path.dropFirst())), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("SignOs-App/1", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let bodyData {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            struct Failure: Decodable { let error: CloudSourceFailure }
            let reason = try? JSONDecoder().decode(Failure.self, from: data)
            throw NSError(domain: "CloudSource", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: reason?.error.message ?? "软件源请求失败（HTTP \(http.statusCode)）"])
        }
        return data
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do { try await operation() }
        catch is CancellationError { }
        catch let error as URLError where error.code == .cancelled { }
        catch {
            errorMessage = error.localizedDescription
            // Refresh after a conflict to let the next edit use the current revision.
            if (error as NSError).code == 409 { try? await load() }
        }
    }
}

import Foundation

final class SubscriptionFixtureProtocol: URLProtocol {
    static var revision = 0
    static var supportsBatch = false
    static var paths: [String] = []
    static var polledIDs: [String] = []
    static var refreshRequired = false
    static var loseBatch = false
    static var entries: [[String: Any]] = []
    static var writes: [[String: Any]] = []
    static var failPattern: String?
    static var loseResponsePattern: String?
    static var malformedResponsePattern: String?
    static var conflictPattern: String?
    static var failRefresh = false
    static var lastCreatedID: String { entries.last!["id"] as! String }
    static var confirmations: [String] = []

    static func finishParsing() {
        for index in entries.indices where entries[index]["status"] as? String == "queued" {
            entries[index]["status"] = "ready"
            entries[index]["current"] = [
                "metadata": ["name": "App", "bundleIdentifier": "test.app", "version": "1.2.3"],
                "downloadURL": "https://fixture.example/app.ipa", "date": "2026-01-01", "inspectedAt": "2026-01-01",
                "inspection": ["fullBytes": 123, "downloadedBytes": 123, "crc32": "abc", "plistFormat": "xml"]
            ] as [String: Any]
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        func respond(_ object: [String: Any], status: Int = 200) {
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: object))
            client!.urlProtocolDidFinishLoading(self)
        }
        Self.paths.append(request.url!.path)
        if request.url!.path == "/api/catalog" {
            if Self.failRefresh { respond(["error": ["code": "UNAVAILABLE", "message": "刷新失败"]], status: 503); return }
            respond(["revision": Self.revision, "supportsBatchSubscriptions": Self.supportsBatch, "settings": ["id": "test", "identifier": "test.source", "name": "Test", "description": ""], "entries": Self.entries])
            return
        }
        let body = try! JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStream!.readData()) as! [String: Any]
        if request.url!.path == "/api/entries/status" {
            Self.polledIDs = body["ids"] as! [String]
            if Self.refreshRequired { respond(["refresh": true]); return }
            let selected = Self.entries.filter { Self.polledIDs.contains($0["id"] as! String) }
            respond(["entries": selected.reversed().map { $0 }, "revision": Self.revision, "identifier": "test.source"])
            return
        }
        if request.url!.path == "/api/discover" {
            let config = body["config"] as? [String: Any]
            if (config?["repository"] as? String)?.contains("ipa-archive") == true {
                respond(["candidates": [
                    ["id": 11, "name": "Quantumult.X_1.9.0.ipa", "tag": "quantumult-x-v1.9.0-b973", "suggestedTagPrefix": "quantumult-x-", "size": 80664509, "url": "https://fixture.example/qx.ipa"],
                    ["id": 12, "name": "Bilibili_3.20.1_82300200.ipa", "tag": "bilibili-inter-v3.20.1-b82300200", "suggestedTagPrefix": "bilibili-inter-", "size": 183082982, "url": "https://fixture.example/bili.ipa"]
                ]])
                return
            }
            respond(["candidates": [
                ["id": 1, "name": "App-v1.2.3-unsigned.ipa", "tag": "v1.2.3", "size": 123, "url": "https://fixture.example/unsigned.ipa"],
                ["id": 2, "name": "App-v1.2.3-signed.ipa", "tag": "v1.2.3", "size": 124, "url": "https://fixture.example/signed.ipa"]
            ]])
            return
        }
        precondition(body["revision"] as! Int == Self.revision, "Each write must use the last returned revision")
        if request.url!.path == "/api/entries/batch" {
            let configs = body["configs"] as! [[String: Any]]
            let created: [[String: Any]] = configs.map { config in
                ["id": UUID().uuidString, "revision": 1, "config": config,
                 "published": false, "history": [], "status": "queued"]
            }
            Self.entries += created
            Self.revision += 1
            if Self.loseBatch {
                client!.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            respond(["revision": Self.revision, "entries": created], status: 201)
            return
        }
        if request.url!.lastPathComponent == "confirm" {
            let id = request.url!.deletingLastPathComponent().lastPathComponent
            let index = Self.entries.firstIndex { $0["id"] as? String == id }!
            precondition(Self.entries[index]["status"] as? String == "ready")
            Self.confirmations.append(id)
            Self.entries[index]["published"] = true
            Self.entries[index]["status"] = "succeeded"
            Self.revision += 1
            respond(["revision": Self.revision, "entry": Self.entries[index]])
            return
        }
        var config = body["config"] as! [String: Any]
        Self.writes.append(config)
        if config["assetPattern"] as? String == Self.failPattern {
            respond(["error": ["code": "ENTRY_LIMIT", "message": "模拟添加失败"]], status: 422)
            return
        }
        config["repository"] = "owner/repo"
        Self.revision += 1
        let entry: [String: Any] = ["id": UUID().uuidString, "revision": 1, "config": config,
            "published": false, "history": [], "status": "queued"]
        Self.entries.append(entry)
        if config["assetPattern"] as? String == Self.conflictPattern {
            // Another client created a matching entry and our write was rejected.
            respond(["error": ["code": "CONFLICT", "message": "修订号冲突"]], status: 409)
            return
        }
        if config["assetPattern"] as? String == Self.loseResponsePattern {
            client!.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        if config["assetPattern"] as? String == Self.malformedResponsePattern {
            respond(["revision": Self.revision])
            return
        }
        respond(["revision": Self.revision, "entry": entry])
    }
}

private extension InputStream {
    func readData() -> Data {
        open(); defer { close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while hasBytesAvailable {
            let count = read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

@main
struct CloudSourceSubscriptionRegression {
    @MainActor
    static func main() async throws {
        let names = ["App-v1.2.3-unsigned.ipa", "App-v1.2.3-signed.ipa"]
        let patterns = names.map { CloudSourceAssetRule.suggestedPattern(for: $0, candidateNames: names) }
        precondition(patterns == ["App-*-unsigned.ipa", "App-*-signed.ipa"])
        for (index, pattern) in patterns.enumerated() {
            precondition(CloudSourceAssetRule.validationMessage(pattern: pattern, selectedName: names[index], candidateNames: names) == nil)
        }
        let variants = ["App-1.0.ipa", "App-2.0.ipa"]
        precondition(CloudSourceAssetRule.suggestedPattern(for: variants[0], candidateNames: variants) == variants[0])
        precondition(CloudSourceAssetRule.validationMessage(pattern: "App-*.ipa", selectedName: names[0], candidateNames: names) != nil)
        precondition(CloudSourceAssetRule.validationMessage(pattern: patterns[1], selectedName: names[0], candidateNames: names) != nil)
        precondition(CloudSourceAssetRule.validationMessage(pattern: " ", selectedName: names[0], candidateNames: names) != nil)
        precondition(CloudSourceAssetRule.validationMessage(pattern: "../*.ipa", selectedName: names[0], candidateNames: names) != nil)
        precondition(CloudSourceAssetRule.matches(pattern: "APP-?-unsigned.ipa", name: "app-x-unsigned.ipa"))
        precondition(CloudSourceAssetRule.matches(pattern: "App[SE]+(1).ipa", name: "App[SE]+(1).ipa"))
        precondition(!CloudSourceAssetRule.matches(pattern: "App[SE]+(1).ipa", name: "AppS1.ipa"))
        precondition(CloudSourceAssetRule.suggestedPattern(for: "Bilibili_3.20.1_82300200.ipa", candidateNames: ["Bilibili_3.20.1_82300200.ipa"]) == "Bilibili_*.ipa")
        precondition(CloudSourceAssetRule.suggestedPattern(for: "Quantumult.X_1.9.0.ipa", candidateNames: ["Quantumult.X_1.9.0.ipa"]) == "Quantumult.X_*.ipa")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "quantumult-x-v1.9.0-b973") == "quantumult-x-")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "bilibili-inter-v3.20.1-b82300200") == "bilibili-inter-")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "v2ray-v1.0.0") == "v2ray-")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "build-c39c67baf6f9") == "build-")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "v1.98.26") == "")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "8.42.3") == "")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "2026-12-24") == "")
        precondition(CloudSourceAssetRule.suggestedTagPrefix(for: "latest") == "")
        precondition(CloudSourceAssetRule.tagPrefixValidationMessage(rule: "quantumult-x-", selectedTag: "quantumult-x-v1.9.0-b973") == nil)
        precondition(CloudSourceAssetRule.tagPrefixValidationMessage(rule: "bilibili-|quantumult-x-", selectedTag: "quantumult-x-v1.9.0-b973") == nil)
        precondition(CloudSourceAssetRule.tagPrefixValidationMessage(rule: "wrong-", selectedTag: "quantumult-x-v1.9.0-b973") != nil)
        precondition(CloudSourceAssetRule.tagPrefixValidationMessage(rule: "quantumult-x-|", selectedTag: "quantumult-x-v1.9.0-b973") != nil)
        let sameNameApps = [("App.ipa", "app-a-v1.0"), ("App.ipa", "app-b-v1.0")]
        let scopedA = CloudSourceAssetRule.scopedCandidateNames(tagPrefixRule: "app-a-", candidates: sameNameApps)
        precondition(scopedA == ["App.ipa"])
        precondition(CloudSourceAssetRule.validationMessage(pattern: "App.ipa", selectedName: "App.ipa", candidateNames: scopedA) == nil)
        let unscoped = CloudSourceAssetRule.scopedCandidateNames(tagPrefixRule: "", candidates: sameNameApps)
        precondition(CloudSourceAssetRule.validationMessage(pattern: "App.ipa", selectedName: "App.ipa", candidateNames: unscoped) != nil)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubscriptionFixtureProtocol.self]
        let store = CloudSourceStore(session: URLSession(configuration: configuration))
        let endpoint = "https://subscription-\(UUID().uuidString.lowercased()).example"
        await store.connect(address: endpoint, token: "test-token")
        defer { store.disconnect() }
        precondition(store.errorMessage == nil)
        var base = CloudSourceConfiguration()
        base.repository = "https://github.com/owner/repo/"
        let candidates = try await store.discover(config: base)
        precondition(candidates.count == 2 && candidates[0].id != candidates[1].id)
        let configs = patterns.map { pattern in
            var config = base
            config.assetPattern = pattern
            return config
        }
        let saved = await store.save(configurations: configs)
        precondition(saved.count == 2 && store.errorMessage == nil)
        precondition(store.snapshot?.entries.count == 2)
        precondition(Set(store.snapshot!.entries.map(\.id)).count == 2)
        precondition(store.snapshot!.entries.map(\.config.assetPattern) == patterns)

        precondition(saved == store.snapshot!.entries.map(\.id))
        precondition(store.snapshot!.entries.allSatisfy(\.isWorking))
        SubscriptionFixtureProtocol.finishParsing()
        SubscriptionFixtureProtocol.entries.reverse()
        await store.refresh()
        precondition(store.snapshot!.entries.allSatisfy { $0.status == "ready" && !$0.published })
        precondition(SubscriptionFixtureProtocol.confirmations.isEmpty)
        let first = store.snapshot!.entries.first { $0.id == saved[0] }!
        precondition(first.config.assetPattern == patterns[0])
        await store.confirm(first)
        precondition(SubscriptionFixtureProtocol.confirmations == [first.id])
        precondition(store.snapshot!.entries.filter(\.published).map(\.id) == [first.id])
        precondition(store.snapshot!.entries.first { $0.id == saved[1] }?.status == "ready")

        var third = base; third.assetPattern = "App-SE.ipa"
        var fourth = base; fourth.assetPattern = "App-Pro.ipa"
        SubscriptionFixtureProtocol.failPattern = fourth.assetPattern
        let partial = await store.save(configurations: [third, fourth])
        precondition(partial == [SubscriptionFixtureProtocol.lastCreatedID] && store.snapshot?.entries.count == 3)
        precondition(store.errorMessage?.contains("已添加 1 个订阅，剩余 1 个未添加") == true)
        SubscriptionFixtureProtocol.failPattern = nil
        let retried = await store.save(configurations: [fourth])
        precondition(retried == [SubscriptionFixtureProtocol.lastCreatedID] && store.errorMessage == nil)
        precondition(store.snapshot?.entries.filter { $0.config.assetPattern == third.assetPattern }.count == 1)

        var lost = base; lost.assetPattern = "App-Lost.ipa"
        var remaining = base; remaining.assetPattern = "App-Remaining.ipa"
        SubscriptionFixtureProtocol.loseResponsePattern = lost.assetPattern
        let reconciled = await store.save(configurations: [lost, remaining])
        precondition(reconciled == [SubscriptionFixtureProtocol.lastCreatedID] && store.snapshot?.entries.count == 5)
        SubscriptionFixtureProtocol.loseResponsePattern = nil
        let remainingIDs = await store.save(configurations: [remaining])
        precondition(remainingIDs == [SubscriptionFixtureProtocol.lastCreatedID])
        precondition(store.snapshot?.entries.filter { $0.config.assetPattern == lost.assetPattern }.count == 1)

        SubscriptionFixtureProtocol.failRefresh = true
        var final = base; final.assetPattern = "Final.ipa"
        let finalIDs = await store.save(configurations: [final])
        precondition(finalIDs == [SubscriptionFixtureProtocol.lastCreatedID] && store.errorMessage == "刷新失败", "Successful writes must not be retried if catalog refresh fails")
        SubscriptionFixtureProtocol.failRefresh = false
        await store.refresh()
        precondition(store.snapshot?.entries.count == 7)
        var conflict = base; conflict.assetPattern = "Concurrent.ipa"
        SubscriptionFixtureProtocol.conflictPattern = conflict.assetPattern
        let rejected = await store.save(configurations: [conflict])
        precondition(rejected.isEmpty && store.errorMessage == "修订号冲突")
        precondition(store.snapshot?.entries.last?.config.assetPattern == conflict.assetPattern)

        var malformed = base; malformed.assetPattern = "Malformed.ipa"
        SubscriptionFixtureProtocol.malformedResponsePattern = malformed.assetPattern
        let recovered = await store.save(configurations: [malformed])
        precondition(recovered == [SubscriptionFixtureProtocol.lastCreatedID] && store.errorMessage == nil)
        SubscriptionFixtureProtocol.failRefresh = true
        let unknown = await store.save(configurations: [malformed])
        precondition(unknown == [nil] && store.errorMessage != nil, "A 2xx response must not cause duplicate creation")
        SubscriptionFixtureProtocol.malformedResponsePattern = nil
        SubscriptionFixtureProtocol.failRefresh = false
        await store.refresh()
        var archive = CloudSourceConfiguration()
        archive.repository = "https://github.com/zh0ngtian/ipa-archive"
        let archiveCandidates = try await store.discover(config: archive)
        precondition(archiveCandidates.map(\.suggestedTagPrefix) == ["quantumult-x-", "bilibili-inter-"])
        let archiveConfigs = archiveCandidates.map { candidate -> CloudSourceConfiguration in
            let prefix = CloudSourceAssetRule.resolvedTagPrefix(suggested: candidate.suggestedTagPrefix, fallbackFilter: archive.tagPrefix, tag: candidate.tag)
            let scoped = CloudSourceAssetRule.scopedCandidateNames(tagPrefixRule: prefix, candidates: archiveCandidates.map { ($0.name, $0.tag) })
            var item = archive
            item.tagPrefix = prefix
            item.assetPattern = CloudSourceAssetRule.suggestedPattern(for: candidate.name, candidateNames: scoped)
            return item
        }
        precondition(archiveConfigs.map(\.tagPrefix) == ["quantumult-x-", "bilibili-inter-"])
        precondition(archiveConfigs.map(\.assetPattern) == ["Quantumult.X_*.ipa", "Bilibili_*.ipa"])
        let archiveIDs = await store.save(configurations: archiveConfigs)
        precondition(archiveIDs.count == 2 && store.errorMessage == nil)
        let savedArchive = archiveIDs.compactMap { id in store.snapshot?.entries.first { $0.id == id } }
        precondition(savedArchive.map(\.config.tagPrefix) == ["quantumult-x-", "bilibili-inter-"])
        precondition(savedArchive.map(\.config.assetPattern) == ["Quantumult.X_*.ipa", "Bilibili_*.ipa"])

        typealias Fixture = SubscriptionFixtureProtocol
        Fixture.finishParsing()
        Fixture.supportsBatch = true
        await store.refresh()
        Fixture.paths = []
        let batch = await store.save(configurations: configs)
        precondition(Fixture.paths == ["/api/entries/batch"])
        precondition(batch == store.snapshot!.entries.suffix(2).map(\.id))
        let priorCount = store.snapshot!.entries.count
        Fixture.finishParsing()
        Fixture.revision += 2
        let start = Date()
        await store.pollSubscriptions()
        precondition(Date().timeIntervalSince(start) >= 0.28 && Date().timeIntervalSince(start) < 2)
        precondition(Fixture.paths == ["/api/entries/batch", "/api/entries/status"])
        precondition(Fixture.polledIDs == batch && store.snapshot!.entries.count == priorCount)
        precondition(store.snapshot!.entries.suffix(2).map(\.id) == batch)
        precondition(store.snapshot!.entries.suffix(2).allSatisfy { $0.status == "ready" && $0.current != nil })
        await store.confirm(store.snapshot!.entries.last!)
        precondition(store.snapshot!.entries.last!.published)
        Fixture.loseBatch = true
        let restored = await store.save(configurations: configs)
        precondition(restored == store.snapshot!.entries.suffix(2).map(\.id) && store.errorMessage == nil)
        Fixture.finishParsing()
        Fixture.refreshRequired = true
        await store.pollSubscriptions()
        precondition(Fixture.paths.suffix(2) == ["/api/entries/status", "/api/catalog"])
        precondition(store.snapshot!.entries.allSatisfy { !$0.isWorking })

        print("CloudSourceSubscriptionRegression passed: batch creation, status polling, recovery, ordered IDs, independent confirmation, sequential revisions, partial retry, lost response, multi-app tagPrefix inference and refresh failure")
    }
}

import Foundation

@MainActor
enum SourceSynchronization {
    private struct Target: Sendable {
        let index: Int
        let name: String
        let endpoint: URL
        let token: String
        let identifier: String?
    }

    static func synchronizeManagedSources(_ sources: [AltSource]) async throws -> [String] {
        var visited: Set<URL> = []
        var targets: [Target] = []
        for source in sources {
            try Task.checkCancellation()
            guard let endpoint = CloudSourceEndpoint.managementURL(for: source.sourceURL),
                  let token = CloudSourceCredentials.read(for: endpoint),
                  visited.insert(endpoint).inserted else { continue }
            targets.append(Target(
                index: targets.count,
                name: source.name ?? .localized("Source"),
                endpoint: endpoint,
                token: token,
                identifier: source.identifier
            ))
        }
        guard !targets.isEmpty else { return [] }
        if targets.count == 1 {
            return try await synchronizeTarget(targets[0])
        }
        let grouped = try await withThrowingTaskGroup(of: (Int, [String]).self) { group in
            for target in targets {
                group.addTask {
                    let issues = try await synchronizeTarget(target)
                    return (target.index, issues)
                }
            }
            var ordered: [(Int, [String])] = []
            for try await result in group {
                ordered.append(result)
            }
            return ordered.sorted { $0.0 < $1.0 }
        }
        return grouped.flatMap(\.1)
    }

    private static func synchronizeTarget(_ target: Target) async throws -> [String] {
        do {
            let failures = try await CloudSourceStore().synchronizeAndWait(
                address: target.endpoint.absoluteString, token: target.token, expectedIdentifier: target.identifier
            )
            return failures.map { "\(target.name): \($0)" }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            return ["\(target.name): \(error.localizedDescription)"]
        }
    }
}

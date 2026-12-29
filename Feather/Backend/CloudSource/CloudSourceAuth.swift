import Foundation
import os

/// Centralized management-token injection and cross-host redirect protection
/// for private Cloudflare source feeds, downloads and protected icons.
enum CloudSourceAuth {
    enum ResourceKind: Sendable {
        case feed
        case download
        case icon
    }

    static let invalidAuthHeader = "X-SignOs-Auth"
    static let redirectDelegate = RedirectSafeSessionDelegate()

    private static let authInvalidHostsLock = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let protectedIconsLock = OSAllocatedUnfairLock(initialState: [String: Set<URL>]())
    private static let noStoreIconsLock = OSAllocatedUnfairLock(initialState: Set<URL>())
    private static let cacheCleanupLock = OSAllocatedUnfairLock<(@Sendable (URL, Set<URL>) -> Void)?>(initialState: nil)

    /// Return the normalized HTTPS origin (`https://host[:port]`) when `url` is a
    /// supported resource path that may carry a management Token.
    static func endpoint(for url: URL, kind: ResourceKind) -> URL? {
        guard url.scheme?.lowercased() == "https",
              url.host != nil,
              url.user == nil,
              url.password == nil else { return nil }
        switch kind {
        case .feed:
            return CloudSourceEndpoint.managementURL(for: url)
        case .download:
            let parts = url.pathComponents
            guard parts.count == 5, parts[0] == "/", parts[1] == "downloads",
                  !parts[2].isEmpty, Int64(parts[3]).map({ $0 > 0 }) == true,
                  !parts[4].isEmpty else { return nil }
            return origin(of: url)
        case .icon:
            let parts = url.pathComponents
            guard parts.count == 3, parts[0] == "/", parts[1] == "app-icons",
                  parts[2].hasSuffix(".png") else { return nil }
            let hash = parts[2].dropLast(4)
            guard hash.count == 64, hash.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
            return origin(of: url)
        }
    }

    private static func origin(of url: URL) -> URL? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = ""
        components?.query = nil
        components?.fragment = nil
        return components?.url
    }

    static func authorizationHeader(
        for url: URL,
        kind: ResourceKind,
        tokenLookup: (URL) -> String? = { CloudSourceCredentials.read(for: $0) }
    ) -> String? {
        guard let endpoint = endpoint(for: url, kind: kind),
              let raw = tokenLookup(endpoint) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        return "Bearer \(token)"
    }

    static func authorizedRequest(
        for url: URL,
        kind: ResourceKind,
        timeoutInterval: TimeInterval = 30,
        userAgent: String? = "SignOs-App/1",
        tokenLookup: (URL) -> String? = { CloudSourceCredentials.read(for: $0) }
    ) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let header = authorizationHeader(for: url, kind: kind, tokenLookup: tokenLookup) {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Strip `Authorization` whenever a redirect downgrades from HTTPS or leaves the original host/port.
    static func sanitizedRedirectRequest(from originalRequest: URLRequest?, to newRequest: URLRequest) -> URLRequest {
        guard originalRequest?.value(forHTTPHeaderField: "Authorization") != nil
                || newRequest.value(forHTTPHeaderField: "Authorization") != nil else {
            return newRequest
        }
        guard let originalURL = originalRequest?.url,
              let targetURL = newRequest.url,
              originalURL.scheme?.lowercased() == "https",
              targetURL.scheme?.lowercased() == "https",
              originalURL.host?.lowercased() == targetURL.host?.lowercased(),
              originalURL.port == targetURL.port else {
            var sanitized = newRequest
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            return sanitized
        }
        return newRequest
    }

    static func isInvalidAuthResponse(_ response: URLResponse?) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.value(forHTTPHeaderField: invalidAuthHeader)?.lowercased() == "invalid"
    }

    static func invalidAuthMessage(for sourceName: String?) -> String {
        let label = sourceName?.isEmpty == false ? sourceName! : "该软件源"
        return "\(label)：管理 Token 已失效，私有应用已隐藏，请在软件源设置中重新连接。"
    }

    static func markAuthInvalid(for url: URL) {
        guard let host = url.host?.lowercased() else { return }
        authInvalidHostsLock.withLock { _ = $0.insert(host) }
        if let origin = origin(of: url) { clearProtectedIcons(for: origin) }
    }

    static func clearAuthInvalid(for url: URL) {
        guard let host = url.host?.lowercased() else { return }
        authInvalidHostsLock.withLock { _ = $0.remove(host) }
    }

    static func isAuthInvalid(for url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return authInvalidHostsLock.withLock { $0.contains(host) }
    }

    // MARK: - Protected icon cache tracking

    static func registerIconCacheCleaner(_ cleaner: @escaping @Sendable (URL, Set<URL>) -> Void) {
        cacheCleanupLock.withLock { $0 = cleaner }
    }

    static func recordProtectedIcon(url: URL, noStore: Bool) {
        guard let host = url.host?.lowercased() else { return }
        if noStore {
            noStoreIconsLock.withLock { _ = $0.insert(url) }
            protectedIconsLock.withLock { _ = $0[host, default: []].insert(url) }
        } else {
            noStoreIconsLock.withLock { _ = $0.remove(url) }
        }
    }

    static func isNoStoreIcon(_ url: URL) -> Bool {
        noStoreIconsLock.withLock { $0.contains(url) }
    }

    static func clearProtectedIcons(for endpoint: URL) {
        guard let host = endpoint.host?.lowercased() else { return }
        let urls = protectedIconsLock.withLock { $0.removeValue(forKey: host) ?? [] }
        noStoreIconsLock.withLock { state in
            for url in urls { state.remove(url) }
        }
        let cleaner = cacheCleanupLock.withLock { $0 }
        cleaner?(endpoint, urls)
    }

    final class RedirectSafeSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            CloudSourceAuth.sanitizedRedirectRequest(from: task.originalRequest, to: request)
        }
    }
}

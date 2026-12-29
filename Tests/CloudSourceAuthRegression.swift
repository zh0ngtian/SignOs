import Foundation
import os

@main
struct CloudSourceAuthRegression {
    static func main() {
        let endpoint = URL(string: "https://source.example")!
        let lookup: (URL) -> String? = { candidate in
            candidate == endpoint ? "management-secret-token-1234567890" : nil
        }

        // Feed authorization only applies to HTTPS candidate feed paths with saved credentials.
        for path in ["/source.json", "/appstore", "/sources/yao.json"] {
            let url = URL(string: "https://source.example\(path)")!
            let request = CloudSourceAuth.authorizedRequest(for: url, kind: .feed, tokenLookup: lookup)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer management-secret-token-1234567890")
            precondition(request.cachePolicy == .reloadIgnoringLocalCacheData)
        }
        for rejected in [
            "http://source.example/source.json",
            "https://other.example/source.json",
            "https://source.example/other.json",
            "https://user:pass@source.example/source.json",
        ] {
            let url = URL(string: rejected)!
            let request = CloudSourceAuth.authorizedRequest(for: url, kind: .feed, tokenLookup: lookup)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil, "Must not attach Token to \(rejected)")
        }

        // Download authorization only applies to /downloads/<id>/<assetId>/<name> on HTTPS.
        let privateDownload = URL(string: "https://source.example/downloads/entry-1/42/App.ipa")!
        precondition(CloudSourceAuth.authorizationHeader(for: privateDownload, kind: .download, tokenLookup: lookup) == "Bearer management-secret-token-1234567890")
        for rejected in [
            "http://source.example/downloads/entry-1/42/App.ipa",
            "https://source.example/downloads/entry-1/0/App.ipa",
            "https://source.example/downloads/entry-1/notanumber/App.ipa",
            "https://github.com/owner/repo/releases/download/v1/App.ipa",
            "https://source.example/sources/yao.json",
        ] {
            let url = URL(string: rejected)!
            precondition(CloudSourceAuth.authorizationHeader(for: url, kind: .download, tokenLookup: lookup) == nil, "Must not authorize download \(rejected)")
        }

        // Protected icon authorization only applies to /app-icons/<64-hex>.png on HTTPS.
        let hash = String(repeating: "a", count: 64)
        let privateIcon = URL(string: "https://source.example/app-icons/\(hash).png")!
        precondition(CloudSourceAuth.authorizationHeader(for: privateIcon, kind: .icon, tokenLookup: lookup) == "Bearer management-secret-token-1234567890")
        for rejected in [
            "http://source.example/app-icons/\(hash).png",
            "https://source.example/app-icons/not-a-hash.png",
            "https://source.example/icon.png",
            "https://other.example/app-icons/\(hash).png",
        ] {
            let url = URL(string: rejected)!
            precondition(CloudSourceAuth.authorizationHeader(for: url, kind: .icon, tokenLookup: lookup) == nil, "Must not authorize icon \(rejected)")
        }

        // Redirect sanitization preserves same-origin HTTPS auth and strips auth on cross-host, port change or HTTP downgrade.
        let original = CloudSourceAuth.authorizedRequest(for: privateDownload, kind: .download, tokenLookup: lookup)
        let sameOrigin = CloudSourceAuth.sanitizedRedirectRequest(from: original, to: URLRequest(url: URL(string: "https://SOURCE.EXAMPLE/downloads/entry-1/42/App.ipa?v=2")!))
        var sameOriginWithHeader = URLRequest(url: URL(string: "https://SOURCE.EXAMPLE/downloads/entry-1/42/App.ipa?v=2")!)
        sameOriginWithHeader.setValue("Bearer management-secret-token-1234567890", forHTTPHeaderField: "Authorization")
        precondition(CloudSourceAuth.sanitizedRedirectRequest(from: original, to: sameOriginWithHeader).value(forHTTPHeaderField: "Authorization") == "Bearer management-secret-token-1234567890")
        precondition(sameOrigin.url?.host == "SOURCE.EXAMPLE")

        for unsafeTarget in [
            "https://objects.githubusercontent.com/signed-file",
            "http://source.example/downloads/entry-1/42/App.ipa",
            "https://source.example:8443/downloads/entry-1/42/App.ipa",
        ] {
            var next = URLRequest(url: URL(string: unsafeTarget)!)
            next.setValue("Bearer management-secret-token-1234567890", forHTTPHeaderField: "Authorization")
            let sanitized = CloudSourceAuth.sanitizedRedirectRequest(from: original, to: next)
            precondition(sanitized.value(forHTTPHeaderField: "Authorization") == nil, "Must strip Token when redirecting to \(unsafeTarget)")
        }

        // Invalid-auth response detection and protected icon cache tracking/cleanup.
        let invalidResponse = HTTPURLResponse(url: URL(string: "https://source.example/source.json")!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["X-SignOs-Auth": "invalid"])!
        precondition(CloudSourceAuth.isInvalidAuthResponse(invalidResponse))
        let cleaned = OSAllocatedUnfairLock(initialState: Set<URL>())
        CloudSourceAuth.registerIconCacheCleaner { _, urls in cleaned.withLock { $0 = urls } }
        CloudSourceAuth.recordProtectedIcon(url: privateIcon, noStore: true)
        precondition(CloudSourceAuth.isNoStoreIcon(privateIcon))
        CloudSourceAuth.markAuthInvalid(for: URL(string: "https://source.example/source.json")!)
        precondition(CloudSourceAuth.isAuthInvalid(for: URL(string: "https://source.example/sources/yao.json")!))
        precondition(cleaned.withLock { $0 } == [privateIcon], "Marking auth invalid must clear tracked private icons")
        precondition(!CloudSourceAuth.isNoStoreIcon(privateIcon))
        CloudSourceAuth.clearAuthInvalid(for: endpoint)
        precondition(!CloudSourceAuth.isAuthInvalid(for: endpoint))

        print("CloudSourceAuthRegression passed: feed/download/icon allowlists, cross-host/HTTP redirect stripping, invalid-auth tracking and private icon cache cleanup")
    }
}

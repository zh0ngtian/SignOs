import Foundation
import Nuke

/// Wraps Nuke's `DataLoader` to inject management Tokens for same-origin HTTPS
/// protected app icons (`/app-icons/<sha256>.png`) without leaking credentials
/// across redirects, and tracks `Cache-Control: no-store` responses so private
/// icons are never persisted to disk cache.
final class CloudSourceImageDataLoader: NSObject, DataLoading, @unchecked Sendable {
    private let base: DataLoader
    private let session: URLSession

    init(base: DataLoader) {
        self.base = base
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration, delegate: CloudSourceAuth.redirectDelegate, delegateQueue: nil)
        super.init()
    }

    func loadData(
        with request: URLRequest,
        didReceiveData: @escaping (Data, URLResponse) -> Void,
        completion: @escaping (Error?) -> Void
    ) -> any Cancellable {
        guard let url = request.url,
              CloudSourceAuth.endpoint(for: url, kind: .icon) != nil,
              let header = CloudSourceAuth.authorizationHeader(for: url, kind: .icon) else {
            return base.loadData(with: request, didReceiveData: didReceiveData, completion: completion)
        }

        var authorized = request
        authorized.cachePolicy = .reloadIgnoringLocalCacheData
        authorized.setValue(header, forHTTPHeaderField: "Authorization")

        let task = session.dataTask(with: authorized) { data, response, error in
            if let error {
                completion(error)
                return
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let data else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                completion(NSError(domain: "CloudSourceIcon", code: code, userInfo: [NSLocalizedDescriptionKey: "图标不可访问（HTTP \(code)）"]))
                return
            }
            let cacheControl = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
            let isNoStore = cacheControl.contains("no-store")
            CloudSourceAuth.recordProtectedIcon(url: url, noStore: isNoStore)
            didReceiveData(data, http)
            completion(nil)
        }
        task.resume()
        return TaskCancellable(task: task)
    }

    private final class TaskCancellable: Cancellable, @unchecked Sendable {
        private let task: URLSessionTask
        init(task: URLSessionTask) { self.task = task }
        func cancel() { task.cancel() }
    }
}

/// Prevents `Cache-Control: no-store` private app icons from being written to
/// Nuke's persistent disk cache while keeping public icon caching intact.
final class CloudSourceImagePipelineDelegate: ImagePipelineDelegate, @unchecked Sendable {
    func dataCache(for request: ImageRequest, pipeline: ImagePipeline) -> (any DataCaching)? {
        if let url = request.url, CloudSourceAuth.isNoStoreIcon(url) {
            return nil
        }
        return pipeline.configuration.dataCache
    }

    func willCache(
        data: Data,
        image: ImageContainer?,
        for request: ImageRequest,
        pipeline: ImagePipeline,
        completion: @escaping (Data?) -> Void
    ) {
        if let url = request.url, CloudSourceAuth.isNoStoreIcon(url) {
            completion(nil)
            return
        }
        completion(data)
    }
}

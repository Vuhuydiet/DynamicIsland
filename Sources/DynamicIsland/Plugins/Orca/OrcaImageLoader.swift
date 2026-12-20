import Foundation
import ImageIO

/// Each open thread has its own queue and compressed-byte cache. No path or
/// cache entry can be shared between two machines with the same filenames.
actor OrcaImageLoader {
    typealias Reader = @Sendable (String) async throws -> Data
    private let hostRead: Reader
    private let cache = NSCache<NSString, NSData>()
    private var previous: Task<Void, Never>?

    init(hostRead: @escaping Reader) {
        self.hostRead = hostRead
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 16
    }

    func image(_ source: OrcaChatImage.Source, pixels: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let preceding = previous
        let task = Task {
            await preceding?.value
            try Task.checkCancellation()
            return try await self.load(source, pixels: pixels)
        }
        previous = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func load(_ source: OrcaChatImage.Source, pixels: Int) async throws -> CGImage {
        let key: NSString
        let fetch: () async throws -> Data
        switch source {
        case .embedded(let encoded):
            guard let data = Data(base64Encoded: encoded) else { throw OrcaClient.Failure.invalidResponse }
            return try Self.decode(data, pixels: pixels)
        case .host(let path):
            key = "host:\(path)" as NSString
            fetch = { try await self.hostRead(path) }
        case .web(let url):
            key = "web:\(url.absoluteString)" as NSString
            fetch = { try await Self.download(url) }
        }
        if let saved = cache.object(forKey: key) { return try Self.decode(saved as Data, pixels: pixels) }
        let bytes = try await fetch()
        try Task.checkCancellation()
        let image = try Self.decode(bytes, pixels: pixels)
        cache.setObject(bytes as NSData, forKey: key, cost: bytes.count)
        return image
    }

    // Called only after the user chooses the displayed host. Don't forward
    // credentials or follow a redirect to another site.
    private final class SameHost: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let original = task.originalRequest?.url
            let redirect = request.url
            let allowed = original?.host == redirect?.host && original?.scheme == redirect?.scheme
                && original?.port == redirect?.port && redirect?.user == nil && redirect?.password == nil
            completionHandler(allowed ? request : nil)
        }
    }

    private static func download(_ url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: SameHost(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= OrcaChatImage.maxBytes else { throw OrcaClient.Failure.invalidResponse }
        var data = Data()
        for try await byte in stream {
            guard data.count < OrcaChatImage.maxBytes else { throw OrcaClient.Failure.invalidResponse }
            data.append(byte)
        }
        return data
    }

    static func decode(_ data: Data, pixels: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard data.count <= OrcaChatImage.maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw OrcaClient.Failure.invalidResponse }
        return image
    }
}

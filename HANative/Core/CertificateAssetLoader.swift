import AVFoundation
import UniformTypeIdentifiers

/// AVFoundation does its own networking and never presents the client certificate (no challenge reaches the app –
/// the server just drops the connection), so with one set, camera streams and clips are fetched through the HA session
/// instead. Two undocumented asset options (WebKit's media player sets them; so does HA's own app) make AVFoundation
/// hand every request – playlists *and* media segments – to the resource loader; without them only the playlist would.
/// The asset doesn't retain its loader: whoever plays it keeps the loader alive.
final class CertificateAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let customLoading: [String: Any] = [
        "AVURLAssetUseClientURLLoadingExclusively": true,
        "AVURLAssetRequiresCustomURLLoadingKey": true,
    ]

    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]

    /// The plain asset (no loader) without a certificate or for a local file.
    static func asset(_ url: URL) -> (AVURLAsset, CertificateAssetLoader?) {
        guard ClientCertificate.isSet, !url.isFileURL else { return (AVURLAsset(url: url), nil) }
        let asset = AVURLAsset(url: url, options: customLoading)
        let loader = CertificateAssetLoader()
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "homatic.asset-loader"))
        return (asset, loader)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        var req = loadingRequest.request
        if req.value(forHTTPHeaderField: "Range") == nil, let d = loadingRequest.dataRequest,
           !(d.requestedOffset == 0 && d.requestsAllDataToEndOfResource) {
            let end = d.requestsAllDataToEndOfResource ? "" : "\(d.requestedOffset + Int64(d.requestedLength) - 1)"
            req.setValue("bytes=\(d.requestedOffset)-\(end)", forHTTPHeaderField: "Range")
        }
        let key = ObjectIdentifier(loadingRequest)
        let task = URLSession.haShared.dataTask(with: req) { [weak self] data, response, error in
            self?.lock.withLock { _ = self?.tasks.removeValue(forKey: key) }
            guard !loadingRequest.isCancelled else { return }
            if let error { loadingRequest.finishLoading(with: error); return }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                loadingRequest.finishLoading(with: URLError(.badServerResponse))
                return
            }
            if let info = loadingRequest.contentInformationRequest { Self.describe(http, into: info) }
            if let data { loadingRequest.dataRequest?.respond(with: data) }
            loadingRequest.finishLoading()
        }
        lock.withLock { tasks[key] = task }
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.withLock { tasks.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.cancel()
    }

    /// Type, full length (from `Content-Range` on a 206) and whether ranges work – a clip (mp4) needs these to play.
    private static func describe(_ http: HTTPURLResponse, into info: AVAssetResourceLoadingContentInformationRequest) {
        if let mime = http.mimeType, let type = UTType(mimeType: mime) { info.contentType = type.identifier }
        let range = http.value(forHTTPHeaderField: "Content-Range")
        if let total = range?.split(separator: "/").last.flatMap({ Int64($0) }) {
            info.contentLength = total
        } else if http.expectedContentLength >= 0 {
            info.contentLength = http.expectedContentLength
        }
        info.isByteRangeAccessSupported = http.statusCode == 206
            || http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes"
    }
}

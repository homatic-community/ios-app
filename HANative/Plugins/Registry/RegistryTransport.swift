import Foundation

/// Where the registry files come from. Paths are relative to the channel root ("index.json", "plugins/…").
protocol RegistryTransport: Sendable {
    func fetch(_ path: String, maxBytes: Int) async throws -> Data
}

/// The public registry over HTTPS. Privacy: plain GETs of fixed paths – no query, cookies, identifiers, or card
/// types (matching happens on the device).
struct HTTPRegistryTransport: RegistryTransport {
    let base: URL

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["Accept": "application/json, application/gzip"]
        return URLSession(configuration: c)
    }()

    func fetch(_ path: String, maxBytes: Int) async throws -> Data {
        guard path.range(of: "^[a-z0-9._/-]+$", options: .regularExpression) != nil, !path.contains("..") else { throw RegistryError.malformed }
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL, url.host == base.host, url.scheme == "https" else {
            throw RegistryError.malformed
        }
        let (bytes, resp) = try await Self.session.bytes(from: url)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw RegistryError.unreachable }
        if http.expectedContentLength > Int64(maxBytes) { throw RegistryError.tooLarge }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > maxBytes { throw RegistryError.tooLarge }
        }
        return data
    }
}

#if DEBUG
/// A registry directory on disk (the signed test vectors in `fixtures/plugins/`): stories and tests never hit the network.
/// The directory is read on every fetch, so a test can swap scenarios (`MockBackend.pluginRegistry`) mid-run.
struct DirectoryRegistryTransport: RegistryTransport {
    let directory: @MainActor @Sendable () -> URL?

    func fetch(_ path: String, maxBytes: Int) async throws -> Data {
        guard !path.contains("..") else { throw RegistryError.malformed }
        guard let dir = await directory(),
              let d = try? Data(contentsOf: dir.appendingPathComponent(path)) else { throw RegistryError.unreachable }
        if d.count > maxBytes { throw RegistryError.tooLarge }
        return d
    }
}
#endif

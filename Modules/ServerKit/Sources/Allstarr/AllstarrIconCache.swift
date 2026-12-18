import AllstarrAPI
import CryptoKit
import Foundation
import HTTPTypes
import OpenAPIRuntime

actor AllstarrIconCache {
    static let maximumBytes = 8 * 1024 * 1024

    struct Entry: Codable, Sendable {
        let data: Data
        let etag: String?
        let contentType: String
    }

    private let directory: URL?
    private let scope: String

    init(connection: JellyfinConnection, directory: URL?) {
        self.directory =
            directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("AllstarrIcons", isDirectory: true)
        scope = connection.baseURL.absoluteString + "\n" + connection.userId
    }

    func entry(for path: String) -> Entry? {
        guard let url = fileURL(path), let data = try? Data(contentsOf: url),
            let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
            entry.data.count <= Self.maximumBytes
        else { return nil }
        return entry
    }

    func store(_ entry: Entry, for path: String) {
        guard let directory, let url = fileURL(path), entry.data.count <= Self.maximumBytes else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try PropertyListEncoder().encode(entry).write(to: url, options: .atomic)
        } catch {
            // A full or unavailable cache must not prevent displaying a downloaded icon.
        }
    }

    func remove(_ path: String) {
        guard let url = fileURL(path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func fileURL(_ path: String) -> URL? {
        let digest = SHA256.hash(data: Data((scope + "\n" + path).utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent(name + ".plist")
    }
}

struct AllstarrIconMiddleware: ClientMiddleware {
    let cache: AllstarrIconCache

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard operationID == Operations.GetProviderIcon.id, let path = request.path else {
            return try await next(request, body, baseURL)
        }
        let entry = await cache.entry(for: path)
        var request = request
        request.headerFields[.ifNoneMatch] = entry?.etag
        let (response, responseBody) = try await next(request, body, baseURL)
        if response.status.code == 304, let entry {
            var cachedResponse = HTTPResponse(status: .ok)
            cachedResponse.headerFields[.contentType] = entry.contentType
            cachedResponse.headerFields[.eTag] = entry.etag
            return (cachedResponse, HTTPBody(entry.data))
        }
        if response.status.code == 404 { await cache.remove(path) }
        guard response.status.code == 200, let responseBody else { return (response, responseBody) }
        let data = try await Data(collecting: responseBody, upTo: AllstarrIconCache.maximumBytes)
        let contentType = response.headerFields[.contentType] ?? "application/octet-stream"
        if contentType.hasPrefix("image/") {
            await cache.store(
                .init(data: data, etag: response.headerFields[.eTag], contentType: contentType), for: path)
        }
        return (response, HTTPBody(data))
    }
}

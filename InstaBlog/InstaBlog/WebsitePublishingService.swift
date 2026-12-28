import Foundation

nonisolated struct WebsitePublishResult: Decodable, Sendable {
    let added: Int
    let updated: Int
    let unchanged: Int

    var message: String {
        "\(added) added, \(updated) updated, \(unchanged) unchanged."
    }
}

nonisolated struct WebsitePublishingService: Sendable {
    typealias SendRequest = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let configuration: WebsitePublishingConfiguration
    private let send: SendRequest

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: WebsiteRedirectPolicy(), delegateQueue: nil)
    }()

    init(configuration: WebsitePublishingConfiguration, send: SendRequest? = nil) {
        self.configuration = configuration
        self.send = send ?? { request in try await Self.session.data(for: request) }
    }

    private struct Manifest: Decodable {
        let revision: String?
        let title: String?
        let entries: [String: String]
    }

    private struct Upload: Encodable, Sendable {
        let expectedRevision: String?
        let title: String
        let entries: [WebsiteEntryUpload]

        enum CodingKeys: String, CodingKey { case expectedRevision, title, entries }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            // Null distinguishes an empty server from an incomplete request.
            try values.encode(expectedRevision, forKey: .expectedRevision)
            try values.encode(title, forKey: .title)
            try values.encode(entries, forKey: .entries)
        }
    }

    func websiteURL(for blogID: UUID) -> URL {
        configuration.serverURL.appending(path: "blogs/\(blogID.uuidString.lowercased())/")
    }

    func publish(
        _ selection: WebsitePublicationSelection,
        mapImage: @Sendable ([PostMapPin]) async throws -> Data = { pins in
            try await PostMapSnapshotter().imageData(for: pins)
        }
    ) async throws -> WebsitePublishResult {
        let snapshots = try await JournalMutationRunner.run {
            try WebsitePostRenderer.snapshots(days: selection.days)
        }
        let path = "api/blogs/\(selection.blogID.uuidString.lowercased())"
        let manifest: Manifest = try await request(path: path + "/manifest")
        let changed = snapshots.filter { manifest.entries[$0.id] != $0.fingerprint }
        let skipped = snapshots.count - changed.count
        if changed.isEmpty, manifest.title == selection.title {
            return WebsitePublishResult(added: 0, updated: 0, unchanged: skipped)
        }
        var entries: [WebsiteEntryUpload] = []
        for snapshot in changed {
            try Task.checkCancellation()
            let map = snapshot.item.showMap ? try await mapImage(snapshot.pins) : nil
            entries.append(try await JournalMutationRunner.run {
                try WebsitePostRenderer.render(snapshot, mapImage: map)
            })
        }
        let upload = Upload(expectedRevision: manifest.revision, title: selection.title, entries: entries)
        let body = try await JournalMutationRunner.run { try JSONEncoder().encode(upload) }
        guard body.count <= 64 * 1_024 * 1_024 else {
            throw WebsitePublishingError.message("This post is too large. Select a smaller date range and try again.")
        }
        let result: WebsitePublishResult = try await request(path: path + "/publish", body: body)
        return WebsitePublishResult(added: result.added, updated: result.updated, unchanged: result.unchanged + skipped)
    }

    private func request<Response: Decodable>(path: String, body: Data? = nil) async throws -> Response {
        var request = URLRequest(url: configuration.serverURL.appending(path: path))
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("Bearer \(configuration.publishingKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await send(request)
        guard let response = response as? HTTPURLResponse else {
            throw WebsitePublishingError.message("The website server returned an invalid response.")
        }
        guard response.statusCode == 200 else {
            switch response.statusCode {
            case 401:
                throw WebsitePublishingError.message("The publishing key was not accepted. Check the key in Settings → Configure website.")
            case 409:
                throw WebsitePublishingError.message("Another device changed the website. Tap Post again to refresh and retry.")
            case 413:
                throw WebsitePublishingError.message("This post is too large. Select a smaller date range and try again.")
            default:
                throw WebsitePublishingError.message("The website server could not publish this post (HTTP \(response.statusCode)). Retry to check which entries were saved.")
            }
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}

private nonisolated final class WebsiteRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Publishing credentials must only go to the configured server.
        completionHandler(nil)
    }
}

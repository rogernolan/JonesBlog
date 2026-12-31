import Foundation

nonisolated struct WebsitePublishResult: Decodable, Sendable {
    let added: Int
    let updated: Int
    let unchanged: Int
}

nonisolated enum WebsiteHeaderChange: Encodable, Sendable {
    case gradient
    case photo(Data)

    var filename: String? {
        guard case .photo(let data) = self else { return nil }
        return WebsitePostRenderer.hash(data) + ".jpg"
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .gradient: try value.encodeNil()
        case .photo(let data): try value.encode(data)
        }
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
        let headerImage: String?
        let supportsHeaderChanges: Bool
        let contactEmail: String?
        let missingCountries: [String]?
        let entryPublishing: Bool
        let entryTrips: [String: WebsiteTripLink]?
        let entryDays: [String: String]

        private enum CodingKeys: String, CodingKey { case revision, title, entries, headerImage, contactEmail, missingCountries, entryPublishing, entryTrips, entryDays }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            revision = try values.decodeIfPresent(String.self, forKey: .revision)
            title = try values.decodeIfPresent(String.self, forKey: .title)
            entries = try values.decode([String: String].self, forKey: .entries)
            headerImage = try values.decodeIfPresent(String.self, forKey: .headerImage)
            supportsHeaderChanges = values.contains(.headerImage)
            contactEmail = try values.decodeIfPresent(String.self, forKey: .contactEmail)
            missingCountries = try values.decodeIfPresent([String].self, forKey: .missingCountries)
            entryPublishing = try values.decodeIfPresent(Bool.self, forKey: .entryPublishing) ?? false
            entryTrips = try values.decodeIfPresent([String: WebsiteTripLink].self, forKey: .entryTrips)
            entryDays = try values.decodeIfPresent([String: String].self, forKey: .entryDays) ?? [:]
        }
    }

    private struct Upload: Encodable, Sendable {
        let expectedRevision: String?
        let title: String
        var entries: [WebsiteEntryUpload]
        let headerImage: WebsiteHeaderChange?
        var countries: [String: String]? = nil
        var contactEmail: String? = nil
        var entryTrips: [String: WebsiteTripLink?] = [:]

        enum CodingKeys: String, CodingKey { case expectedRevision, title, entries, headerImage, contactEmail, countries, entryTrips }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            // Null distinguishes an empty server from an incomplete request.
            try values.encode(expectedRevision, forKey: .expectedRevision)
            try values.encode(title, forKey: .title)
            try values.encode(entries, forKey: .entries)
            try values.encodeIfPresent(headerImage, forKey: .headerImage)
            try values.encodeIfPresent(countries, forKey: .countries)
            try values.encodeIfPresent(contactEmail, forKey: .contactEmail)
            if !entryTrips.isEmpty { try values.encode(entryTrips, forKey: .entryTrips) }
        }
    }

    func refreshPublishedMetadata(for blogID: UUID, store: WebsiteSettingsStore) async throws {
        let path = "api/blogs/\(blogID.uuidString.lowercased())"
        let manifest: Manifest = try await request(path: path + "/manifest")
        guard let title = manifest.title else { return }
        var upload = Upload(expectedRevision: manifest.revision, title: title, entries: [], headerImage: nil)
        if let known = manifest.entryTrips {
            upload.entryTrips = try await store.tripUpdates(for: blogID, publishedIDs: Set(manifest.entries.keys),
                                                           publishedDays: manifest.entryDays, known: known)
        }
        if let missing = manifest.missingCountries, !missing.isEmpty {
            let countries = try await store.countries(for: blogID, publishedIDs: Set(missing))
            if !countries.isEmpty { upload.countries = countries }
        }
        guard upload.countries != nil || !upload.entryTrips.isEmpty else { return }
        let _: WebsitePublishResult = try await request(path: path + "/publish", body: JSONEncoder().encode(upload))
    }

    func updateAppearance(for blogID: UUID, title: String?, fallbackTitle: String, header: WebsiteHeaderChange?,
                          contactEmail: String? = nil) async throws {
        let path = "api/blogs/\(blogID.uuidString.lowercased())"
        let manifest: Manifest = try await request(path: path + "/manifest")
        let nextTitle = title ?? manifest.title ?? fallbackTitle
        if header != nil, !manifest.supportsHeaderChanges {
            throw WebsitePublishingError.message("Update the web server to change the header image.")
        }
        let changedHeader = header.flatMap { $0.filename == manifest.headerImage ? nil : $0 }
        if contactEmail != nil, manifest.contactEmail == nil {
            throw WebsitePublishingError.message("Update the web server to change the contact email.")
        }
        let changedContact = contactEmail == manifest.contactEmail ? nil : contactEmail
        guard nextTitle != manifest.title || changedHeader != nil || changedContact != nil else { return }
        let upload = Upload(expectedRevision: manifest.revision, title: nextTitle, entries: [],
                            headerImage: changedHeader, contactEmail: changedContact)
        let body = try await JournalMutationRunner.run { try JSONEncoder().encode(upload) }
        let _: WebsitePublishResult = try await request(path: path + "/publish", body: body)
    }

    static func publishedHeader(for blogID: UUID, serverURL: URL, send: SendRequest = { try await session.data(for: $0) }) async throws -> Data? {
        let blogURL = serverURL.appending(path: "blogs/\(blogID.uuidString.lowercased())/")
        let (page, pageResponse) = try await send(URLRequest(url: blogURL))
        let status = (pageResponse as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }
        guard status == 200 else {
            throw WebsitePublishingError.message("The published blog page could not be read.")
        }
        // Read only the image in the publisher's header, never a journal entry photo.
        let markup = String(decoding: page, as: UTF8.self)
        guard let header = markup.range(of: #"<header\b[^>]*>[\s\S]*?</header>"#, options: .regularExpression),
              let source = markup[header].firstMatch(of: /<img src="assets\/([0-9a-f]{64}\.jpg)"/) else { return nil }
        let filename = String(source.1)
        let url = blogURL.appending(path: "assets/\(filename)")
        let (data, response) = try await send(URLRequest(url: url))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 4 * 1_024 * 1_024, WebsitePostRenderer.hash(data) + ".jpg" == filename else {
            throw WebsitePublishingError.message("The published header image could not be downloaded.")
        }
        return data
    }

    enum EntryAction: String { case publish, edit, withdraw, check }

    func changeEntry(_ action: EntryAction, id: UUID, blogID: UUID, settings: WebsiteSettingsDraft,
                     item: BlogItemDisplay?, store: WebsiteSettingsStore? = nil) async throws -> Bool {
        let path = "api/blogs/\(blogID.uuidString.lowercased())"
        let key = id.uuidString.lowercased()
        let manifest: Manifest = try await request(path: path + "/manifest")
        guard manifest.entryPublishing else {
            throw WebsitePublishingError.message("Update the web server to enable per-entry publishing.")
        }
        if action == .check { return manifest.entries[key] != nil }
        if action != .publish, manifest.entries[key] == nil { return false }
        var upload = Upload(expectedRevision: manifest.revision, title: manifest.title ?? settings.title,
                            entries: [], headerImage: manifest.revision == nil ? settings.header : nil)
        if action != .withdraw {
            if manifest.revision == nil, manifest.contactEmail != nil {
                upload.contactEmail = settings.contactEmail
            }
            guard let item, item.id == id else { throw WebsitePublishingError.message("The journal entry is unavailable.") }
            let day = DayPostDisplay(date: item.date, localDay: "", route: [], blogItems: [item])
            let snapshot = try await JournalMutationRunner.run { try WebsitePostRenderer.snapshots(days: [day])[0] }
            if let store, let known = manifest.entryTrips {
                upload.entryTrips = try await store.tripUpdates(for: blogID, publishedIDs: [key],
                                                               publishedDays: [key: snapshot.localDay], known: known)
            }
            if manifest.entries[key] == snapshot.fingerprint, upload.entryTrips.isEmpty { return true }
            let map = item.showMap ? try await PostMapSnapshotter().imageData(for: snapshot.pins) : nil
            var entry = try await JournalMutationRunner.run { try WebsitePostRenderer.render(snapshot, mapImage: map) }
            if entry.country.isEmpty {
                entry.country = await WebsiteSettingsStore.country(latitude: item.latitude, longitude: item.longitude) ?? ""
            }
            upload.entries = [entry]
        }
        let body = try await JournalMutationRunner.run { [upload] in try JSONEncoder().encode(upload) }
        let _: WebsitePublishResult = try await request(path: path + "/entries/\(key)/\(action.rawValue)", body: body)
        return action != .withdraw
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
                throw WebsitePublishingError.message("Check the publishing key in Settings → Configure web server.")
            case 409:
                throw WebsitePublishingError.message("Another device changed the website. Please retry.")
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

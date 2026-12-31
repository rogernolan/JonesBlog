import Foundation
import SQLiteData
import Testing
import UIKit
@testable import InstaBlog

@Suite("Website publishing")
struct WebsitePublishingTests {
    @Test func contactEmailIsValidatedAndOnlyEditedSettingsAreReplaced() async throws {
        let db = try AppDatabase.makeInMemory()
        let id = try BlogBootstrapService(database: db).bootstrap().blog.id
        let store = WebsiteSettingsStore(database: db, loadLegacy: { nil })
        func save(_ contact: String?) async throws {
            try await store.save(WebsiteSettingsDraft(contactEmail: contact), for: id, addressEdited: false, keyEdited: false)
        }
        #expect(try await store.load(for: id).contactEmail == nil)
        try await save(" jane+blog@example.com , rog@example.org ")
        try await save(nil)
        for invalid in ["jane@example.com, broken", "jane@example.com,", "jane@example.com\nBcc:rog@example.org"] {
            await #expect(throws: WebsitePublishingError.self) { try await save(invalid) }
        }
        #expect(try await store.load(for: id).contactEmail == "jane+blog@example.com, rog@example.org")
        try await save(" ")
        #expect(try await store.load(for: id).contactEmail == "")
    }

    @Test func websiteContactUpdatesIncludeOnlyChangedRecipients() async throws {
        let transport = PublishingTestTransport(contactEmail: "jane@example.com")
        let publisher = try service(transport)
        let id = UUID()
        func save(_ address: String?) async throws {
            try await publisher.updateAppearance(for: id, title: nil, fallbackTitle: "Blog", header: nil, contactEmail: address)
        }
        try await save(nil)
        try await save("jane@example.com")
        #expect(await transport.requests.allSatisfy { $0.httpMethod == "GET" })
        let unavailable = PublishingTestTransport(publishStatus: 503, contactEmail: "jane@example.com")
        await #expect(throws: WebsitePublishingError.self) {
            try await service(unavailable).updateAppearance(
                for: id, title: nil, fallbackTitle: "Blog", header: nil, contactEmail: "other@example.com"
            )
        }
        try await save("other@example.com")
        #expect(try uploadJSON(await unavailable.requests)["contactEmail"] as? String == "other@example.com")
        #expect(try uploadJSON(await transport.requests)["contactEmail"] as? String == "other@example.com")
        try await save("")
        #expect(try uploadJSON(await transport.requests)["contactEmail"] as? String == "")
        await #expect(throws: WebsitePublishingError.self) {
            try await service(PublishingTestTransport()).updateAppearance(
                for: id, title: nil, fallbackTitle: "Blog", header: nil, contactEmail: "other@example.com"
            )
        }
    }

    @Test func sidebarTripsUsePublishedIDsAndJournalLocalDays() async throws {
        let database = try AppDatabase.makeInMemory()
        let workspace = try BlogBootstrapService(database: database).bootstrap()
        let blogID = workspace.blog.id
        let journal = JournalService(database: database, blogID: blogID, bloggerID: workspace.blogger.id)
        let tripID = try journal.createTrip(title: "Coast", description: "", startLocalDay: "2026-04-29", endLocalDay: "2026-06-09")
        func post(_ timestamp: String, zone: String) throws -> String {
            let date = try #require(ISO8601DateFormatter().date(from: timestamp))
            return try journal.createBlogItem(blogText: "Post", date: date, timeZoneIdentifier: zone).uuidString.lowercased()
        }
        let first = try post("2026-04-28T23:30:00Z", zone: "Europe/London")
        let last = try post("2026-06-10T01:00:00Z", zone: "America/New_York")
        let outside = try post("2026-06-10T01:00:00Z", zone: "UTC")
        let privateID = try post("2026-05-01T12:00:00Z", zone: "UTC")
        let link = WebsiteTripLink(id: tripID.uuidString.lowercased(), title: "Coast")
        let store = WebsiteSettingsStore(database: database)
        let updates = try await store.tripUpdates(for: blogID, publishedIDs: [first, last, outside],
                                                 publishedDays: [:], known: [outside: link])
        #expect(updates[first] == .some(link))
        #expect(updates[last] == .some(link))
        #expect(updates[outside] == .some(nil))
        #expect(!updates.keys.contains(privateID))
        let savedDay = try await store.tripUpdates(for: blogID, publishedIDs: [first],
                                                  publishedDays: [first: "2026-04-28"], known: [first: link])
        #expect(savedDay[first] == .some(nil))

        var display = item(id: try #require(UUID(uuidString: first)))
        display.date = try #require(ISO8601DateFormatter().date(from: "2026-04-28T23:30:00Z"))
        let receiver = PublishingTestTransport(supportsHeaderChanges: true)
        let published = try await service(receiver).changeEntry(
            .publish, id: display.id, blogID: blogID, settings: WebsiteSettingsDraft(), item: display, store: store
        )
        #expect(published)
        let body = try uploadJSON(await receiver.requests)
        let links = try #require(body["entryTrips"] as? [String: [String: String]])
        #expect(links == [first: ["id": link.id, "title": link.title]])
        #expect((body["entries"] as? [[String: Any]])?.first?["localDay"] as? String == "2026-04-29")
    }

    @Test func countryCorrectionChangesPublication() throws {
        var post = item()
        let unknown = try snapshot(post)
        #expect(try WebsitePostRenderer.render(unknown).country.isEmpty)
        post.countryCode = "gb"
        let corrected = try snapshot(post)
        #expect(corrected.fingerprint != unknown.fingerprint)
        #expect(try WebsitePostRenderer.render(corrected).country == "United Kingdom")
        #expect(WebsitePostRenderer.country(code: nil, location: "Cardiff, Wales") == "United Kingdom")
        #expect(WebsitePostRenderer.country(code: nil, location: "Paris, France") == "France")
        #expect(WebsitePostRenderer.country(code: nil, location: "Paris") == nil)
    }
    @Test func fingerprintIgnoresPhonePathsAndSyncStatusButDetectsPhotoAndCaptionChanges() throws {
        let firstPath = try imagePath(color: .red)
        let secondPath = firstPath + "-copy.png"
        try FileManager.default.copyItem(atPath: firstPath, toPath: secondPath)
        defer {
            try? FileManager.default.removeItem(atPath: firstPath)
            try? FileManager.default.removeItem(atPath: secondPath)
        }
        var post = item()
        post.photos = [PhotoItemDisplay(date: post.date, caption: "Coast", localImagePath: firstPath)]
        let initial = try snapshot(post).fingerprint
        post.photos[0].localImagePath = secondPath
        post.syncStatus = .pending
        #expect(try snapshot(post).fingerprint == initial)
        post.photos[0].caption = "Harbour"
        #expect(try snapshot(post).fingerprint != initial)
        post.photos[0].caption = "Coast"
        try imageData(color: .blue).write(to: URL(fileURLWithPath: secondPath))
        #expect(try snapshot(post).fingerprint != initial)
    }

    @Test func fingerprintIncludesVisibleMetadataPhotoOrderAndOtherEntriesMapLocations() throws {
        var post = item()
        let original = try snapshot(post).fingerprint
        post.author = "Rog"
        #expect(try snapshot(post).fingerprint != original)
        post = item()
        post.blogText += "!"
        #expect(try snapshot(post).fingerprint != original)
        let firstPath = try imagePath(color: .red)
        let secondPath = try imagePath(color: .blue)
        defer {
            try? FileManager.default.removeItem(atPath: firstPath)
            try? FileManager.default.removeItem(atPath: secondPath)
        }
        post.photos = [PhotoItemDisplay(date: post.date, localImagePath: firstPath),
                       PhotoItemDisplay(date: post.date, localImagePath: secondPath)]
        let ordered = try snapshot(post).fingerprint
        post.photos.reverse()
        #expect(try snapshot(post).fingerprint != ordered)
        post.photos = []
        post.showMap = true
        var other = item(id: UUID())
        other.latitude = 51
        other.longitude = -1
        let mapped = try WebsitePostRenderer.snapshots(days: [day([post, other])])[0].fingerprint
        other.latitude = 52
        #expect(try WebsitePostRenderer.snapshots(days: [day([post, other])])[0].fingerprint != mapped)
    }

    @Test func rendersSafeHTMLAbsoluteDatesAndSeparateImages() throws {
        let path = try imagePath(color: .red)
        defer { try? FileManager.default.removeItem(atPath: path) }
        var post = item()
        post.blogText = "<script>alert('x')</script>\nhttps://example.com/?a=1&b=2"
        post.photos = [PhotoItemDisplay(date: post.date, caption: "<Coast>", localImagePath: path)]
        let result = try WebsitePostRenderer.render(snapshot(post))
        #expect(result.html.contains("&lt;script&gt;"))
        #expect(!result.html.contains("<script>"))
        #expect(result.html.contains("&lt;Coast&gt;"))
        #expect(result.html.contains("2026"))
        #expect(!result.html.contains("Today"))
        #expect(!result.html.contains("Yesterday"))
        #expect(!result.html.contains("base64"))
        #expect(!result.html.contains(path))
        let asset = try #require(result.assets.first)
        #expect(asset.key == WebsitePostRenderer.hash(asset.value) + ".jpg")
        #expect(result.html.contains("assets/" + asset.key))
    }

    @Test func locationLinksUseSavedCoordinatesAndDetectCoordinateEdits() throws {
        var post = item()
        post.location = "Coast & Harbour"
        let withoutCoordinates = try snapshot(post)
        let search = try WebsitePostRenderer.render(withoutCoordinates)
        #expect(search.html.contains("maps.apple.com/search?query=Coast%20%26%20Harbour"))
        #expect(search.html.contains("target=\"_blank\" rel=\"noopener noreferrer\""))

        post.latitude = 51.25
        post.longitude = 0.75
        let withCoordinates = try snapshot(post)
        let place = try WebsitePostRenderer.render(withCoordinates)
        #expect(place.html.contains("maps.apple.com/place?coordinate=51.25,0.75"))
        #expect(place.html.contains("Coast &amp; Harbour</a>"))
        #expect(withCoordinates.fingerprint != withoutCoordinates.fingerprint)
    }

    @Test func unavailableOrChangedPhotosDoNotBecomePlaceholders() throws {
        var post = item()
        post.photos = [PhotoItemDisplay(date: post.date, availability: .downloading)]
        #expect(throws: WebsitePublishingError.self) { try snapshot(post) }
        let path = try imagePath(color: .red)
        defer { try? FileManager.default.removeItem(atPath: path) }
        post.photos[0].localImagePath = path
        let saved = try snapshot(post)
        try imageData(color: .blue).write(to: URL(fileURLWithPath: path))
        #expect(throws: WebsitePublishingError.self) { try WebsitePostRenderer.render(saved) }
    }

    @Test func entryPublicationRequiresCompatibleReceiverAndSendsOnlySelectedEntry() async throws {
        let blogID = UUID(), post = item(), settings = WebsiteSettingsDraft(title: "Our Blog")
        let old = PublishingTestTransport()
        await #expect(throws: WebsitePublishingError.self) {
            try await service(old).changeEntry(.publish, id: post.id, blogID: blogID, settings: settings, item: post)
        }
        #expect(await old.requests.count == 1)
        let transport = PublishingTestTransport(revision: nil, supportsHeaderChanges: true)
        let publisher = try service(transport)
        #expect(try await publisher.changeEntry(.publish, id: post.id, blogID: blogID, settings: settings, item: post))
        let requests = await transport.requests
        #expect(requests.last?.url?.path.hasSuffix("/entries/\(post.id.uuidString.lowercased())/publish") == true)
        let json = try uploadJSON(requests)
        #expect(json["expectedRevision"] is NSNull)
        #expect((json["entries"] as? [[String: Any]])?.count == 1)
        #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer test-publishing-key")
    }

    @Test func retryReconcilesAnAlreadyPublishedOrWithdrawnEntry() async throws {
        let blogID = UUID(), post = item(), settings = WebsiteSettingsDraft()
        let known = try snapshot(post)
        let existing = PublishingTestTransport(known: [known.id: known.fingerprint], supportsHeaderChanges: true)
        #expect(try await service(existing).changeEntry(.publish, id: post.id, blogID: blogID, settings: settings, item: post))
        #expect(await existing.requests.count == 1)
        #expect(try await service(existing).changeEntry(.check, id: post.id, blogID: blogID, settings: settings, item: nil))
        #expect(try await !service(existing).changeEntry(.withdraw, id: post.id, blogID: blogID, settings: settings, item: nil))
        #expect(try (uploadJSON(await existing.requests)["entries"] as? [Any])?.isEmpty == true)
        let removed = PublishingTestTransport(supportsHeaderChanges: true)
        for action in [WebsitePublishingService.EntryAction.edit, .withdraw, .check] {
            #expect(try await !service(removed).changeEntry(action, id: post.id, blogID: blogID, settings: settings, item: post))
        }
        #expect(await removed.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func savingAppearanceOnlyChangesTheEditedWebsiteFields() async throws {
        let transport = PublishingTestTransport(supportsHeaderChanges: true, headerImage: "existing.jpg")
        let publisher = try service(transport)
        let blogID = UUID()
        try await publisher.updateAppearance(for: blogID, title: "New title", fallbackTitle: "My Blog", header: nil)
        let titleOnly = try uploadJSON(await transport.requests)
        #expect(titleOnly["title"] as? String == "New title")
        #expect(titleOnly["headerImage"] == nil)
        #expect((titleOnly["entries"] as? [Any])?.isEmpty == true)
        try await publisher.updateAppearance(for: blogID, title: nil, fallbackTitle: "Stale title", header: .gradient)
        let removal = try uploadJSON(await transport.requests)
        #expect(removal["title"] as? String == "Our Blog")
        #expect(removal["headerImage"] is NSNull)
        let image = Data([0xff, 0xd8, 0xff])
        try await publisher.updateAppearance(for: blogID, title: nil, fallbackTitle: "My Blog", header: .photo(image))
        let replacement = try uploadJSON(await transport.requests)
        #expect(replacement["headerImage"] as? String == image.base64EncodedString())
        #expect((replacement["entries"] as? [Any])?.isEmpty == true)
    }

    @Test func savedServerAndKeyFromOlderVersionsDecodeWithoutAHeaderPreference() throws {
        let saved = Data(#"{"serverURL":"https://example.com","publishingKey":"test-publishing-key"}"#.utf8)
        let configuration = try JSONDecoder().decode(WebsitePublishingConfiguration.self, from: saved)
        #expect(configuration.serverURL.absoluteString == "https://example.com")
        #expect(configuration.publishingKey == "test-publishing-key")
        #expect(try WebsitePublishingConfigurationStore.header(for: UUID(), in: configuration) == nil)
    }

    @Test func missingSharedHeaderDownloadsPublishedPhotoFromTheSameBlog() async throws {
        let blogID = UUID()
        let photo = imageData(color: .blue)
        let filename = WebsitePostRenderer.hash(photo) + ".jpg"
        let serverURL = try #require(URL(string: "http://localhost:8765"))
        let result = try await WebsitePublishingService.publishedHeader(for: blogID, serverURL: serverURL) { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let data: Data
            if url.lastPathComponent == blogID.uuidString.lowercased() {
                data = Data("<header><h1>Blog</h1><img src=\"assets/\(filename)\" alt=\"\"></header>".utf8)
            } else {
                #expect(url.path == "/blogs/\(blogID.uuidString.lowercased())/assets/\(filename)")
                data = photo
            }
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(result == photo)
    }

    @Test func gradientHeaderDoesNotDownloadAnEntryPhoto() async throws {
        let serverURL = try #require(URL(string: "http://localhost:8765"))
        let result = try await WebsitePublishingService.publishedHeader(for: UUID(), serverURL: serverURL) { request in
            let url = try #require(request.url)
            #expect(!url.path.contains("assets/"))
            let filename = String(repeating: "a", count: 64) + ".jpg"
            let html = "<header class=\"gradient-header\"><h1>Blog</h1></header><article><img src=\"assets/\(filename)\"></article>"
            return (Data(html.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(result == nil)
    }

    @Test func publishingKeyRemainsBoundToItsServerOrigin() throws {
        let configuration = try WebsitePublishingConfiguration(
            serverAddress: "https://my-mac.local", publishingKey: "test-publishing-key"
        )
        let equivalent = try WebsitePublishingConfiguration.serverURL(for: "https://MY-MAC.local:443/")
        #expect(configuration.key(for: equivalent) == "test-publishing-key")
        for address in ["http://my-mac.local", "https://my-mac.local:8443", "https://another-server.local"] {
            let other = try WebsitePublishingConfiguration.serverURL(for: address)
            #expect(configuration.key(for: other) == nil)
        }
    }

    @Test func blogTitleIsSharedAndBlankRestoresDefault() async throws {
        let storage = try AppDatabase.makeInMemory()
        let blogID = try BlogBootstrapService(database: storage).bootstrap().blog.id
        let store = WebsiteSettingsStore(database: storage, loadLegacy: { nil })
        #expect(try await store.load(for: blogID).title == "My Blog")
        try await store.save(
            WebsiteSettingsDraft(title: "  Scotland & the Isles  ", serverAddress: "https://example.com"),
            for: blogID, titleEdited: true, addressEdited: true, keyEdited: false
        )
        let blog = try await storage.read { db in try Blog.find(db, key: blogID) }
        #expect(blog.title == "Scotland & the Isles")
        #expect(blog.websiteServerAddress == "https://example.com")

        try await store.save(
            WebsiteSettingsDraft(header: .gradient), for: blogID, addressEdited: false, keyEdited: false
        )
        #expect(try await store.load(for: blogID).title == blog.title)
        try await store.save(
            WebsiteSettingsDraft(title: " "), for: blogID, titleEdited: true, addressEdited: false, keyEdited: false
        )
        #expect(try await store.load(for: blogID).title == "My Blog")
        #expect(try await store.load(for: blogID).serverAddress == "https://example.com")
    }

    @Test func editConflictPreservesReceiverState() async throws {
        let post = item(), id = post.id.uuidString.lowercased()
        let transport = PublishingTestTransport(known: [id: "previous"], publishStatus: 409, supportsHeaderChanges: true)
        await #expect(throws: WebsitePublishingError.self) {
            try await service(transport).changeEntry(.edit, id: post.id, blogID: UUID(), settings: WebsiteSettingsDraft(), item: post)
        }
        #expect(await transport.requests.last?.url?.path.hasSuffix("/entries/\(id)/edit") == true)
    }

    @Test func sharedAddressAndHeaderCanBeEditedIndependentlyWithoutAKey() async throws {
        let database = try AppDatabase.makeInMemory()
        let blogID = try BlogBootstrapService(database: database).bootstrap().blog.id
        let store = WebsiteSettingsStore(database: database, loadLegacy: { nil })
        let image = Data([0xff, 0xd8, 0xff, 0xd9])
        try await store.save(
            WebsiteSettingsDraft(serverAddress: "https://example.com"),
            for: blogID, addressEdited: true, keyEdited: false
        )
        try await store.save(
            WebsiteSettingsDraft(header: .photo(image)),
            for: blogID, addressEdited: false, keyEdited: false
        )
        let publishedSettings = try await store.load(for: blogID)
        #expect(publishedSettings.serverAddress == "https://example.com")
        #expect(try publishedSettings.connection() == nil)
        guard case .photo(let saved) = publishedSettings.header else {
            Issue.record("Expected the photo in the shared settings")
            return
        }
        #expect(saved == image)

        try await store.save(
            WebsiteSettingsDraft(serverAddress: "https://other.example.com"),
            for: blogID, addressEdited: true, keyEdited: false
        )
        let preserved = try await database.read { db in try BlogWebsiteHeader.find(blogID).fetchOne(db) }
        #expect(preserved?.image == image)
        try await store.save(
            WebsiteSettingsDraft(header: .gradient), for: blogID, addressEdited: false, keyEdited: false
        )
        let cleared = try await database.read { db in
            (try Blog.find(db, key: blogID).websiteServerAddress, try BlogWebsiteHeader.find(blogID).fetchOne(db))
        }
        #expect(cleared.0 == "https://other.example.com")
        #expect(cleared.1 == BlogWebsiteHeader(blogID: blogID, image: nil))
    }

    @Test func missingPhotoPreventsEntryUpload() async throws {
        var post = item()
        post.photos = [PhotoItemDisplay(date: post.date, availability: .downloading)]
        let transport = PublishingTestTransport(supportsHeaderChanges: true)
        await #expect(throws: WebsitePublishingError.self) {
            try await service(transport).changeEntry(.publish, id: post.id, blogID: UUID(), settings: WebsiteSettingsDraft(), item: post)
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func serverConfigurationRejectsUnsafeOrAmbiguousAddresses() throws {
        for address in ["http://example.com", "http://example.192.168.1.2", "http://localhost:99999", "file:///tmp/site", "http://user:pass@localhost:8765", "http://localhost:8765/path", "http://localhost:8765?key=x"] {
            #expect(throws: WebsitePublishingError.self) {
                try WebsitePublishingConfiguration(serverAddress: address, publishingKey: "test-publishing-key")
            }
        }
        for address in ["http://127.0.0.1:8765", "http://192.168.1.2:8765", "http://my-mac.local:8765", "https://example.com"] {
            _ = try WebsitePublishingConfiguration(serverAddress: address, publishingKey: "test-publishing-key")
        }
    }

    private func service(_ transport: PublishingTestTransport) throws -> WebsitePublishingService {
        WebsitePublishingService(configuration: try WebsitePublishingConfiguration(
            serverAddress: "http://localhost:8765", publishingKey: "test-publishing-key"
        ), send: { request in try await transport.send(request) })
    }

    private func uploadJSON(_ requests: [URLRequest]) throws -> [String: Any] {
        let body = try #require(requests.last?.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private func item(id: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, text: String = "At the coast") -> BlogItemDisplay {
        BlogItemDisplay(id: id, author: "Jane", date: Date(timeIntervalSince1970: 1_783_684_800),
                        timeZoneIdentifier: "Europe/London", blogText: text, location: "Coast", weather: WeatherDisplay())
    }

    private func day(_ items: [BlogItemDisplay]) -> DayPostDisplay {
        DayPostDisplay(date: items[0].date, localDay: "2026-07-10", route: [], blogItems: items)
    }

    private func snapshot(_ item: BlogItemDisplay) throws -> WebsiteEntrySnapshot {
        try #require(WebsitePostRenderer.snapshots(days: [day([item])]).first)
    }

    private func imageData(color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
    }

    private func imagePath(color: UIColor) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try imageData(color: color).write(to: url)
        return url.path
    }
}

private actor PublishingTestTransport {
    let known: [String: String]
    let revision: String?
    let publishStatus: Int
    let supportsHeaderChanges: Bool
    let headerImage: String?
    let contactEmail: String?
    var requests: [URLRequest] = []

    init(
        known: [String: String] = [:], revision: String? = "revision-1", publishStatus: Int = 200,
        supportsHeaderChanges: Bool = false, headerImage: String? = nil, contactEmail: String? = nil
    ) {
        self.known = known
        self.revision = revision
        self.publishStatus = publishStatus
        self.supportsHeaderChanges = supportsHeaderChanges
        self.headerImage = headerImage
        self.contactEmail = contactEmail
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let isManifest = request.httpMethod == "GET"
        var json: [String: Any] = isManifest
            ? ["revision": revision as Any? ?? NSNull(), "title": "Our Blog", "entries": known]
            : ["added": 1, "updated": 0, "unchanged": 0]
        if isManifest, supportsHeaderChanges {
            json["entryPublishing"] = true
            json["entryTrips"] = [String: Any]()
            json["headerImage"] = headerImage as Any? ?? NSNull()
        }
        if isManifest { json["contactEmail"] = contactEmail }
        return (try JSONSerialization.data(withJSONObject: json),
                HTTPURLResponse(url: request.url!, statusCode: isManifest ? 200 : publishStatus,
                                httpVersion: nil, headerFields: nil)!)
    }
}

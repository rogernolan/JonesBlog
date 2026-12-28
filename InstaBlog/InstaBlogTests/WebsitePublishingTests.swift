import Foundation
import Testing
import UIKit
@testable import InstaBlog

@Suite("Website publishing")
struct WebsitePublishingTests {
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

    @Test func serviceSkipsUnchangedEntriesAndSendsOnlyChanges() async throws {
        let unchanged = item()
        let changed = item(id: UUID(), text: "New entry")
        let known = try snapshot(unchanged)
        let transport = PublishingTestTransport(known: [known.id: known.fingerprint])
        let service = try service(transport)
        let selection = WebsitePublicationSelection(blogID: UUID(), title: "Our Blog", days: [day([unchanged, changed])])
        let result = try await service.publish(selection)
        #expect(result.added == 1)
        #expect(result.unchanged == 1)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "GET")
        #expect(requests[1].httpMethod == "POST")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer test-publishing-key")
        let body = try #require(requests[1].httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let entries = try #require(json["entries"] as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(entries[0]["id"] as? String == changed.id.uuidString.lowercased())
        #expect(json["expectedRevision"] as? String == "revision-1")
    }

    @Test func unchangedRepostMakesNoUploadAndNewServerGetsExplicitNullRevision() async throws {
        let post = item()
        let known = try snapshot(post)
        let transport = PublishingTestTransport(known: [known.id: known.fingerprint])
        let selection = WebsitePublicationSelection(blogID: UUID(), title: "Our Blog", days: [day([post])])
        let result = try await service(transport).publish(selection)
        #expect(result.unchanged == 1)
        #expect(await transport.requests.count == 1)

        let empty = PublishingTestTransport(revision: nil)
        _ = try await service(empty).publish(selection)
        let requests = await empty.requests
        let body = try #require(requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["expectedRevision"] is NSNull)
    }

    @Test func conflictingPublishIsReportedAndMissingPhotosMakeNoNetworkRequest() async throws {
        let transport = PublishingTestTransport(publishStatus: 409)
        var post = item()
        let selection = WebsitePublicationSelection(blogID: UUID(), title: "Our Blog", days: [day([post])])
        await #expect(throws: WebsitePublishingError.self) { try await service(transport).publish(selection) }
        #expect(await transport.requests.count == 2)

        post.photos = [PhotoItemDisplay(date: post.date, availability: .downloading)]
        let missing = WebsitePublicationSelection(blogID: UUID(), title: "Our Blog", days: [day([post])])
        let unused = PublishingTestTransport()
        await #expect(throws: WebsitePublishingError.self) { try await service(unused).publish(missing) }
        #expect(await unused.requests.isEmpty)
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
    var requests: [URLRequest] = []

    init(known: [String: String] = [:], revision: String? = "revision-1", publishStatus: Int = 200) {
        self.known = known
        self.revision = revision
        self.publishStatus = publishStatus
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let isManifest = request.httpMethod == "GET"
        let json: [String: Any] = isManifest
            ? ["revision": revision as Any? ?? NSNull(), "title": "Our Blog", "entries": known]
            : ["added": 1, "updated": 0, "unchanged": 0]
        return (try JSONSerialization.data(withJSONObject: json),
                HTTPURLResponse(url: request.url!, statusCode: isManifest ? 200 : publishStatus,
                                httpVersion: nil, headerFields: nil)!)
    }
}

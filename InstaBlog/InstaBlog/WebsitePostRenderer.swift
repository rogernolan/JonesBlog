import CryptoKit
import Foundation

nonisolated struct WebsiteEntrySnapshot: Sendable {
    let item: BlogItemDisplay
    let pins: [PostMapPin]
    let photoHashes: [String]
    let fingerprint: String

    var id: String { item.id.uuidString.lowercased() }
    var localDay: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = item.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
        return JournalDayProgress.localDay(from: item.date, calendar: calendar)
    }
}

nonisolated struct WebsiteEntryUpload: Encodable, Sendable {
    let id: String
    let fingerprint: String
    let date: TimeInterval
    let localDay: String
    let html: String
    let assets: [String: Data]
    var country: String
}

nonisolated enum WebsitePublishingError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

nonisolated enum WebsitePostRenderer {
    private struct Fingerprint: Encodable {
        let version = 1
        let date: TimeInterval
        let metadata: String
        let text: String
        let location: String
        let locationMapURL: String?
        let country: String?
        let photos: [Photo]
        let pins: [Pin]

        struct Photo: Encodable { let caption: String; let hash: String }
        struct Pin: Encodable { let latitude: Double; let longitude: Double; let title: String }
    }

    private static let countryNames: [String: String] = {
        let english = Locale(identifier: "en_GB")
        return Dictionary(uniqueKeysWithValues: Locale.Region.isoRegions.compactMap { region in
            english.localizedString(forRegionCode: region.identifier).map { (region.identifier, $0) }
        })
    }()

    static func country(code: String?, location: String?) -> String? {
        if let code, let name = countryNames[code.uppercased()] { return name }
        guard let suffix = location?.components(separatedBy: ",").last?
            .trimmingCharacters(in: .whitespacesAndNewlines), !suffix.isEmpty else { return nil }
        if ["UK", "United Kingdom", "England", "Scotland", "Wales", "Northern Ireland"]
            .contains(where: { $0.caseInsensitiveCompare(suffix) == .orderedSame }) { return "United Kingdom" }
        // A town alone (for example, Lebanon) does not establish its country.
        guard location?.contains(",") == true else { return nil }
        return countryNames.values.first { $0.caseInsensitiveCompare(suffix) == .orderedSame }
    }

    static func snapshots(days: [DayPostDisplay]) throws -> [WebsiteEntrySnapshot] {
        var seen = Set<UUID>()
        var result: [WebsiteEntrySnapshot] = []
        for day in days {
            for item in day.blogItems where seen.insert(item.id).inserted {
                let hashes = try item.photos.map { photo in
                    try autoreleasepool { hash(try photoData(photo)) }
                }
                let pins = item.showMap ? PostMapContent.pins(for: item, dayItems: day.blogItems) : []
                if item.showMap && pins.isEmpty {
                    throw WebsitePublishingError.message("An entry has a map with no locations. Correct it before posting.")
                }
                let content = Fingerprint(
                    date: item.date.timeIntervalSince1970,
                    metadata: metadata(for: item), text: item.blogText, location: item.location,
                    locationMapURL: locationMapURL(for: item)?.absoluteString,
                    country: country(code: item.countryCode, location: item.location),
                    photos: zip(item.photos, hashes).map { .init(caption: $0.0.caption, hash: $0.1) },
                    pins: pins.map { .init(latitude: $0.latitude, longitude: $0.longitude, title: $0.title) }
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                result.append(WebsiteEntrySnapshot(
                    item: item, pins: pins, photoHashes: hashes,
                    fingerprint: hash(try encoder.encode(content))
                ))
            }
        }
        return result
    }

    static func render(_ snapshot: WebsiteEntrySnapshot, mapImage: Data? = nil) throws -> WebsiteEntryUpload {
        var assets: [String: Data] = [:]
        var photos: [String] = []
        for (photo, expectedHash) in zip(snapshot.item.photos, snapshot.photoHashes) {
            let image: Data = try autoreleasepool {
                let source = try photoData(photo)
                guard hash(source) == expectedHash else {
                    throw WebsitePublishingError.message("A photo changed while posting. Generate the post again.")
                }
                guard let image = DayPostEmailGenerator.resizedOpaqueJPEGData(from: source, maxPixelSize: 1_280) else {
                    throw WebsitePublishingError.message("A photo could not be prepared. The website has not been changed.")
                }
                return image
            }
            let name = hash(image) + ".jpg"
            assets[name] = image
            let caption = photo.caption.isEmpty ? "" : "<figcaption>\(escape(photo.caption))</figcaption>"
            photos.append("<figure><img src=\"assets/\(name)\" alt=\"\(escape(photo.caption))\" loading=\"lazy\">\(caption)</figure>")
        }
        var map = ""
        if snapshot.item.showMap {
            guard let mapImage else {
                throw WebsitePublishingError.message("A map could not be prepared. Please try posting again.")
            }
            let name = hash(mapImage) + ".png"
            assets[name] = mapImage
            map = "<img class=\"map\" src=\"assets/\(name)\" alt=\"Map of the entry’s locations\" loading=\"lazy\">"
        }
        let location = locationMapURL(for: snapshot.item).map { url in
            "<p class=\"location\"><a href=\"\(escape(url.absoluteString))\" target=\"_blank\" rel=\"noopener noreferrer\">\(escape(snapshot.item.location))</a></p>"
        } ?? ""
        let body = """
        <article id="entry-\(snapshot.id)">
        <div class="photos">\(photos.joined())</div>
        <p class="metadata">\(escape(metadata(for: snapshot.item)))</p>
        \(map)
        <p class="text">\(PostTextLinkifier.html(snapshot.item.blogText))</p>
        \(location)
        </article>
        """
        return WebsiteEntryUpload(id: snapshot.id, fingerprint: snapshot.fingerprint,
                                  date: snapshot.item.date.timeIntervalSince1970, localDay: snapshot.localDay, html: body, assets: assets,
                                  country: country(code: snapshot.item.countryCode, location: snapshot.item.location) ?? "")
    }

    private static func locationMapURL(for item: BlogItemDisplay) -> URL? {
        guard !item.location.isEmpty else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "maps.apple.com"
        if let pin = PostMapPin(item: item) {
            url.path = "/place"
            url.queryItems = [
                URLQueryItem(name: "coordinate", value: "\(pin.latitude),\(pin.longitude)"),
                URLQueryItem(name: "name", value: pin.title)
            ]
        } else {
            url.path = "/search"
            url.queryItems = [URLQueryItem(name: "query", value: item.location)]
        }
        return url.url
    }

    static func metadata(for item: BlogItemDisplay) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = item.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "d MMM yyyy, HH:mm z"
        var pieces = [item.author, formatter.string(from: item.date)]
        if let temperature = item.weather.temperatureCelsius, temperature.isFinite {
            pieces.append(temperature.formatted(.number.locale(Locale(identifier: "en_GB")).precision(.fractionLength(0...1))) + "°C")
        }
        if item.showElevation, let altitude = item.altitude, altitude.isFinite {
            pieces.append(altitude.formatted(.number.locale(Locale(identifier: "en_GB")).precision(.fractionLength(0))) + "m")
        }
        return pieces.joined(separator: " · ")
    }

    private static func photoData(_ photo: PhotoItemDisplay) throws -> Data {
        guard let path = photo.localImagePath else {
            throw WebsitePublishingError.message("Some photos have not downloaded. Wait for them to appear in the journal, then generate the post again.")
        }
        do {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            AppTelemetry.log("Could not read a photo for website publishing", category: "publishing", level: .error, error: error)
            throw WebsitePublishingError.message("A photo is unavailable. Wait for it to download, then generate the post again.")
        }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

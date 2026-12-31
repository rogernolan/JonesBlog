import Foundation
import GRDB
import MapKit
import SQLiteData

nonisolated struct WebsiteTripLink: Codable, Equatable, Sendable {
    let id: String
    let title: String
}

nonisolated struct WebsiteSettingsDraft: Sendable {
    var title = BootstrapDefaults.blogTitle
    var serverAddress = ""
    var publishingKey = ""
    var header: WebsiteHeaderChange?
    var contactEmail: String?

    static func normalizedContactEmail(_ input: String) throws -> String {
        if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        let addresses = input.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let atom = #"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+"#
        let label = #"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"#
        let pattern = #"\A\#(atom)(?:\.\#(atom))*@\#(label)(?:\.\#(label))+\z"#
        for address in addresses {
            guard !address.isEmpty else {
                throw WebsitePublishingError.message("Enter an email address between each comma.")
            }
            guard address.range(of: pattern, options: .regularExpression) != nil else {
                throw WebsitePublishingError.message("Invalid contact email address: \(address)")
            }
        }
        return addresses.joined(separator: ", ")
    }

    func connection() throws -> WebsitePublishingConfiguration? {
        guard !serverAddress.isEmpty, !publishingKey.isEmpty else { return nil }
        return try WebsitePublishingConfiguration(serverAddress: serverAddress, publishingKey: publishingKey)
    }

    static func displayTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? BootstrapDefaults.blogTitle : trimmed
    }
}

nonisolated struct WebsiteSettingsStore: Sendable {
    struct SharedSettings: Sendable {
        let title: String
        let address: String?
        let contactEmail: String?
        let header: BlogWebsiteHeader?
    }

    let database: any DatabaseWriter
    private let loadLegacy: @Sendable () throws -> WebsitePublishingConfiguration?

    init(
        database: any DatabaseWriter,
        loadLegacy: @escaping @Sendable () throws -> WebsitePublishingConfiguration? =
            WebsitePublishingConfigurationStore.legacyConfiguration
    ) {
        self.database = database
        self.loadLegacy = loadLegacy
    }

    func changes(for blogID: Blog.ID) -> AsyncValueObservation<SharedSettings> {
        ValueObservation.tracking { db in try Self.sharedSettings(for: blogID, in: db) }
            .values(in: database)
    }

    func load(for blogID: Blog.ID) async throws -> WebsiteSettingsDraft {
        let shared = try await database.read { db in try Self.sharedSettings(for: blogID, in: db) }
        return try resolve(shared, for: blogID)
    }

    func countries(for blogID: Blog.ID, publishedIDs: Set<String>) async throws -> [String: String] {
        let items = try await database.read { db in
            try BlogItem.where { $0.blogID.eq(blogID) }.fetchAll(db)
        }
        var countries = [String: String]()
        for item in items {
            let id = item.id.uuidString.lowercased()
            guard publishedIDs.contains(id) else { continue }
            try Task.checkCancellation()
            if let country = WebsitePostRenderer.country(code: item.countryCode, location: item.locationName) {
                countries[id] = country
            } else {
                countries[id] = await Self.country(latitude: item.latitude, longitude: item.longitude)
            }
        }
        return countries
    }

    func tripUpdates(for blogID: Blog.ID, publishedIDs: Set<String>, publishedDays: [String: String],
                     known: [String: WebsiteTripLink]) async throws -> [String: WebsiteTripLink?] {
        guard !publishedIDs.isEmpty else { return [:] }
        return try await database.read { db in
            let trips = try Trip.where { $0.blogID.eq(blogID) && $0.deletedAt.is(nil) }
                .order { ($0.startLocalDay, $0.createdAt, $0.id) }.fetchAll(db)
            var days = publishedDays
            // Older uploads lack a journal-local day. Recover it for those published IDs only.
            let missing = publishedIDs.subtracting(days.keys).compactMap(UUID.init(uuidString:))
            if !missing.isEmpty {
                let rows = try BlogItem.where { $0.blogID.eq(blogID) && $0.id.in(missing) }
                    .select { ($0.id, $0.localDay) }.fetchAll(db)
                for (id, day) in rows { days[id.uuidString.lowercased()] = day }
            }
            let items = days.sorted { $0.value < $1.value }.enumerated().compactMap { offset, row -> JournalTripPartitionInput? in
                guard publishedIDs.contains(row.key), let id = UUID(uuidString: row.key) else { return nil }
                return JournalTripPartitionInput(id: id, localDay: row.value, sequence: offset)
            }
            let partition = JournalTripPartitioner.partition(
                items: items, trips: trips,
                referenceDay: JournalDayProgress.localDay(from: .now, calendar: Calendar(identifier: .gregorian))
            )
            var updates: [String: WebsiteTripLink?] = [:]
            for trip in trips {
                let link = WebsiteTripLink(id: trip.id.uuidString.lowercased(), title: trip.title)
                for id in partition.itemIDsByTripID[trip.id] ?? [] {
                    let key = id.uuidString.lowercased()
                    if known[key] != link { updates[key] = link }
                }
            }
            for id in partition.unassignedItemIDs {
                let key = id.uuidString.lowercased()
                if known[key] != nil { updates.updateValue(nil, forKey: key) }
            }
            return updates
        }
    }

    static func country(latitude: Double?, longitude: Double?) async -> String? {
        guard let latitude, let longitude,
              let request = MKReverseGeocodingRequest(location: CLLocation(latitude: latitude, longitude: longitude)) else { return nil }
        do {
            let code = try await request.mapItems.first?.addressRepresentations?.region?.identifier
            return WebsitePostRenderer.country(code: code, location: nil)
        } catch {
            AppTelemetry.log("Website country lookup failed", category: "publishing", level: .error, error: error)
            return nil
        }
    }

    private static func sharedSettings(for blogID: Blog.ID, in db: Database) throws -> SharedSettings {
        let blog = try Blog.find(db, key: blogID)
        return try SharedSettings(
            title: blog.title,
            address: blog.websiteServerAddress,
            contactEmail: blog.websiteContactEmail,
            header: BlogWebsiteHeader.find(blogID).fetchOne(db)
        )
    }

    func resolve(_ shared: SharedSettings, for blogID: Blog.ID) throws -> WebsiteSettingsDraft {
        let legacy = try loadLegacy()
        let address = shared.address ?? legacy?.serverURL.absoluteString ?? ""
        let key: String
        if address.isEmpty {
            key = ""
        } else {
            let url = try WebsitePublishingConfiguration.serverURL(for: address)
            key = try WebsitePublishingConfigurationStore.publishingKey(for: url, legacy: legacy)
        }

        let header: WebsiteHeaderChange?
        if let sharedHeader = shared.header {
            header = sharedHeader.image.map(WebsiteHeaderChange.photo) ?? .gradient
        } else if let legacy {
            header = try WebsitePublishingConfigurationStore.header(for: blogID, in: legacy)
        } else {
            header = nil
        }
        return WebsiteSettingsDraft(
            title: WebsiteSettingsDraft.displayTitle(shared.title),
            serverAddress: address,
            publishingKey: key,
            header: header,
            contactEmail: shared.contactEmail
        )
    }

    func save(
        _ draft: WebsiteSettingsDraft,
        for blogID: Blog.ID,
        titleEdited: Bool = false,
        addressEdited: Bool,
        keyEdited: Bool
    ) async throws {
        let title = WebsiteSettingsDraft.displayTitle(draft.title)
        let contactEmail = try draft.contactEmail.map(WebsiteSettingsDraft.normalizedContactEmail)
        if titleEdited, title.unicodeScalars.count > 500 {
            throw WebsitePublishingError.message("Use 500 characters or fewer for the blog title.")
        }
        let address = draft.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty, !draft.publishingKey.isEmpty {
            throw WebsitePublishingError.message("Enter the server address for this publishing key.")
        }
        if !address.isEmpty {
            let url = try WebsitePublishingConfiguration.serverURL(for: address)
            if keyEdited || !draft.publishingKey.isEmpty {
                try WebsitePublishingConfigurationStore.saveKey(draft.publishingKey, for: url, replacing: keyEdited)
            }
        }

        let legacy = try loadLegacy()
        try await database.write { db in
            let existing = try Self.sharedSettings(for: blogID, in: db)
            if let contactEmail, contactEmail != existing.contactEmail {
                try Blog.find(blogID).update { $0.websiteContactEmail = #bind(contactEmail) }.execute(db)
            }
            if titleEdited, title != existing.title {
                try Blog.find(blogID).update {
                    $0.title = #bind(title)
                    $0.updatedAt = #bind(Date.now)
                }.execute(db)
            }
            let newAddress = addressEdited ? address : existing.address ?? legacy?.serverURL.absoluteString
            if newAddress != existing.address {
                try Blog.find(blogID).update { $0.websiteServerAddress = #bind(newAddress) }.execute(db)
            }
            var header = draft.header
            if header == nil, existing.header == nil, let legacy {
                header = try WebsitePublishingConfigurationStore.header(for: blogID, in: legacy)
            }
            if let header {
                try Self.saveHeader(header, for: blogID, existing: existing.header, in: db)
            }
        }
    }

    private static func saveHeader(
        _ header: WebsiteHeaderChange, for blogID: Blog.ID, existing: BlogWebsiteHeader?, in db: Database
    ) throws {
        let image: Data?
        switch header {
        case .gradient: image = nil
        case .photo(let data): image = data
        }
        if let existing {
            guard existing.image != image else { return }
            try BlogWebsiteHeader.find(blogID).update { $0.image = #bind(image) }.execute(db)
        } else {
            try BlogWebsiteHeader.insert { BlogWebsiteHeader(blogID: blogID, image: image) }.execute(db)
        }
    }
}

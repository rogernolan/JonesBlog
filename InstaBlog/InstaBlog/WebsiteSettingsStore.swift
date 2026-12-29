import Foundation
import GRDB
import SQLiteData

nonisolated struct WebsiteSettingsDraft: Sendable {
    var title = BootstrapDefaults.blogTitle
    var serverAddress = ""
    var publishingKey = ""
    var header: WebsiteHeaderChange?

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

    private static func sharedSettings(for blogID: Blog.ID, in db: Database) throws -> SharedSettings {
        let blog = try Blog.find(db, key: blogID)
        return try SharedSettings(
            title: blog.title,
            address: blog.websiteServerAddress,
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
            header: header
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

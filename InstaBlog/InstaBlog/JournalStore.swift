import Foundation
import CryptoKit
import SQLiteData

nonisolated struct MediaFileCleanup {
    let removeItem: (URL) throws -> Void
    let logFailure: (String) -> Void

    init(
        removeItem: @escaping (URL) throws -> Void,
        logFailure: @escaping (String) -> Void = { _ in }
    ) {
        self.removeItem = removeItem
        self.logFailure = logFailure
    }

    func removeItem(at url: URL) {
        do {
            try removeItem(url)
        } catch {
            AppTelemetry.log(
                "Failed to remove media file",
                category: "media.cleanup",
                level: .error,
                error: error
            )
            logFailure("Failed to remove media file at \(url.path): \(error)")
        }
    }
}

private actor HistoricalWeatherRequestCoordinator {
    private struct Key: Hashable, Sendable {
        let latitude: Double
        let longitude: Double
        let date: Date
    }

    private var inFlight: [Key: Task<WeatherCapture?, Error>] = [:]

    func value(
        for location: WeatherLocation,
        near date: Date,
        operation: @escaping @Sendable () async throws -> WeatherCapture?
    ) async throws -> WeatherCapture? {
        let key = Key(latitude: location.latitude, longitude: location.longitude, date: date)
        if let task = inFlight[key] {
            return try await task.value
        }

        let task = Task { try await operation() }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }
}

nonisolated struct JournalService: @unchecked Sendable {
    let database: any DatabaseWriter
    let now: @Sendable () -> Date
    let fileManager: FileManager
    let mediaFileCleanup: MediaFileCleanup
    let mediaDirectoryURL: URL
    let locationProvider: any CurrentLocationProviding
    let weatherProvider: any WeatherProviding
    let placeNameProvider: any PlaceNameProviding
    let mediaCacheDirectoryURL: URL
    let blogID: Blog.ID?
    let bloggerID: Blogger.ID?
    let syncStatusOverride: BlogItemSyncStatus?
    let photoAvailabilityOverride: BlogItemPhotoAvailability?
    let mediaAssetSyncService: MediaAssetSyncService?
    private let historicalWeatherRequests = HistoricalWeatherRequestCoordinator()

    init(
        database: any DatabaseWriter,
        now: @escaping @Sendable () -> Date = Date.init,
        fileManager: FileManager = .default,
        mediaDirectoryURL: URL? = nil,
        locationProvider: any CurrentLocationProviding = CurrentLocationProvider(),
        weatherProvider: any WeatherProviding = LiveWeatherProvider(),
        placeNameProvider: any PlaceNameProviding = LivePlaceNameProvider(),
        mediaCacheDirectoryURL: URL? = nil,
        blogID: Blog.ID? = nil,
        bloggerID: Blogger.ID? = nil,
        syncStatusOverride: BlogItemSyncStatus? = nil,
        photoAvailabilityOverride: BlogItemPhotoAvailability? = nil,
        mediaAssetSyncService: MediaAssetSyncService? = nil
    ) {
        self.database = database
        self.now = now
        self.fileManager = fileManager
        self.mediaFileCleanup = MediaFileCleanup(removeItem: fileManager.removeItem(at:))
        self.mediaDirectoryURL = mediaDirectoryURL
            ?? Self.defaultMediaDirectoryURL(fileManager: fileManager)
        self.locationProvider = locationProvider
        self.weatherProvider = weatherProvider
        self.placeNameProvider = placeNameProvider
        self.mediaCacheDirectoryURL = mediaCacheDirectoryURL
            ?? Self.defaultMediaCacheDirectoryURL(fileManager: fileManager)
        self.blogID = blogID
        self.bloggerID = bloggerID
        self.syncStatusOverride = syncStatusOverride
        self.photoAvailabilityOverride = photoAvailabilityOverride
        self.mediaAssetSyncService = mediaAssetSyncService
    }

    func requestLocationPermissionIfNeeded() async {
        await locationProvider.requestPermissionIfNeeded()
    }

    @MainActor
    func currentLocation() async throws -> WeatherLocation {
        try await locationProvider.currentLocation()
    }

    func placeName(for location: WeatherLocation) async throws -> String? {
        try await placeNameProvider.placeName(for: location)
    }

    func historicalWeather(for location: WeatherLocation, near date: Date) async throws -> WeatherCapture? {
        try await historicalWeatherRequests.value(for: location, near: date) {
            try await self.weatherProvider.weather(for: location, near: date)
        }
    }

    func synchronizeMediaAssets() async {
        guard let blogID, let mediaAssetSyncService else { return }
        do {
            AppTelemetry.record("Media synchronization started", category: "media.sync")
            try await mediaAssetSyncService.synchronize(blogID: blogID)
            AppTelemetry.record("Media synchronization completed", category: "media.sync")
        } catch {
            await AppTelemetry.captureSyncFailure(
                error,
                message: "Media synchronization failed",
                category: "media.sync",
                database: database
            )
        }
    }

    func primeWeatherCapture() async {
        do {
            _ = try await fetchWeatherCapture()
        } catch {
            AppTelemetry.log(
                "Weather priming failed",
                category: "weather.enrichment",
                level: .warning,
                error: error
            )
        }
    }

    func loadCurrentTrip() throws -> TripDisplay? {
        let referenceDay = localDay(for: now(), timeZoneIdentifier: nil)
        let snapshot = try database.read { db -> JournalLoadSnapshot? in
            guard let blog = try selectedBlog(in: db),
                  let trip = try Trip
                .where({ $0.blogID.eq(blog.id) })
                .where({ $0.endLocalDay.is(nil) })
                .where({ !$0.deletedAt.isNot(nil) })
                .order(by: { ($0.startLocalDay.desc(), $0.createdAt.desc()) })
                .fetchOne(db)
            else {
                return nil
            }
            let bloggers = try Blogger.where { $0.blogID.eq(blog.id) }.fetchAll(db)
            let blogItems = try BlogItem
                .where { $0.blogID.eq(blog.id) }
                .where { !$0.deletedAt.isNot(nil) }
                .where { $0.localDay >= trip.startLocalDay }
                .where { $0.localDay <= referenceDay }
                .order { ($0.localDay, $0.itemDate, $0.id) }
                .fetchAll(db)
            let itemIDs = blogItems.map(\.id)
            let photoItems = itemIDs.isEmpty ? [] : try PhotoItem
                .where { $0.blogItemID.in(itemIDs) }
                .order { ($0.blogItemID, $0.sortOrder, $0.id) }
                .fetchAll(db)
            let mediaIDs = Array(Set(photoItems.map(\.mediaAssetID)))
            let mediaAssets = mediaIDs.isEmpty ? [] : try MediaAsset
                .where { $0.id.in(mediaIDs) }
                .fetchAll(db)
            let isShared = (try? SyncMetadata
                .find(blog.syncMetadataID)
                .select(\.isShared)
                .fetchOne(db)) ?? false
            var uploadedBlogItemIDs = Set<BlogItem.ID>()
            var uploadedPhotoItemIDs = Set<PhotoItem.ID>()
            if isShared {
                let metadataIDs = Set(blogItems.map(\.syncMetadataID) + photoItems.map(\.syncMetadataID))
                let uploadedMetadataIDs = metadataIDs.isEmpty ? Set<SyncMetadata.ID>() : Set(try SyncMetadata
                    .where { $0.id.in(metadataIDs) }
                    .where { $0.hasLastKnownServerRecord.eq(true) }
                    .select(\.id)
                    .fetchAll(db))
                uploadedBlogItemIDs = Set(
                    blogItems
                        .filter { uploadedMetadataIDs.contains($0.syncMetadataID) }
                        .map(\.id)
                )
                uploadedPhotoItemIDs = Set(
                    photoItems
                        .filter { uploadedMetadataIDs.contains($0.syncMetadataID) }
                        .map(\.id)
                )
            }
            return JournalLoadSnapshot(
                trips: [trip],
                bloggers: bloggers,
                blogItems: blogItems,
                photoItems: photoItems,
                mediaAssets: mediaAssets,
                isShared: isShared,
                uploadedBlogItemIDs: uploadedBlogItemIDs,
                uploadedPhotoItemIDs: uploadedPhotoItemIDs
            )
        }
        guard let snapshot, let trip = snapshot.trips.first else { return nil }
        return makeDisplayTrip(trip, items: makeDisplayItems(from: snapshot))
    }

    func loadDeletedBlogItems() throws -> [BlogItemDisplay] {
        let snapshot = try database.read { db -> JournalLoadSnapshot? in
            guard let blog = try selectedBlog(in: db) else { return nil }
            let bloggers = try Blogger.where { $0.blogID.eq(blog.id) }.fetchAll(db)
            let blogItems = try BlogItem
                .where { $0.blogID.eq(blog.id) }
                .where { $0.deletedAt.isNot(nil) }
                .fetchAll(db)
                .sorted {
                    if $0.deletedAt != $1.deletedAt { return ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
                    return $0.id.uuidString < $1.id.uuidString
                }
            let itemIDs = blogItems.map(\.id)
            let photoItems = itemIDs.isEmpty ? [] : try PhotoItem
                .where { $0.blogItemID.in(itemIDs) }
                .order { ($0.blogItemID, $0.sortOrder, $0.id) }
                .fetchAll(db)
            let mediaIDs = Array(Set(photoItems.map(\.mediaAssetID)))
            let mediaAssets = mediaIDs.isEmpty ? [] : try MediaAsset
                .where { $0.id.in(mediaIDs) }
                .fetchAll(db)
            return JournalLoadSnapshot(
                trips: [],
                bloggers: bloggers,
                blogItems: blogItems,
                photoItems: photoItems,
                mediaAssets: mediaAssets,
                isShared: false,
                uploadedBlogItemIDs: [],
                uploadedPhotoItemIDs: []
            )
        }
        guard let snapshot else { return [] }
        return makeDisplayItems(from: snapshot)
    }

    func loadTrips() throws -> [TripDisplay] {
        let snapshot = try database.read { db -> JournalLoadSnapshot? in
            guard let blog = try selectedBlog(in: db) else { return nil }
            let trips = try Trip
                .where { $0.blogID.eq(blog.id) }
                .where { !$0.deletedAt.isNot(nil) }
                .order { ($0.startLocalDay, $0.createdAt, $0.id) }
                .fetchAll(db)
            let bloggers = try Blogger.where { $0.blogID.eq(blog.id) }.fetchAll(db)
            let blogItems = try BlogItem
                .where { $0.blogID.eq(blog.id) }
                .where { !$0.deletedAt.isNot(nil) }
                .order { ($0.localDay, $0.itemDate, $0.id) }
                .fetchAll(db)
            let itemIDs = blogItems.map(\.id)
            let photoItems = itemIDs.isEmpty ? [] : try PhotoItem
                .where { $0.blogItemID.in(itemIDs) }
                .order { ($0.blogItemID, $0.sortOrder, $0.id) }
                .fetchAll(db)
            let mediaIDs = Array(Set(photoItems.map(\.mediaAssetID)))
            let mediaAssets = mediaIDs.isEmpty ? [] : try MediaAsset
                .where { $0.id.in(mediaIDs) }
                .fetchAll(db)
            let isShared = (try? SyncMetadata
                .find(blog.syncMetadataID)
                .select(\.isShared)
                .fetchOne(db)) ?? false
            var uploadedBlogItemIDs = Set<BlogItem.ID>()
            var uploadedPhotoItemIDs = Set<PhotoItem.ID>()
            if isShared {
                let metadataIDs = Set(blogItems.map(\.syncMetadataID) + photoItems.map(\.syncMetadataID))
                let uploadedMetadataIDs = metadataIDs.isEmpty ? Set<SyncMetadata.ID>() : Set(try SyncMetadata
                    .where { $0.id.in(metadataIDs) }
                    .where { $0.hasLastKnownServerRecord.eq(true) }
                    .select(\.id)
                    .fetchAll(db))
                uploadedBlogItemIDs = Set(
                    blogItems
                        .filter { uploadedMetadataIDs.contains($0.syncMetadataID) }
                        .map(\.id)
                )
                uploadedPhotoItemIDs = Set(
                    photoItems
                        .filter { uploadedMetadataIDs.contains($0.syncMetadataID) }
                        .map(\.id)
                )
            }
            return JournalLoadSnapshot(
                trips: trips,
                bloggers: bloggers,
                blogItems: blogItems,
                photoItems: photoItems,
                mediaAssets: mediaAssets,
                isShared: isShared,
                uploadedBlogItemIDs: uploadedBlogItemIDs,
                uploadedPhotoItemIDs: uploadedPhotoItemIDs
            )
        }
        guard let snapshot else { return [] }

        let referenceDay = localDay(for: now(), timeZoneIdentifier: nil)
        let displayItemsByID = Dictionary(uniqueKeysWithValues: makeDisplayItems(from: snapshot).map { ($0.id, $0) })
        let partition = JournalTripPartitioner.partition(
            items: snapshot.blogItems.enumerated().map { offset, item in
                JournalTripPartitionInput(id: item.id, localDay: item.localDay, sequence: offset)
            },
            trips: snapshot.trips,
            referenceDay: referenceDay
        )
        var displays = snapshot.trips.map { trip in
            makeDisplayTrip(
                trip,
                items: (partition.itemIDsByTripID[trip.id] ?? []).compactMap { displayItemsByID[$0] }
            )
        }
        let unassignedItems = partition.unassignedItemIDs.compactMap { displayItemsByID[$0] }
        if !unassignedItems.isEmpty {
            displays.insert(makeUnassignedDisplay(items: unassignedItems), at: 0)
        }
        return displays.sorted { lhs, rhs in
            if lhs.isUnassigned != rhs.isUnassigned { return lhs.isUnassigned }
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.startLocalDay != rhs.startLocalDay { return lhs.startLocalDay > rhs.startLocalDay }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    func loadUnassignedTrip() throws -> TripDisplay? {
        let snapshot = try database.read { db -> JournalLoadSnapshot? in
            guard let blog = try selectedBlog(in: db) else { return nil }
            let trips = try Trip
                .where { $0.blogID.eq(blog.id) }
                .where { !$0.deletedAt.isNot(nil) }
                .order { ($0.startLocalDay, $0.createdAt, $0.id) }
                .fetchAll(db)
            let allBlogItems = try BlogItem
                .where { $0.blogID.eq(blog.id) }
                .where { !$0.deletedAt.isNot(nil) }
                .order { ($0.localDay, $0.itemDate, $0.id) }
                .fetchAll(db)
            let referenceDay = localDay(for: now(), timeZoneIdentifier: nil)
            let partition = JournalTripPartitioner.partition(
                items: allBlogItems.enumerated().map { offset, item in
                    JournalTripPartitionInput(id: item.id, localDay: item.localDay, sequence: offset)
                },
                trips: trips,
                referenceDay: referenceDay
            )
            let unassignedIDs = Set(partition.unassignedItemIDs)
            let blogItems = allBlogItems.filter { unassignedIDs.contains($0.id) }
            let bloggers = try Blogger.where { $0.blogID.eq(blog.id) }.fetchAll(db)
            let itemIDs = blogItems.map(\.id)
            let photoItems = itemIDs.isEmpty ? [] : try PhotoItem
                .where { $0.blogItemID.in(itemIDs) }
                .order { ($0.blogItemID, $0.sortOrder, $0.id) }
                .fetchAll(db)
            let mediaIDs = Array(Set(photoItems.map(\.mediaAssetID)))
            let mediaAssets = mediaIDs.isEmpty ? [] : try MediaAsset
                .where { $0.id.in(mediaIDs) }
                .fetchAll(db)
            let isShared = (try? SyncMetadata
                .find(blog.syncMetadataID)
                .select(\.isShared)
                .fetchOne(db)) ?? false
            var uploadedBlogItemIDs = Set<BlogItem.ID>()
            var uploadedPhotoItemIDs = Set<PhotoItem.ID>()
            if isShared {
                let metadataIDs = Set(blogItems.map(\.syncMetadataID) + photoItems.map(\.syncMetadataID))
                let uploadedMetadataIDs = metadataIDs.isEmpty ? Set<SyncMetadata.ID>() : Set(try SyncMetadata
                    .where { $0.id.in(metadataIDs) }
                    .where { $0.hasLastKnownServerRecord.eq(true) }
                    .select(\.id)
                    .fetchAll(db))
                uploadedBlogItemIDs = Set(blogItems.filter { uploadedMetadataIDs.contains($0.syncMetadataID) }.map(\.id))
                uploadedPhotoItemIDs = Set(photoItems.filter { uploadedMetadataIDs.contains($0.syncMetadataID) }.map(\.id))
            }
            return JournalLoadSnapshot(
                trips: [],
                bloggers: bloggers,
                blogItems: blogItems,
                photoItems: photoItems,
                mediaAssets: mediaAssets,
                isShared: isShared,
                uploadedBlogItemIDs: uploadedBlogItemIDs,
                uploadedPhotoItemIDs: uploadedPhotoItemIDs
            )
        }
        guard let snapshot else { return nil }
        let items = makeDisplayItems(from: snapshot)
        guard !items.isEmpty else { return nil }
        return makeUnassignedDisplay(items: items)
    }

    private func makeDisplayItems(from snapshot: JournalLoadSnapshot) -> [BlogItemDisplay] {
        let bloggersByID = Dictionary(
            snapshot.bloggers.map { ($0.id, $0) },
            uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 }
        )
        let mediaByID = Dictionary(
            snapshot.mediaAssets.map { ($0.id, $0) },
            uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 }
        )
        let photosByBlogItemID = Dictionary(grouping: snapshot.photoItems, by: \.blogItemID)
        return snapshot.blogItems.map { item in
                makeDisplayItem(
                    item,
                    photoItems: photosByBlogItemID[item.id] ?? [],
                    bloggersByID: bloggersByID,
                    mediaByID: mediaByID,
                    isShared: snapshot.isShared,
                    isBlogItemUploaded: snapshot.uploadedBlogItemIDs.contains(item.id),
                    uploadedPhotoItemIDs: snapshot.uploadedPhotoItemIDs
                )
        }
    }

    func updateTripDetails(
        id: Trip.ID,
        title: String,
        description: String,
        startLocalDay: String,
        endLocalDay: String?
    ) throws {
        try database.write { db in
            let activeBlog = try requireActiveBlog(in: db)
            let trip = try Trip.find(db, key: id)
            guard trip.blogID == activeBlog.id else {
                throw JournalServiceError.inactiveBlogMutation
            }
            try validateTripRange(
                in: db,
                candidate: TripValidationCandidate(
                    id: id,
                    startLocalDay: startLocalDay,
                    endLocalDay: endLocalDay
                )
            )
            let closedAt = endLocalDay == nil ? nil : (trip.closedAt ?? now())
            try Trip.find(id).update {
                $0.title = #bind(title)
                $0.description = #bind(description)
                $0.startLocalDay = #bind(startLocalDay)
                $0.endLocalDay = #bind(endLocalDay)
                $0.closedAt = #bind(closedAt)
                $0.updatedAt = #bind(now())
            }
            .execute(db)
        }
    }

    @discardableResult
    func createTrip(
        title: String,
        description: String,
        startLocalDay: String,
        endLocalDay: String?
    ) throws -> Trip.ID {
        try database.write { db in
            let blog = try requireActiveBlog(in: db)
            try validateTripRange(
                in: db,
                candidate: TripValidationCandidate(
                    id: nil,
                    startLocalDay: startLocalDay,
                    endLocalDay: endLocalDay
                )
            )
            let timestamp = now()
            let id = UUID()
            try Trip.insert {
                Trip.Draft(
                    id: id,
                    blogID: blog.id,
                    title: title,
                    description: description,
                    startLocalDay: startLocalDay,
                    endLocalDay: endLocalDay,
                    heroImageAssetID: nil,
                    createdAt: timestamp,
                    updatedAt: timestamp,
                    closedAt: endLocalDay == nil ? nil : timestamp,
                    deletedAt: nil
                )
            }
            .execute(db)
            return id
        }
    }

    func endTrip(id: Trip.ID) throws {
        try endTrip(
            id: id,
            endLocalDay: localDay(for: now(), timeZoneIdentifier: nil)
        )
    }

    func endTrip(id: Trip.ID, endLocalDay: String) throws {
        try database.write { db in
            let activeBlog = try requireActiveBlog(in: db)
            let trip = try Trip.find(db, key: id)
            guard trip.blogID == activeBlog.id else {
                throw JournalServiceError.inactiveBlogMutation
            }
            guard isValidTripRange(startLocalDay: trip.startLocalDay, endLocalDay: endLocalDay) else {
                throw JournalServiceError.invalidTripRange
            }
            try validateTripRange(
                in: db,
                candidate: TripValidationCandidate(
                    id: id,
                    startLocalDay: trip.startLocalDay,
                    endLocalDay: endLocalDay
                )
            )
            let timestamp = now()
            try Trip.find(id).update {
                $0.endLocalDay = #bind(endLocalDay)
                $0.closedAt = #bind(timestamp)
                $0.updatedAt = #bind(timestamp)
            }
            .execute(db)
        }
    }

    @discardableResult
    func replaceOpenTrip(
        id: Trip.ID,
        title: String,
        description: String,
        startLocalDay: String
    ) throws -> Trip.ID {
        try database.write { db in
            let activeBlog = try requireActiveBlog(in: db)
            let oldTrip = try Trip.find(db, key: id)
            guard oldTrip.blogID == activeBlog.id else {
                throw JournalServiceError.inactiveBlogMutation
            }
            guard oldTrip.endLocalDay == nil else {
                throw JournalServiceError.tripIsNotOpen
            }
            guard let oldEndLocalDay = previousLocalDay(before: startLocalDay),
                  isValidTripRange(
                    startLocalDay: oldTrip.startLocalDay,
                    endLocalDay: oldEndLocalDay
                  )
            else {
                throw JournalServiceError.invalidTripRange
            }

            try validateTripRange(
                in: db,
                candidate: TripValidationCandidate(
                    id: oldTrip.id,
                    startLocalDay: oldTrip.startLocalDay,
                    endLocalDay: oldEndLocalDay
                )
            )

            let timestamp = now()
            try Trip.find(oldTrip.id).update {
                $0.endLocalDay = #bind(oldEndLocalDay)
                $0.closedAt = #bind(timestamp)
                $0.updatedAt = #bind(timestamp)
            }
            .execute(db)

            try validateTripRange(
                in: db,
                candidate: TripValidationCandidate(
                    id: nil,
                    startLocalDay: startLocalDay,
                    endLocalDay: nil
                )
            )

            let newTripID = UUID()
            try Trip.insert {
                Trip.Draft(
                    id: newTripID,
                    blogID: activeBlog.id,
                    title: title,
                    description: description,
                    startLocalDay: startLocalDay,
                    endLocalDay: nil,
                    heroImageAssetID: nil,
                    createdAt: timestamp,
                    updatedAt: timestamp,
                    closedAt: nil,
                    deletedAt: nil
                )
            }
            .execute(db)
            return newTripID
        }
    }

    func deleteTrip(id: Trip.ID) throws {
        try database.write { db in
            let activeBlog = try requireActiveBlog(in: db)
            let trip = try Trip.find(db, key: id)
            guard trip.blogID == activeBlog.id else {
                throw JournalServiceError.inactiveBlogMutation
            }
            let timestamp = now()
            try Trip.find(id).update {
                $0.deletedAt = #bind(timestamp)
                $0.updatedAt = #bind(timestamp)
            }
            .execute(db)
        }
    }

    @discardableResult
    func createBlogItem(
        blogText: String,
        date: Date,
        timeZoneIdentifier: String?,
        photos: [BlogItemPhotoAssetDraft] = [],
        latitude: Double? = nil,
        longitude: Double? = nil,
        showElevation: Bool? = nil,
        showMap: Bool = false,
        locationName: String? = nil,
        countryCode: String? = nil
    ) throws -> BlogItem.ID {
        let trimmedText = blogText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty || !photos.isEmpty || showMap else {
            throw JournalServiceError.emptyBlogItem
        }
        let preparedPhotos = try photos.map { draft in
            (draft, try prepareMediaAsset(from: draft))
        }
        let timestamp = now()
        let id = UUID()
        do {
            try database.write { db in
                let blog = try requireActiveBlog(in: db)
                guard let blogger = try selectedBlogger(in: db, blogID: blog.id) else {
                    throw JournalCreationError.missingWorkspace
                }
                // Selection order defines the post's initial metadata. Reordering the
                // filmstrip later changes only how photos are presented.
                let firstPhoto = photos.first
                let resolvedTimeZone = firstPhoto?.timeZoneIdentifier ?? timeZoneIdentifier
                let itemDate = PostMapContent.creationDate(
                    date: firstPhoto?.photoDate ?? date, timeZoneIdentifier: resolvedTimeZone,
                    isMapOnly: showMap && trimmedText.isEmpty && photos.isEmpty
                        && latitude == nil && longitude == nil
                )
                try BlogItem.insert {
                    BlogItem.Draft(
                        id: id,
                        blogID: blog.id,
                        authorID: blogger.id,
                        blogText: trimmedText.isEmpty ? nil : trimmedText,
                        createdAt: timestamp,
                        updatedAt: timestamp,
                        itemDate: itemDate,
                        itemTimeZoneIdentifier: resolvedTimeZone,
                        localDay: localDay(for: itemDate, timeZoneIdentifier: resolvedTimeZone),
                        latitude: firstPhoto?.latitude ?? latitude,
                        longitude: firstPhoto?.longitude ?? longitude,
                        altitude: firstPhoto?.altitude.map(AltitudeValue.normalized),
                        showElevation: showElevation ?? Self.shouldShowElevation(altitude: firstPhoto?.altitude),
                        showMap: showMap,
                        locationName: firstPhoto?.locationName ?? locationName,
                        countryCode: firstPhoto?.countryCode ?? countryCode,
                        deletedAt: nil
                    )
                }
                .execute(db)
                for (sortOrder, (draft, prepared)) in preparedPhotos.enumerated() {
                    try insertPhoto(
                        draft: draft,
                        prepared: prepared,
                        blog: blog,
                        blogger: blogger,
                        blogItemID: id,
                        sortOrder: sortOrder,
                        timestamp: timestamp,
                        in: db
                    )
                }
            }
        } catch {
            removeNewMediaFiles(preparedPhotos.map(\.1))
            throw error
        }
        AppTelemetry.record(
            "Blog item created",
            category: "journal.mutation",
            data: ["photo_count": photos.count]
        )
        return id
    }

    private static func shouldShowElevation(altitude: Double?) -> Bool {
        guard let altitude else { return false }
        return altitude > 800 && altitude.isFinite
    }

    func updateBlogItem(_ request: BlogItemUpdateRequest) throws {
        let trimmedText = request.blogText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty || !request.photos.isEmpty || request.showMap else {
            throw JournalServiceError.emptyBlogItem
        }
        let additions = request.photos.compactMap { update -> BlogItemPhotoAssetDraft? in
            guard case .added(let draft) = update else { return nil }
            return draft
        }
        let preparedAdditions = try additions.map { draft in
            (draft, try prepareMediaAsset(from: draft))
        }
        var candidateAssets: [MediaAsset] = []
        var orphanedAssets: [MediaAsset] = []
        do {
            try database.write { db in
                let blog = try requireActiveBlog(in: db)
                guard let blogger = try selectedBlogger(in: db, blogID: blog.id) else {
                    throw JournalCreationError.missingWorkspace
                }
                let item = try BlogItem.find(db, key: request.id)
                guard item.blogID == blog.id else {
                    throw JournalServiceError.inactiveBlogMutation
                }
                let existingPhotos = try PhotoItem
                    .where { $0.blogItemID.eq(item.id) }
                    .fetchAll(db)
                let retainedDisplays = request.photos.compactMap { update -> PhotoItemDisplay? in
                    guard case .existing(let display) = update else { return nil }
                    return display
                }
                let retainedIDs = Set(retainedDisplays.map(\.id))
                guard retainedIDs.isSubset(of: Set(existingPhotos.map(\.id))) else {
                    throw JournalServiceError.inactiveBlogMutation
                }
                for (sortOrder, update) in request.photos.enumerated() {
                    guard case .existing(let display) = update else { continue }
                    try PhotoItem.find(display.id).update {
                        $0.photoCaption = #bind(display.caption.trimmingCharacters(in: .whitespacesAndNewlines))
                        $0.photoDate = #bind(display.date)
                        $0.sortOrder = #bind(sortOrder)
                        $0.updatedAt = #bind(now())
                    }
                    .execute(db)
                }
                for photo in existingPhotos where !retainedIDs.contains(photo.id) {
                    if let asset = try MediaAsset.find(photo.mediaAssetID).fetchOne(db) {
                        candidateAssets.append(asset)
                    }
                    try PhotoItem.find(photo.id).delete().execute(db)
                }
                let addedSortOrders = request.photos.enumerated().compactMap { index, update -> Int? in
                    if case .added = update { return index }
                    return nil
                }
                for ((draft, prepared), sortOrder) in zip(preparedAdditions, addedSortOrders) {
                    try insertPhoto(
                        draft: draft,
                        prepared: prepared,
                        blog: blog,
                        blogger: blogger,
                        blogItemID: item.id,
                        sortOrder: sortOrder,
                        timestamp: now(),
                        in: db
                    )
                }
                let replacingOnlyPhoto = existingPhotos.count == 1
                    && retainedIDs.isEmpty
                    && additions.count == 1
                let resolvedDate = replacingOnlyPhoto ? additions[0].photoDate : request.date
                let replacement = replacingOnlyPhoto ? additions[0] : nil
                let resolvedTimeZone = replacement?.timeZoneIdentifier ?? item.itemTimeZoneIdentifier
                let editedAt = now()
                try BlogItem.find(item.id).update {
                    $0.blogText = #bind(trimmedText.isEmpty ? nil : trimmedText)
                    $0.itemDate = #bind(resolvedDate)
                    $0.itemTimeZoneIdentifier = #bind(resolvedTimeZone)
                    $0.localDay = #bind(localDay(for: resolvedDate, timeZoneIdentifier: resolvedTimeZone))
                    $0.locationName = #bind(replacement?.locationName ?? request.location)
                    $0.latitude = #bind(replacement?.latitude ?? request.latitude ?? item.latitude)
                    $0.longitude = #bind(replacement?.longitude ?? request.longitude ?? item.longitude)
                    $0.altitude = #bind((replacement?.altitude ?? request.altitude).map(AltitudeValue.normalized))
                    $0.showElevation = #bind(request.showElevation)
                    $0.showMap = #bind(request.showMap)
                    $0.countryCode = #bind(replacement?.countryCode ?? item.countryCode)
                    $0.weatherTemperatureCelsius = #bind(
                        request.temperatureCelsius.map(TemperatureValue.normalized)
                    )
                    $0.weatherConditionCode = #bind(request.weatherCondition)
                    $0.updatedAt = #bind(editedAt)
                    $0.lastEditorID = #bind(blogger.id)
                    $0.lastEditedAt = #bind(editedAt)
                }
                .execute(db)
                orphanedAssets = try deleteUnreferencedAssets(candidateAssets, in: db)
            }
        } catch {
            removeNewMediaFiles(preparedAdditions.map(\.1))
            throw error
        }
        removeMediaFiles(orphanedAssets)
        AppTelemetry.record(
            "Blog item updated",
            category: "journal.mutation",
            data: ["photo_count": request.photos.count]
        )
    }

    func updateBlogItemText(id: BlogItem.ID, blogText: String) throws {
        let trimmedText = blogText.trimmingCharacters(in: .whitespacesAndNewlines)
        try database.write { db in
            let blog = try requireActiveBlog(in: db)
            guard let blogger = try selectedBlogger(in: db, blogID: blog.id) else {
                throw JournalCreationError.missingWorkspace
            }
            let item = try BlogItem.find(db, key: id)
            guard item.blogID == blog.id else {
                throw JournalServiceError.inactiveBlogMutation
            }
            let hasPhotos = try PhotoItem.where { $0.blogItemID.eq(item.id) }.fetchCount(db) > 0
            guard !trimmedText.isEmpty || hasPhotos || item.showMap else {
                throw JournalServiceError.emptyBlogItem
            }
            let editedAt = now()
            try BlogItem.find(item.id).update {
                $0.blogText = #bind(trimmedText.isEmpty ? nil : trimmedText)
                $0.updatedAt = #bind(editedAt)
                $0.lastEditorID = #bind(blogger.id)
                $0.lastEditedAt = #bind(editedAt)
            }
            .execute(db)
        }
        AppTelemetry.record("Blog item text updated", category: "journal.mutation")
    }

    func changePublication(id: BlogItem.ID, action: WebsitePublishingService.EntryAction) async throws -> Bool {
        let item = try await database.read { db in
            let item = try BlogItem.find(db, key: id)
            guard item.blogID == (try requireActiveBlog(in: db)).id, item.deletedAt == nil else {
                throw JournalServiceError.inactiveBlogMutation
            }
            return item
        }
        let websiteStore = WebsiteSettingsStore(database: database)
        let settings = try await websiteStore.load(for: item.blogID)
        guard let connection = try settings.connection() else {
            throw WebsitePublishingError.message("Enter the server address and publishing key in Settings → Configure web server.")
        }
        let display: BlogItemDisplay? = action == .withdraw || action == .check ? nil : try await database.read { db in
            let photos = try PhotoItem.where { $0.blogItemID.eq(id) }.order { ($0.sortOrder, $0.id) }.fetchAll(db)
            let assets = try MediaAsset.where { $0.id.in(photos.map(\.mediaAssetID)) }.fetchAll(db)
            let authors = try Blogger.where { $0.blogID.eq(item.blogID) }.fetchAll(db)
            return makeDisplayItem(item, photoItems: photos,
                                   bloggersByID: Dictionary(uniqueKeysWithValues: authors.map { ($0.id, $0) }),
                                   mediaByID: Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) }),
                                   isShared: false, isBlogItemUploaded: true, uploadedPhotoItemIDs: [])
        }
        // A timeout can follow a successful commit. Keep uncertain entries
        // available for reconciliation, including after the app is restarted.
        try await database.write { db in
            try BlogItem.find(id).update {
                $0.publicationUnconfirmed = true
                $0.updatedAt = #bind(now())
            }.execute(db)
        }
        let confirmed = try await WebsitePublishingService(configuration: connection).changeEntry(
            action, id: id, blogID: item.blogID, settings: settings, item: display, store: websiteStore
        )
        try await database.write { db in
            try BlogItem.find(id).update {
                $0.isPublished = #bind(confirmed)
                $0.publicationUnconfirmed = false
                $0.updatedAt = #bind(now())
            }.execute(db)
        }
        return confirmed
    }

    func refreshPublicationIfNeeded(id: BlogItem.ID, deleting: Bool = false) async throws {
        let needsUpdate = try await database.read { db in
            let item = try BlogItem.find(db, key: id)
            return item.isPublished || item.publicationUnconfirmed
        }
        guard needsUpdate else { return }
        do {
            _ = try await changePublication(id: id, action: deleting ? .withdraw : .edit)
        } catch {
            let status = deleting ? "Still published. The entry was kept. Retry deletion to withdraw it."
                                  : "Your edit is saved. The previous version may still be on the website. Retry from the entry details."
            throw WebsitePublishingError.message("\(status) \(error.localizedDescription)")
        }
    }

    func deleteBlogItem(id: BlogItem.ID) throws {
        try database.write { db in
            let blog = try requireActiveBlog(in: db)
            let item = try BlogItem.find(db, key: id)
            guard item.blogID == blog.id else {
                throw JournalServiceError.inactiveBlogMutation
            }
            let timestamp = now()
            guard !item.isPublished && !item.publicationUnconfirmed else {
                throw WebsitePublishingError.message("Still published. Withdraw this entry before deleting it.")
            }
            try BlogItem.find(id).update {
                $0.deletedAt = #bind(timestamp)
                $0.updatedAt = #bind(timestamp)
            }
            .execute(db)
        }
        AppTelemetry.record("Blog item deleted", category: "journal.mutation")
    }

    func recoverBlogItem(id: BlogItem.ID) throws {
        try database.write { db in
            let blog = try requireActiveBlog(in: db)
            let item = try BlogItem.find(db, key: id)
            guard item.blogID == blog.id else { throw JournalServiceError.inactiveBlogMutation }
            guard item.deletedAt != nil else { throw JournalServiceError.blogItemNotDeleted }
            try BlogItem.find(id).update {
                $0.deletedAt = #bind(Date?.none)
                $0.updatedAt = #bind(now())
            }.execute(db)
        }
    }

    func permanentlyDeleteBlogItem(id: BlogItem.ID) throws {
        var orphanedAssets: [MediaAsset] = []
        try database.write { db in
            let blog = try requireActiveBlog(in: db)
            let item = try BlogItem.find(db, key: id)
            guard item.blogID == blog.id else { throw JournalServiceError.inactiveBlogMutation }
            guard item.deletedAt != nil else { throw JournalServiceError.blogItemNotDeleted }
            let photos = try PhotoItem.where { $0.blogItemID.eq(id) }.fetchAll(db)
            var candidateAssets: [MediaAsset] = []
            for photo in photos {
                if let asset = try MediaAsset.find(photo.mediaAssetID).fetchOne(db) {
                    candidateAssets.append(asset)
                }
                try PhotoItem.find(photo.id).delete().execute(db)
            }
            try BlogItem.find(id).delete().execute(db)
            orphanedAssets = try deleteUnreferencedAssets(candidateAssets, in: db)
        }
        removeMediaFiles(orphanedAssets)
    }

    func makeBlankBlogItemDraft(after source: BlogItemDisplay) throws -> BlogItemDisplay {
        let sourceLocalDay = localDay(
            for: source.date,
            timeZoneIdentifier: source.timeZoneIdentifier
        )
        let (author, nextItemDate) = try database.read { db in
            let blog = try requireActiveBlog(in: db)
            guard let blogger = try selectedBlogger(in: db, blogID: blog.id) else {
                throw JournalCreationError.missingWorkspace
            }
            let nextItemDate = try BlogItem
                .where { $0.blogID.eq(blog.id) }
                .where { $0.localDay.eq(sourceLocalDay) }
                .where { !$0.deletedAt.isNot(nil) }
                .fetchAll(db)
                .map(\.itemDate)
                .filter { $0 > source.date }
                .min()
            return (blogger.displayName, nextItemDate)
        }

        return BlogItemDisplay(
            id: UUID(),
            author: author,
            date: blankBlogItemDate(after: source, nextItemDate: nextItemDate),
            timeZoneIdentifier: source.timeZoneIdentifier ?? TimeZone.autoupdatingCurrent.identifier,
            blogText: "",
            location: "",
            weather: WeatherDisplay(),
            photos: [],
            syncStatus: .storedLocally
        )
    }

    private func blankBlogItemDate(
        after source: BlogItemDisplay,
        nextItemDate: Date?
    ) -> Date {
        if let nextItemDate {
            return source.date.addingTimeInterval(nextItemDate.timeIntervalSince(source.date) / 2)
        }

        let fiveMinutesLater = source.date.addingTimeInterval(5 * 60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = source.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
        guard let midnight = calendar.dateInterval(of: .day, for: source.date)?.end,
              fiveMinutesLater >= midnight else {
            return fiveMinutesLater
        }
        return source.date.addingTimeInterval(midnight.timeIntervalSince(source.date) / 2)
    }

    func captureWeather(for id: BlogItem.ID) async {
        do {
            let location = try await locationProvider.currentLocation()
            async let placeName = placeNameProvider.placeName(for: location)
            async let weather = weatherProvider.currentWeather(for: location)
            try await persistWeatherEnrichment(
                for: id,
                location: location,
                placeName: placeName,
                weather: weather
            )
        } catch {
            AppTelemetry.log(
                "Weather enrichment failed",
                category: "weather.enrichment",
                level: .warning,
                error: error
            )
        }
    }

    func captureHistoricalWeather(
        for id: BlogItem.ID,
        date: Date,
        latitude: Double,
        longitude: Double,
        locationName: String
    ) async {
        let location = WeatherLocation(latitude: latitude, longitude: longitude)
        do {
            let weather = try await historicalWeather(for: location, near: date)
            try await persistWeatherEnrichment(
                for: id,
                location: location,
                placeName: locationName,
                weather: weather
            )
        } catch {
            AppTelemetry.log(
                "Historical weather enrichment failed",
                category: "weather.enrichment",
                level: .warning,
                error: error
            )
        }
    }

    func capturePlaceName(for id: BlogItem.ID, location: WeatherLocation) async {
        do {
            let placeName = try await placeNameProvider.placeName(for: location)
            try await database.write { db in
                try BlogItem.find(id).update {
                    $0.locationName = #bind(placeName)
                    $0.updatedAt = #bind(now())
                }
                .execute(db)
            }
        } catch {
            AppTelemetry.log(
                "Place-name enrichment failed",
                category: "location.enrichment",
                level: .warning,
                error: error
            )
        }
    }

    private func makeDisplayTrip(_ trip: Trip, items: [BlogItemDisplay]) -> TripDisplay {
        TripDisplay(
            id: trip.id,
            kind: .trip,
            title: trip.title,
            description: trip.description,
            startLocalDay: trip.startLocalDay,
            endLocalDay: trip.endLocalDay,
            closedAt: trip.closedAt,
            days: displayDays(from: items, newestFirst: trip.endLocalDay == nil)
        )
    }

    private func makeUnassignedDisplay(items: [BlogItemDisplay]) -> TripDisplay {
        let days = displayDays(from: items, newestFirst: true)
        return TripDisplay(
            id: TripDisplay.unassignedID,
            kind: .unassigned,
            title: "Unassigned",
            startLocalDay: days.last?.localDay ?? "",
            endLocalDay: days.first?.localDay,
            days: days
        )
    }

    private func displayDays(
        from items: [BlogItemDisplay],
        newestFirst: Bool
    ) -> [DayPostDisplay] {
        let byDay = Dictionary(grouping: items) {
            localDay(for: $0.date, timeZoneIdentifier: $0.timeZoneIdentifier)
        }
        let sortedDays = byDay.keys.sorted()
        var previousLocation: String?
        let days: [DayPostDisplay] = sortedDays.compactMap { localDay in
            guard let dayItems = byDay[localDay], !dayItems.isEmpty else { return nil }
            let items = dayItems.sorted(by: { lhs, rhs in
                if lhs.date != rhs.date { return newestFirst ? lhs.date > rhs.date : lhs.date < rhs.date }
                return lhs.id.uuidString < rhs.id.uuidString
            })
            let chronological = dayItems.sorted(by: { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.id.uuidString < rhs.id.uuidString
            })
            guard let first = items.first else { return nil }
            let route = route(for: chronological, startingAt: previousLocation)
            previousLocation = route.last
            return DayPostDisplay(
                id: first.id,
                date: first.date,
                localDay: localDay,
                route: route,
                blogItems: items
            )
        }
        return newestFirst ? Array(days.reversed()) : days
    }

    private func makeDisplayItem(
        _ item: BlogItem,
        photoItems: [PhotoItem],
        bloggersByID: [Blogger.ID: Blogger],
        mediaByID: [MediaAsset.ID: MediaAsset],
        isShared: Bool,
        isBlogItemUploaded: Bool,
        uploadedPhotoItemIDs: Set<PhotoItem.ID>
    ) -> BlogItemDisplay {
        var dependencies: [SyncDependencyState] = [isBlogItemUploaded ? .synced : .pending]
        var displays: [PhotoItemDisplay] = []
        for photoItem in photoItems.sorted(by: photoItemSort) {
            guard let media = mediaByID[photoItem.mediaAssetID] else {
                dependencies.append(.failed)
                displays.append(
                    PhotoItemDisplay(
                        id: photoItem.id,
                        date: photoItem.photoDate,
                        caption: photoItem.photoCaption ?? "",
                        availability: .unavailable
                    )
                )
                continue
            }
            let localPath = resolveExistingLocalImagePath(for: media)
                ?? resolveExistingCacheImagePath(for: media)
            let palette: JournalPalette? = localPath == nil
                ? JournalPalette(rawValue: (media.filename as NSString).deletingPathExtension)
                : nil
            let availability: BlogItemPhotoAvailability
            if let photoAvailabilityOverride {
                availability = photoAvailabilityOverride
            } else if localPath != nil {
                availability = .available
            } else if media.externalSyncState != .failed {
                availability = .downloading
            } else if palette != nil {
                availability = .none
            } else {
                availability = .unavailable
            }
            let photoRecordState: SyncDependencyState = uploadedPhotoItemIDs.contains(photoItem.id)
                ? .synced : .pending
            dependencies.append(photoRecordState)
            if localPath != nil || media.cloudAssetIdentifier?.isEmpty == false {
                dependencies.append(media.externalSyncState)
            }
            displays.append(
                PhotoItemDisplay(
                    id: photoItem.id,
                    date: photoItem.photoDate,
                    caption: photoItem.photoCaption ?? "",
                        availability: availability,
                        localImagePath: localPath,
                        pixelWidth: media.pixelWidth,
                        pixelHeight: media.pixelHeight,
                        palette: palette
                )
            )
        }
        let aggregate = dependencies.reduce(SyncDependencyState.notRequired) { result, state in
            if result == .failed || state == .failed { return .failed }
            if result == .pending || state == .pending { return .pending }
            if result == .synced || state == .synced { return .synced }
            return .notRequired
        }
        let syncStatus = syncStatusOverride ?? BlogItemSyncStatus.resolve(
            record: aggregate,
            media: aggregate,
            isShared: isShared
        )
        let conditionCode = item.weatherConditionCode
        var display = BlogItemDisplay(
            id: item.id,
            author: bloggersByID[item.authorID]?.displayName ?? BootstrapDefaults.bloggerDisplayName,
            lastEditor: item.lastEditorID.flatMap { bloggersByID[$0]?.displayName },
            date: item.itemDate,
            createdAt: item.createdAt,
            lastEditedAt: item.lastEditedAt,
            timeZoneIdentifier: item.itemTimeZoneIdentifier,
            blogText: item.blogText ?? "",
            location: item.locationName ?? "",
            countryCode: item.countryCode,
            latitude: item.latitude,
            longitude: item.longitude,
            altitude: item.altitude,
            showElevation: item.showElevation,
            showMap: item.showMap,
            weather: WeatherDisplay(
                temperatureCelsius: item.weatherTemperatureCelsius.map(TemperatureValue.normalized),
                conditionCode: conditionCode,
                condition: conditionCode.map(WeatherConditionCatalog.description(for:)),
                systemImage: conditionCode.map(WeatherConditionCatalog.systemImage(for:))
            ),
            photos: displays,
            syncStatus: syncStatus
        )
        display.isPublished = item.isPublished
        display.publicationUnconfirmed = item.publicationUnconfirmed
        return display
    }

    private func prepareMediaAsset(from draft: BlogItemPhotoAssetDraft) throws -> PreparedMediaAsset {
        guard let imageData = draft.imageData else {
            throw JournalCreationError.missingPhotoData
        }
        let contentHash = SHA256.hash(data: imageData)
            .map { String(format: "%02x", $0) }
            .joined()
        let filename = "\(contentHash).\(MediaStoragePaths.preferredFileExtension(for: draft.mimeType))"
        let mediaURL = mediaDirectoryURL.appendingPathComponent(filename)
        try fileManager.createDirectory(at: mediaDirectoryURL, withIntermediateDirectories: true)
        let createdOriginal = !fileManager.fileExists(atPath: mediaURL.path)
        if createdOriginal {
            try imageData.write(to: mediaURL, options: .atomic)
        }
        return PreparedMediaAsset(
            id: UUID(),
            storedFilename: filename,
            mimeType: draft.mimeType,
            photoLibraryAssetIdentifier: draft.photoLibraryAssetIdentifier,
            contentHash: contentHash,
            createdOriginal: createdOriginal,
            mediaURL: mediaURL
        )
    }

    private func insertPhoto(
        draft: BlogItemPhotoAssetDraft,
        prepared: PreparedMediaAsset,
        blog: Blog,
        blogger: Blogger,
        blogItemID: BlogItem.ID,
        sortOrder: Int,
        timestamp: Date,
        in db: Database
    ) throws {
        try MediaAsset.insert {
            prepared.draft(
                id: prepared.id,
                blogID: blog.id,
                createdAt: timestamp,
                pixelWidth: draft.pixelWidth,
                pixelHeight: draft.pixelHeight,
                photoLibraryAssetUploaderID: draft.photoLibraryAssetIdentifier == nil ? nil : blogger.id
            )
        }
        .execute(db)
        let trimmedCaption = draft.photoCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        try PhotoItem.insert {
            PhotoItem.Draft(
                id: UUID(),
                blogID: blog.id,
                blogItemID: blogItemID,
                mediaAssetID: prepared.id,
                photoCaption: trimmedCaption.isEmpty ? nil : trimmedCaption,
                photoDate: draft.photoDate,
                sortOrder: sortOrder,
                createdAt: timestamp,
                updatedAt: timestamp
            )
        }
        .execute(db)
    }

    private func deleteUnreferencedAssets(
        _ candidates: [MediaAsset],
        in db: Database
    ) throws -> [MediaAsset] {
        var deleted: [MediaAsset] = []
        for asset in candidates {
            let photoReferenceCount = try PhotoItem
                .where { $0.mediaAssetID.eq(asset.id) }
                .fetchCount(db)
            let tripReferenceCount = try Trip
                .where { $0.heroImageAssetID.eq(asset.id) }
                .where { !$0.deletedAt.isNot(nil) }
                .fetchCount(db)
            if photoReferenceCount == 0 && tripReferenceCount == 0 {
                try MediaAsset.find(asset.id).delete().execute(db)
                let sharedFileCount = try MediaAsset
                    .where { $0.filename.eq(asset.filename) }
                    .fetchCount(db)
                if sharedFileCount == 0 {
                    deleted.append(asset)
                }
            }
        }
        return deleted
    }

    private func removeNewMediaFiles(_ prepared: [PreparedMediaAsset]) {
        for asset in prepared where asset.createdOriginal {
            mediaFileCleanup.removeItem(at: asset.mediaURL)
        }
    }

    private func removeMediaFiles(_ assets: [MediaAsset]) {
        for asset in assets {
            mediaFileCleanup.removeItem(at: durableMediaURL(for: asset))
            mediaFileCleanup.removeItem(at: cacheMediaURL(for: asset))
        }
    }

    private func photoItemSort(_ lhs: PhotoItem, _ rhs: PhotoItem) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private func selectedBlog(in db: Database) throws -> Blog? {
        try requireActiveBlog(in: db)
    }

    private func selectedBlogger(in db: Database, blogID: Blog.ID?) throws -> Blogger? {
        guard let blogID else { return nil }
        if let bloggerID {
            let blogger = try Blogger.find(bloggerID).fetchOne(db)
            guard blogger?.blogID == blogID else { throw JournalServiceError.inactiveBlogger }
            return blogger
        }
        return try Blogger
            .where { $0.blogID.eq(blogID) }
            .order { ($0.createdAt, $0.id) }
            .fetchOne(db)
    }

    private func requireActiveBlog(in db: Database) throws -> Blog {
        let workspaceBlogID = try AppWorkspace
            .find(AppWorkspace.singletonID)
            .select(\.activeBlogID)
            .fetchOne(db) ?? nil
        let oldestBlogID = try Blog.order { ($0.createdAt, $0.id) }.select(\.id).fetchOne(db)
        let activeBlogID = workspaceBlogID ?? blogID ?? oldestBlogID
        guard let activeBlogID, let blog = try Blog.find(activeBlogID).fetchOne(db) else {
            throw JournalServiceError.missingBlog
        }
        guard self.blogID == nil || self.blogID == activeBlogID else {
            throw JournalServiceError.inactiveBlogMutation
        }
        if let bloggerID {
            guard let blogger = try Blogger.find(bloggerID).fetchOne(db), blogger.blogID == blog.id else {
                throw JournalServiceError.inactiveBlogger
            }
        }
        return blog
    }

    private func validateTripRange(
        in db: Database,
        candidate: TripValidationCandidate
    ) throws {
        let blog = try requireActiveBlog(in: db)
        let trips = try Trip
            .where { $0.blogID.eq(blog.id) }
            .where { !$0.deletedAt.isNot(nil) }
            .fetchAll(db)
            .map {
                TripValidationCandidate(
                    id: $0.id,
                    startLocalDay: $0.startLocalDay,
                    endLocalDay: $0.endLocalDay
                )
            }
        switch TripValidation.validate(
            candidate: candidate,
            against: trips,
            todayLocalDay: localDay(for: now(), timeZoneIdentifier: nil)
        ) {
        case .valid:
            return
        case .overlapsAnotherTrip:
            throw JournalServiceError.overlapsAnotherTrip
        case .multipleOpenTrips:
            throw JournalServiceError.multipleOpenTrips
        }
    }

    private func isValidTripRange(startLocalDay: String, endLocalDay: String?) -> Bool {
        guard localDayDate(startLocalDay) != nil else { return false }
        guard let endLocalDay else { return true }
        return localDayDate(endLocalDay) != nil && startLocalDay <= endLocalDay
    }

    private func previousLocalDay(before localDay: String) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        guard let date = localDayDate(localDay, calendar: calendar),
              let previousDate = calendar.date(byAdding: .day, value: -1, to: date) else {
            return nil
        }
        return JournalDayProgress.localDay(from: previousDate, calendar: calendar)
    }

    private func localDayDate(
        _ localDay: String,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Date? {
        var calendar = calendar
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let parts = localDay.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              JournalDayProgress.localDay(from: date, calendar: calendar) == localDay else {
            return nil
        }
        return date
    }

    private func fetchWeatherCapture() async throws -> WeatherCapture {
        let location = try await locationProvider.currentLocation()
        return try await weatherProvider.currentWeather(for: location)
    }

    private func persistWeatherEnrichment(
        for id: BlogItem.ID,
        location: WeatherLocation,
        placeName: String?,
        weather: WeatherCapture?
    ) async throws {
        try await database.write { db in
            try BlogItem.find(id).update {
                $0.latitude = #bind(location.latitude)
                $0.longitude = #bind(location.longitude)
                $0.locationName = #bind(placeName)
                $0.weatherTemperatureCelsius = #bind(weather.map { Double($0.temperatureCelsius) })
                $0.weatherConditionCode = #bind(weather?.conditionCode)
                $0.updatedAt = #bind(now())
            }
            .execute(db)
        }
    }

    private func resolveExistingLocalImagePath(for mediaAsset: MediaAsset) -> String? {
        let canonicalPath = durableMediaURL(for: mediaAsset).path
        if isReadableRegularFile(atPath: canonicalPath) { return canonicalPath }
        guard let storedPath = mediaAsset.localOriginalPath else { return nil }
        let storedURL = URL(fileURLWithPath: storedPath)
        let resolvedURL = storedPath.hasPrefix("/")
            ? storedURL
            : mediaDirectoryURL.appendingPathComponent(storedPath)
        if isContainedInMediaDirectory(path: resolvedURL.path),
           isReadableRegularFile(atPath: resolvedURL.path) {
            return resolvedURL.path
        }
        let recoveredURL = mediaDirectoryURL.appendingPathComponent(storedURL.lastPathComponent)
        return isReadableRegularFile(atPath: recoveredURL.path) ? recoveredURL.path : nil
    }

    private func resolveExistingCacheImagePath(for mediaAsset: MediaAsset) -> String? {
        let path = cacheMediaURL(for: mediaAsset).path
        return isReadableRegularFile(atPath: path) ? path : nil
    }

    private func isContainedInMediaDirectory(path: String) -> Bool {
        let rootPath = mediaDirectoryURL.standardizedFileURL.path
        let candidatePath = URL(fileURLWithPath: path).standardizedFileURL.path
        return candidatePath.hasPrefix(rootPath + "/")
    }

    private func isReadableRegularFile(atPath path: String) -> Bool {
        guard fileManager.isReadableFile(atPath: path),
              let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey])
        else { return false }
        return values.isRegularFile == true
    }

    private func durableMediaURL(for mediaAsset: MediaAsset) -> URL {
        MediaStoragePaths.canonicalURL(for: mediaAsset, in: mediaDirectoryURL)
    }

    private func cacheMediaURL(for mediaAsset: MediaAsset) -> URL {
        mediaCacheDirectoryURL.appendingPathComponent(safeFilename(for: mediaAsset))
    }

    private func safeFilename(for mediaAsset: MediaAsset) -> String {
        "\(mediaAsset.contentHash ?? mediaAsset.id.uuidString).\(MediaStoragePaths.preferredFileExtension(for: mediaAsset.mimeType))"
    }

    private func route(for items: [BlogItemDisplay], startingAt location: String?) -> [String] {
        DayPostDisplay.route(for: items, startingAt: location)
    }

    private func routeLocationDisplay(for location: String?) -> String? {
        DayPostDisplay.routeLocationDisplay(for: location)
    }

    private func routeLocationKey(for location: String) -> String {
        DayPostDisplay.routeLocationKey(for: location)
    }

    private func localDay(for date: Date, timeZoneIdentifier: String?) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    static func defaultMediaDirectoryURL(fileManager: FileManager) -> URL {
        do {
            return try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("BlogItemMedia", isDirectory: true)
        } catch {
            AppTelemetry.log(
                "Application Support unavailable; using temporary media storage",
                category: "media.storage",
                level: .error,
                error: error
            )
            return fileManager.temporaryDirectory
                .appendingPathComponent("BlogItemMedia", isDirectory: true)
        }
    }

    private static func defaultMediaCacheDirectoryURL(fileManager: FileManager) -> URL {
        do {
            return try fileManager.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("BlogItemMedia", isDirectory: true)
        } catch {
            AppTelemetry.log(
                "Caches directory unavailable; using temporary media cache",
                category: "media.storage",
                level: .warning,
                error: error
            )
            return fileManager.temporaryDirectory
                .appendingPathComponent("BlogItemMedia", isDirectory: true)
        }
    }
}

private nonisolated struct PreparedMediaAsset {
    let id: MediaAsset.ID
    let storedFilename: String
    let mimeType: String
    let photoLibraryAssetIdentifier: String?
    let contentHash: String
    let createdOriginal: Bool
    let mediaURL: URL

    func draft(
        id: MediaAsset.ID,
        blogID: Blog.ID,
        createdAt: Date,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        photoLibraryAssetUploaderID: Blogger.ID? = nil
    ) -> MediaAsset.Draft {
        MediaAsset.Draft(
            id: id,
            blogID: blogID,
            localOriginalPath: storedFilename,
            photoLibraryAssetIdentifier: photoLibraryAssetIdentifier,
            photoLibraryAssetUploaderID: photoLibraryAssetUploaderID,
            contentHash: contentHash,
            filename: storedFilename,
            mimeType: mimeType,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            createdAt: createdAt,
            updatedAt: createdAt
        )
    }
}

private nonisolated struct JournalLoadSnapshot {
    let trips: [Trip]
    let bloggers: [Blogger]
    let blogItems: [BlogItem]
    let photoItems: [PhotoItem]
    let mediaAssets: [MediaAsset]
    let isShared: Bool
    let uploadedBlogItemIDs: Set<BlogItem.ID>
    let uploadedPhotoItemIDs: Set<PhotoItem.ID>
}

nonisolated struct JournalTripPartitionInput: Sendable, Equatable {
    let id: BlogItem.ID
    let localDay: String
    let sequence: Int
}

nonisolated struct JournalTripPartition: Sendable, Equatable {
    let itemIDsByTripID: [Trip.ID: [BlogItem.ID]]
    let unassignedItemIDs: [BlogItem.ID]
    let inspectedTripCount: Int
}

nonisolated enum JournalTripPartitioner {
    /// Partitions items already ordered by `localDay` against non-overlapping trips ordered by start day.
    static func partition(
        items: [JournalTripPartitionInput],
        trips: [Trip],
        referenceDay: String
    ) -> JournalTripPartition {
        var itemIDsByTripID = Dictionary(uniqueKeysWithValues: trips.map { ($0.id, [BlogItem.ID]()) })
        var unassignedItemIDs: [BlogItem.ID] = []
        var tripIndex = 0
        var inspectedTripCount = 0

        for item in items {
            while tripIndex < trips.count {
                let trip = trips[tripIndex]
                let endLocalDay = trip.endLocalDay ?? referenceDay
                guard endLocalDay < item.localDay else { break }
                tripIndex += 1
                inspectedTripCount += 1
            }

            guard tripIndex < trips.count else {
                unassignedItemIDs.append(item.id)
                continue
            }

            let trip = trips[tripIndex]
            if trip.startLocalDay <= item.localDay {
                itemIDsByTripID[trip.id, default: []].append(item.id)
            } else {
                unassignedItemIDs.append(item.id)
            }
        }

        return JournalTripPartition(
            itemIDsByTripID: itemIDsByTripID,
            unassignedItemIDs: unassignedItemIDs,
            inspectedTripCount: inspectedTripCount
        )
    }
}

enum JournalCreationError: Error {
    case missingWorkspace
    case missingPhotoData
}

enum JournalServiceError: LocalizedError, Equatable {
    case missingBlog
    case inactiveBlogMutation
    case inactiveBlogger
    case overlapsAnotherTrip
    case multipleOpenTrips
    case invalidTripRange
    case tripIsNotOpen
    case emptyBlogItem
    case blogItemNotDeleted

    var errorDescription: String? {
        switch self {
        case .missingBlog:
            "The active Blog could not be found."
        case .inactiveBlogMutation:
            "This item belongs to a Blog that is no longer active."
        case .inactiveBlogger:
            "The active Blogger does not belong to the active Blog."
        case .overlapsAnotherTrip:
            "Overlaps another trip."
        case .multipleOpenTrips:
            "There may only be one open trip."
        case .invalidTripRange:
            "The trip end date must be on or after its start date."
        case .tripIsNotOpen:
            "Only an open trip can be replaced."
        case .emptyBlogItem:
            "A post must contain text, at least one photo, or a map."
        case .blogItemNotDeleted:
            "Only a deleted post can be recovered or deleted forever."
        }
    }
}

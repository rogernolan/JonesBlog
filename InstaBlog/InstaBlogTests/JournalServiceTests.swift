import Foundation
import CoreLocation
import SQLiteData
import Testing
@testable import InstaBlog

@Suite("Database-backed journal", .serialized)
struct JournalServiceTests {
    @Test func journalSearchReturnsCompleteDaysNewestFirst() throws {
        let fixture = try JournalFixture(currentBloggerName: "HiddenAuthor")
        let date = fixture.now
        let olderDate = fixture.date("2026-12-31T12:00:00Z")
        let olderID = try fixture.service.createBlogItem(
            blogText: "Earlier stop", date: olderDate, timeZoneIdentifier: "UTC", locationName: "Café Central"
        )
        let newerID = try fixture.service.createBlogItem(
            blogText: "A café on the waterfront", date: date, timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 1, date: date, caption: "Café terrace")]
        )
        let companionID = try fixture.service.createBlogItem(
            blogText: "Evening walk", date: date.addingTimeInterval(3600), timeZoneIdentifier: "UTC"
        )
        let journal = try TripDisplay.allEntries(from: fixture.service.loadTrips())
        let oldestFirst = TripDisplay.re_sorted(journal, newestFirst: false)
        let search = try #require(JournalSearch("  CAF  "))
        let days = search.results(in: oldestFirst).days
        #expect(days.map(\.localDay) == ["2027-01-15", "2026-12-31"])
        #expect(days.map { $0.blogItems.map(\.id) } == [[newerID, companionID], [olderID]])
        #expect(days.first?.blogItems.first?.photos.first?.caption == "Café terrace")
        for term in ["waterf", "TERRACE", "central"] {
            let query = try #require(JournalSearch(term))
            #expect(query.results(in: journal).days.count == 1)
        }
        for term in ["idden", "HiddenAuthor", "January", "aterfront"] {
            let query = try #require(JournalSearch(term))
            #expect(query.results(in: journal).days.isEmpty)
        }
        #expect(JournalSearch("  ") == nil)
    }

    @Test func journalSearchTracksDatabaseChangesAndOnlyShowsTheActiveBlog() throws {
        let fixture = try JournalFixture()
        let search = try #require(JournalSearch("Ravenna"))
        func matchingItems() throws -> [BlogItem.ID] {
            let journal = try TripDisplay.allEntries(from: fixture.service.loadTrips())
            return search.results(in: journal).days.flatMap { $0.blogItems.map(\.id) }
        }
        let id = try fixture.service.createBlogItem(blogText: "Arrival", date: fixture.now, timeZoneIdentifier: "UTC")
        let otherBlog = UUID()
        let otherAuthor = UUID()
        try fixture.database.write { db in
            try Blog.insert {
                Blog.Draft(id: otherBlog, title: "Other", createdAt: .now, updatedAt: .now)
            }.execute(db)
            try Blogger.insert {
                Blogger.Draft(id: otherAuthor, blogID: otherBlog, displayName: "Guest", createdAt: .now, updatedAt: .now)
            }.execute(db)
            try BlogItem.insert {
                BlogItem.Draft(blogID: otherBlog, authorID: otherAuthor, blogText: "Ravenna", createdAt: .now,
                               updatedAt: .now, itemDate: fixture.now, localDay: "2027-01-15")
            }.execute(db)
        }
        #expect(try matchingItems().isEmpty)
        // Exercise a database write arriving outside the Journal editor, as sync does.
        try fixture.database.write { db in
            try BlogItem.find(id).update { $0.locationName = #bind("Ravenna") }.execute(db)
        }
        #expect(try matchingItems() == [id])
        try fixture.service.deleteBlogItem(id: id)
        #expect(try matchingItems().isEmpty)
    }

    @MainActor @Test(arguments: [false, true])
    func newEntryStaysSavedWhenWebsiteIsUnavailable(publishToWeb: Bool) async throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(blogText: "New entry", date: fixture.now, timeZoneIdentifier: "UTC")
        let notices = JournalActionErrorState()
        var publishAttempts = 0
        var refreshes = 0
        await notices.reportSavedEntry(placement: .unassigned, publishToWeb: publishToWeb) {
            publishAttempts += 1
            throw URLError(.notConnectedToInternet)
        } reload: {
            refreshes += 1
        }

        let entries = try await fixture.database.read { db in try BlogItem.all.fetchAll(db) }
        let saved = entries.filter { $0.blogText == "New entry" }
        #expect(saved.map(\.id) == [id])
        #expect(saved.first?.isPublished == false)
        #expect(publishAttempts == (publishToWeb ? 1 : 0))
        #expect(refreshes == (publishToWeb ? 1 : 0))
        #expect(notices.modal?.title == (publishToWeb ? "Entry Saved" : nil))
    }

    @MainActor @Test func photoSaveRequestsMediaSyncWithoutAnOpenTrip() async throws {
        let fixture = try JournalFixture()
        #expect(try fixture.service.loadCurrentTrip() == nil)
        var reloads = 0
        for date in [fixture.now, fixture.date("2026-12-24T12:00:00Z")] {
            let savedID = try await PhotoPostCaptureFlow.persistNewPost(
                using: fixture.service, blogText: "Photo", createdAt: date, timeZoneIdentifier: "UTC",
                photos: [fixture.photoDraft(byte: 1, date: date)], coordinate: nil,
                showMap: false, shouldEnrichWithCurrentWeather: false, location: "",
                onSave: { reloads += 1 }
            )
            let items = try fixture.service.loadTrips().flatMap(\.days).flatMap(\.blogItems)
            #expect(items.first { $0.id == savedID }?.photos.count == 1)
        }
        #expect(reloads == 2)
    }

    @MainActor @Test func photoCaptureSavePreservesShowMap() async throws {
        let fixture = try JournalFixture()
        let date = fixture.date("2027-01-14T14:30:00Z")
        let photo = fixture.photoDraft(byte: 1, date: date, latitude: 50.949845, longitude: 0.730295)
        let service = JournalService(
            database: fixture.database, mediaDirectoryURL: fixture.mediaURL,
            weatherProvider: CountingHistoricalWeatherProvider(),
            mediaCacheDirectoryURL: fixture.rootURL.appendingPathComponent("Cache"),
            blogID: fixture.service.blogID, bloggerID: fixture.currentBloggerID
        )
        _ = try await PhotoPostCaptureFlow.persistNewPost(
            using: service, blogText: "Map photo", createdAt: date,
            timeZoneIdentifier: "UTC", photos: [photo],
            coordinate: CLLocationCoordinate2D(latitude: 50.949845, longitude: 0.730295),
            showMap: true, shouldEnrichWithCurrentWeather: false, location: "Rye"
        )
        let items = try await fixture.database.read { db in try BlogItem.all.fetchAll(db) }
        let saved = try #require(items.first { $0.blogText == "Map photo" })
        #expect(saved.showMap)
        let displayed = try fixture.service.loadTrips().flatMap(\.days).flatMap(\.blogItems)
        #expect(displayed.first { $0.id == saved.id }?.showMap == true)
    }

    @Test func mapOnlyCreationPersistsVisibilityAndMovesOnlyFirstSaveToMidnight() throws {
        let fixture = try JournalFixture()
        let date = fixture.date("2027-01-14T14:30:00Z")
        let id = try fixture.service.createBlogItem(
            blogText: "", date: date, timeZoneIdentifier: "UTC", showMap: true
        )
        let saved = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(saved.showMap)
        #expect(saved.itemDate == fixture.date("2027-01-14T00:00:01Z"))
        #expect(saved.localDay == "2027-01-14")
        try fixture.service.updateBlogItem(BlogItemUpdateRequest(
            id: id, blogText: "", date: date, location: "", showMap: true, photos: []
        ))
        try fixture.service.updateBlogItemText(id: id, blogText: "")
        let edited = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(edited.showMap)
        #expect(edited.itemDate == date)
        let displayed = try fixture.service.loadTrips().flatMap(\.days).flatMap(\.blogItems)
        #expect(displayed.first { $0.id == id }?.showMap == true)
    }

    @Test(arguments: [false, true])
    func loadedBreadcrumbsFollowTravelForOpenAndClosedTrips(open: Bool) throws {
        let fixture = try JournalFixture()
        if open {
            try fixture.database.write { db in
                try Trip.find(fixture.tripID).update {
                    $0.endLocalDay = #bind(Optional<String>.none)
                    $0.closedAt = #bind(Optional<Date>.none)
                }.execute(db)
            }
        }
        let stops = [
            ("2027-01-14T09:00:00Z", "York"),
            ("2027-01-14T15:00:00Z", "London"),
            ("2027-01-14T16:00:00Z", ""),
            ("2027-01-15T09:00:00Z", "Paris"),
            ("2027-01-15T10:00:00Z", "Paris, France"),
            ("2027-01-15T11:00:00Z", ""),
            ("2027-01-15T12:00:00Z", "Lyon"),
            ("2027-01-15T15:00:00Z", "Paris"),
        ]
        for (timestamp, location) in stops.reversed() {
            _ = try fixture.service.createBlogItem(
                blogText: "Stop", date: fixture.date(timestamp), timeZoneIdentifier: "UTC",
                locationName: location
            )
        }
        let trip = try #require(fixture.service.loadTrips().first { $0.id == fixture.tripID })
        let days = trip.days.sorted { $0.localDay < $1.localDay }
        #expect(days.map(\.routeBreadcrumb) == ["York → London", "London → Paris → Lyon → Paris"])
        #expect(days.map { $0.blogItems.count } == [3, 5])
        #expect(trip.days.map(\.localDay) == (open ? ["2027-01-15", "2027-01-14"] : ["2027-01-14", "2027-01-15"]))
        for newestFirst in [false, true] {
            let displayed = TripDisplay.re_sorted(trip, newestFirst: newestFirst)
            #expect(displayed.days.sorted { $0.localDay < $1.localDay }.map(\.route) == days.map(\.route))
        }
    }

    @Test func coalescesConcurrentHistoricalWeatherRequests() async throws {
        let fixture = try JournalFixture()
        let provider = CountingHistoricalWeatherProvider()
        let service = JournalService(
            database: fixture.database,
            mediaDirectoryURL: fixture.mediaURL,
            weatherProvider: provider,
            mediaCacheDirectoryURL: fixture.rootURL.appendingPathComponent("Cache"),
            blogID: fixture.service.blogID,
            bloggerID: fixture.currentBloggerID
        )
        let location = WeatherLocation(latitude: 51.0653, longitude: 0.8543)
        let date = fixture.now

        async let first = service.historicalWeather(for: location, near: date)
        async let second = service.historicalWeather(for: location, near: date)
        let results = try await (first, second)

        #expect(provider.historicalRequestCount == 1)
        #expect([results.0, results.1].compactMap { $0?.conditionCode } == ["clear", "clear"])
    }

    @Test func partitionerAssignsBoundaryDaysAndLeavesGapsUnassigned() {
        let firstTrip = trip(start: "2027-01-01", end: "2027-01-03")
        let secondTrip = trip(start: "2027-01-05", end: "2027-01-07")
        let inputs = [
            partitionInput(day: "2026-12-31"),
            partitionInput(day: "2027-01-01"),
            partitionInput(day: "2027-01-03"),
            partitionInput(day: "2027-01-04"),
            partitionInput(day: "2027-01-05"),
            partitionInput(day: "2027-01-07"),
            partitionInput(day: "2027-01-08")
        ]

        let partition = JournalTripPartitioner.partition(
            items: inputs,
            trips: [firstTrip, secondTrip],
            referenceDay: "2027-01-10"
        )

        #expect(partition.itemIDsByTripID[firstTrip.id] == [inputs[1].id, inputs[2].id])
        #expect(partition.itemIDsByTripID[secondTrip.id] == [inputs[4].id, inputs[5].id])
        #expect(partition.unassignedItemIDs == [inputs[0].id, inputs[3].id, inputs[6].id])
    }

    @Test func partitionerUsesOpenTripThroughReferenceDay() {
        let closedTrip = trip(start: "2027-01-01", end: "2027-01-03")
        let openTrip = trip(start: "2027-01-05", end: nil)
        let inputs = [
            partitionInput(day: "2027-01-03"),
            partitionInput(day: "2027-01-05"),
            partitionInput(day: "2027-01-10"),
            partitionInput(day: "2027-01-11")
        ]

        let partition = JournalTripPartitioner.partition(
            items: inputs,
            trips: [closedTrip, openTrip],
            referenceDay: "2027-01-10"
        )

        #expect(partition.itemIDsByTripID[closedTrip.id] == [inputs[0].id])
        #expect(partition.itemIDsByTripID[openTrip.id] == [inputs[1].id, inputs[2].id])
        #expect(partition.unassignedItemIDs == [inputs[3].id])
    }

    @Test func partitionerHandlesLargeSortedJournalInOnePass() {
        let trips = (0..<100).map { offset in
            trip(
                start: String(format: "%04d-01-01", 2000 + offset),
                end: String(format: "%04d-01-01", 2000 + offset)
            )
        }
        let inputs = trips.enumerated().flatMap { offset, trip in
            (0..<50).map { itemOffset in
                JournalTripPartitionInput(
                    id: UUID(),
                    localDay: trip.startLocalDay,
                    sequence: offset * 50 + itemOffset
                )
            }
        }

        let partition = JournalTripPartitioner.partition(
            items: inputs,
            trips: trips,
            referenceDay: "2200-12-31"
        )

        #expect(partition.unassignedItemIDs.isEmpty)
        #expect(partition.itemIDsByTripID.values.reduce(0) { $0 + $1.count } == inputs.count)
        #expect(partition.inspectedTripCount <= trips.count * 2)
    }

    @Test func loadingCurrentTripDoesNotIncludeHistoricalTrips() throws {
        let fixture = try JournalFixture()
        let currentDate = fixture.date("2027-02-15T12:00:00Z")
        let service = JournalService(
            database: fixture.database,
            now: { currentDate },
            mediaDirectoryURL: fixture.mediaURL,
            mediaCacheDirectoryURL: fixture.rootURL.appendingPathComponent("CurrentTripCache"),
            blogID: fixture.service.blogID,
            bloggerID: fixture.currentBloggerID
        )
        _ = try service.createTrip(
            title: "Current",
            description: "",
            startLocalDay: "2027-02-01",
            endLocalDay: nil
        )
        _ = try service.createBlogItem(
            blogText: "Current post",
            date: currentDate,
            timeZoneIdentifier: "UTC"
        )

        let loadedTrip = try service.loadCurrentTrip()
        let currentTrip = try #require(loadedTrip)

        #expect(currentTrip.title == "Current")
        #expect(currentTrip.days.flatMap(\.blogItems).map(\.blogText) == ["Current post"])
    }

    @Test func createsOnePostWithMultiplePhotosInPickerSelectionOrder() throws {
        let fixture = try JournalFixture()
        let later = fixture.photoDraft(
            byte: 0x22,
            date: fixture.date("2027-01-15T11:00:00Z"),
            caption: "Later"
        )
        let earlier = fixture.photoDraft(
            byte: 0x11,
            date: fixture.date("2027-01-15T09:00:00Z"),
            caption: "Earlier",
            timeZoneIdentifier: "Europe/Paris",
            latitude: 48.8566,
            longitude: 2.3522,
            altitude: 1_200,
            locationName: "Paris",
            countryCode: "FR"
        )

        let id = try fixture.service.createBlogItem(
            blogText: "A two-photo post",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [later, earlier]
        )

        let item = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        let photoItems = try fixture.database.read { db in
            try PhotoItem
                .where { $0.blogItemID.eq(id) }
                .order { $0.sortOrder }
                .fetchAll(db)
        }
        let displayed = try #require(fixture.service.loadTrips().first?.days.first?.blogItems.first)

        #expect(item.itemDate == later.photoDate)
        #expect(item.itemTimeZoneIdentifier == "UTC")
        #expect(item.locationName == nil)
        #expect(item.countryCode == nil)
        #expect(item.altitude == nil)
        #expect(!item.showElevation)
        #expect(photoItems.count == 2)
        #expect(photoItems.map(\.sortOrder) == [0, 1])
        #expect(displayed.id == id)
        #expect(displayed.photos.map(\.caption) == ["Later", "Earlier"])
    }

    @Test func reorderingPhotosDoesNotChangePostMetadata() throws {
        let fixture = try JournalFixture()
        let first = fixture.photoDraft(
            byte: 0x11,
            date: fixture.date("2027-01-15T11:00:00Z"),
            caption: "First"
        )
        let second = fixture.photoDraft(
            byte: 0x22,
            date: fixture.date("2027-01-15T09:00:00Z"),
            caption: "Second",
            timeZoneIdentifier: "Europe/Paris",
            latitude: 48.8566,
            longitude: 2.3522,
            altitude: 1_200,
            locationName: "Paris",
            countryCode: "FR"
        )
        let id = try fixture.service.createBlogItem(
            blogText: "A two-photo post",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [first, second]
        )
        let displayed = try fixture.displayItem(id: id)

        try fixture.service.updateBlogItem(
            fixture.updateRequest(for: displayed, photos: displayed.photos.reversed().map(BlogItemPhotoUpdate.existing))
        )

        let updated = try fixture.displayItem(id: id)
        #expect(updated.photos.map(\.caption) == ["Second", "First"])
        #expect(updated.date == first.photoDate)
        #expect(updated.location.isEmpty)
        #expect(updated.altitude == nil)
    }

    @Test func acceptsTextOnlyPostAndRejectsAContentlessPost() throws {
        let fixture = try JournalFixture()

        let id = try fixture.service.createBlogItem(
            blogText: "Text only",
            date: fixture.now,
            timeZoneIdentifier: "UTC"
        )
        let item = try fixture.database.read { db in try BlogItem.find(db, key: id) }

        #expect(item.blogText == "Text only")
        #expect(try fixture.database.read { db in try PhotoItem.fetchCount(db) } == 0)
        #expect(throws: JournalServiceError.emptyBlogItem) {
            try fixture.service.createBlogItem(
                blogText: "  ",
                date: fixture.now,
                timeZoneIdentifier: "UTC"
            )
        }
    }

    @Test func updatingPostRecordsTheCurrentBloggerAsLastEditor() throws {
        let fixture = try JournalFixture(currentBloggerName: "Jane")
        let id = try fixture.service.createBlogItem(
            blogText: "Before",
            date: fixture.now,
            timeZoneIdentifier: "UTC"
        )
        let display = try fixture.displayItem(id: id)
        var request = fixture.updateRequest(for: display, photos: [])
        request.blogText = "After"

        try fixture.service.updateBlogItem(request)

        let stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.lastEditorID == fixture.currentBloggerID)
        #expect(stored.lastEditedAt == fixture.now)
        let updatedDisplay = try fixture.displayItem(id: id)
        #expect(updatedDisplay.lastEditor == "Jane")
        #expect(updatedDisplay.lastEditedAt == fixture.now)
    }

    @Test func updatingPostPersistsElevationVisibilityForJournalDisplays() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "High country",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x31, date: fixture.now, altitude: 1_200)]
        )
        let display = try fixture.displayItem(id: id)
        var request = fixture.updateRequest(
            for: display,
            photos: display.photos.map(BlogItemPhotoUpdate.existing)
        )
        request.showElevation = true

        try fixture.service.updateBlogItem(request)

        let stored = try fixture.displayItem(id: id)
        #expect(stored.showElevation)
        #expect(stored.displayAltitude == "1,200m")
    }

    @Test func createAndUpdateStoreAltitudeAsWholeMeters() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "High country",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x31, date: fixture.now, altitude: 1_200.6)]
        )
        let created = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(created.altitude == 1_201)

        let display = try fixture.displayItem(id: id)
        var request = fixture.updateRequest(
            for: display,
            photos: display.photos.map(BlogItemPhotoUpdate.existing)
        )
        request.altitude = 840.4

        try fixture.service.updateBlogItem(request)

        let stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.altitude == 840)
    }

    @Test func blankDraftUsesCurrentBloggerInsteadOfSourceAuthor() throws {
        let fixture = try JournalFixture(currentBloggerName: "Rog")
        let source = BlogItemDisplay(
            id: UUID(),
            author: "Jane",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            blogText: "Existing entry",
            location: "",
            weather: WeatherDisplay(),
            photos: [],
            syncStatus: .synced
        )

        let draft = try fixture.service.makeBlankBlogItemDraft(after: source)

        #expect(draft.author == "Rog")
    }

    @Test func blankDraftUsesTimeHalfwayToNextBlogItem() throws {
        let fixture = try JournalFixture()
        let sourceID = try fixture.service.createBlogItem(
            blogText: "Source",
            date: fixture.date("2027-01-15T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )
        _ = try fixture.service.createBlogItem(
            blogText: "Next",
            date: fixture.date("2027-01-15T10:30:00Z"),
            timeZoneIdentifier: "UTC"
        )
        let source = try fixture.displayItem(id: sourceID)

        let draft = try fixture.service.makeBlankBlogItemDraft(after: source)

        #expect(draft.date == fixture.date("2027-01-15T10:15:00Z"))
    }

    @Test func blankDraftUsesFiveMinutesAfterLastBlogItemOfDay() throws {
        let fixture = try JournalFixture()
        let sourceID = try fixture.service.createBlogItem(
            blogText: "Last",
            date: fixture.date("2027-01-15T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )
        _ = try fixture.service.createBlogItem(
            blogText: "Tomorrow",
            date: fixture.date("2027-01-16T09:00:00Z"),
            timeZoneIdentifier: "UTC"
        )
        let source = try fixture.displayItem(id: sourceID)

        let draft = try fixture.service.makeBlankBlogItemDraft(after: source)

        #expect(draft.date == fixture.date("2027-01-15T10:05:00Z"))
    }

    @Test func blankDraftUsesTimeHalfwayToMidnightWhenFiveMinutesWouldEnterTomorrow() throws {
        let fixture = try JournalFixture()
        let sourceID = try fixture.service.createBlogItem(
            blogText: "Late",
            date: fixture.date("2027-01-15T23:58:00Z"),
            timeZoneIdentifier: "UTC"
        )
        let source = try fixture.displayItem(id: sourceID)

        let draft = try fixture.service.makeBlankBlogItemDraft(after: source)

        #expect(draft.date == fixture.date("2027-01-15T23:59:00Z"))
    }

    @Test func replacingOpenTripClosesItAndNewTripOwnsLaterEntries() throws {
        let fixture = try JournalFixture()
        try fixture.service.deleteTrip(id: fixture.tripID)
        let oldID = try fixture.service.createTrip(
            title: "Old",
            description: "",
            startLocalDay: "2027-01-01",
            endLocalDay: nil
        )
        let entryID = try fixture.service.createBlogItem(
            blogText: "New",
            date: fixture.date("2027-01-05T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )

        _ = try fixture.service.replaceOpenTrip(
            id: oldID,
            title: "New",
            description: "",
            startLocalDay: "2027-01-05"
        )

        let trips = try fixture.service.loadTrips()
        #expect(trips.first(where: { $0.id == oldID })?.endLocalDay == "2027-01-04")
        #expect(trips.first(where: { $0.title == "New" })?.days.flatMap(\.blogItems).map(\.id) == [entryID])
    }

    @Test func replacingOpenTripRollsBackWhenFinalRangesOverlap() throws {
        let fixture = try JournalFixture()
        try fixture.service.deleteTrip(id: fixture.tripID)
        let oldID = try fixture.service.createTrip(
            title: "Old",
            description: "",
            startLocalDay: "2027-01-01",
            endLocalDay: nil
        )
        _ = try fixture.service.createTrip(
            title: "Blocking",
            description: "",
            startLocalDay: "2027-01-20",
            endLocalDay: "2027-01-22"
        )

        #expect(throws: JournalServiceError.overlapsAnotherTrip) {
            _ = try fixture.service.replaceOpenTrip(
                id: oldID,
                title: "New",
                description: "",
                startLocalDay: "2027-01-20"
            )
        }

        let trips = try fixture.service.loadTrips()
        #expect(trips.filter { !$0.isUnassigned }.count == 2)
        #expect(trips.first(where: { $0.id == oldID })?.endLocalDay == nil)
        #expect(trips.contains(where: { $0.title == "New" }) == false)
    }

    @Test func endingTripPersistsTheSelectedEndDay() throws {
        let fixture = try JournalFixture()
        try fixture.database.write { db in
            try Trip.find(fixture.tripID).update {
                $0.endLocalDay = #bind(Optional<String>.none)
                $0.closedAt = #bind(Optional<Date>.none)
            }.execute(db)
        }

        try fixture.service.endTrip(id: fixture.tripID, endLocalDay: "2027-01-14")

        let stored = try fixture.database.read { db in try Trip.find(db, key: fixture.tripID) }
        #expect(stored.endLocalDay == "2027-01-14")
        #expect(stored.closedAt == fixture.now)
    }

    @Test func endingTripRejectsAnEndDayBeforeItsStart() throws {
        let fixture = try JournalFixture()
        try fixture.database.write { db in
            try Trip.find(fixture.tripID).update {
                $0.endLocalDay = #bind(Optional<String>.none)
                $0.closedAt = #bind(Optional<Date>.none)
            }.execute(db)
        }

        #expect(throws: JournalServiceError.invalidTripRange) {
            try fixture.service.endTrip(id: fixture.tripID, endLocalDay: "2026-12-31")
        }

        let stored = try fixture.database.read { db in try Trip.find(db, key: fixture.tripID) }
        #expect(stored.endLocalDay == nil)
        #expect(stored.closedAt == nil)
    }

    @Test func tripsDeriveMembershipFromBlogItemDates() throws {
        let fixture = try JournalFixture()
        _ = try fixture.service.createBlogItem(
            blogText: "Inside",
            date: fixture.date("2027-01-15T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )
        let outsideID = try fixture.service.createBlogItem(
            blogText: "Outside",
            date: fixture.date("2026-12-01T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )

        let trips = try fixture.service.loadTrips()
        let trip = try #require(trips.first { !$0.isUnassigned })
        let unassigned = try #require(trips.first { $0.isUnassigned })

        #expect(trip.days.flatMap(\.blogItems).map(\.blogText) == ["Inside"])
        #expect(unassigned.days.flatMap(\.blogItems).map(\.id) == [outsideID])
    }

    @Test func loadingUnassignedTripOnlyBuildsEntriesOutsideTrips() throws {
        let fixture = try JournalFixture()
        let insideID = try fixture.service.createBlogItem(
            blogText: "Inside",
            date: fixture.date("2027-01-15T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )
        let outsideID = try fixture.service.createBlogItem(
            blogText: "Outside",
            date: fixture.date("2026-12-01T10:00:00Z"),
            timeZoneIdentifier: "UTC"
        )

        let unassigned = try #require(try fixture.service.loadUnassignedTrip())

        #expect(unassigned.isUnassigned)
        #expect(unassigned.days.flatMap(\.blogItems).map(\.id) == [outsideID])
        #expect(unassigned.days.flatMap(\.blogItems).contains { $0.id == insideID } == false)
    }

    @Test func deletingTripLeavesItsPostsUnassigned() throws {
        let fixture = try JournalFixture()
        let itemID = try fixture.service.createBlogItem(
            blogText: "Remains",
            date: fixture.now,
            timeZoneIdentifier: "UTC"
        )

        try fixture.service.deleteTrip(id: fixture.tripID)

        let trips = try fixture.service.loadTrips()
        #expect(trips.count == 1)
        #expect(trips[0].isUnassigned)
        #expect(trips[0].days.flatMap(\.blogItems).map(\.id) == [itemID])
        let stored = try fixture.database.read { db in try BlogItem.find(db, key: itemID) }
        #expect(stored.deletedAt == nil)
    }

    @Test func removingPhotoHardDeletesItsPhotoItemAndOrphanedAsset() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "Keep one",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [
                fixture.photoDraft(byte: 0x31, date: fixture.now, caption: "Keep"),
                fixture.photoDraft(byte: 0x32, date: fixture.now.addingTimeInterval(1), caption: "Remove"),
            ]
        )
        let display = try fixture.displayItem(id: id)
        let retained = try #require(display.photos.first { $0.caption == "Keep" })
        let removed = try #require(display.photos.first { $0.caption == "Remove" })
        let removedPath = try #require(removed.localImagePath)

        try fixture.service.updateBlogItem(
            fixture.updateRequest(for: display, photos: [.existing(retained)])
        )

        #expect(try fixture.database.read { db in try PhotoItem.fetchCount(db) } == 1)
        #expect(try fixture.database.read { db in try MediaAsset.fetchCount(db) } == 1)
        #expect(!FileManager.default.fileExists(atPath: removedPath))
    }

    @Test func deletingPostKeepsContentFileUsedByAnotherMediaAsset() throws {
        let fixture = try JournalFixture()
        let sharedDraft = fixture.photoDraft(byte: 0x33, date: fixture.now)
        let firstID = try fixture.service.createBlogItem(
            blogText: "First",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [sharedDraft]
        )
        let secondID = try fixture.service.createBlogItem(
            blogText: "Second",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [sharedDraft]
        )
        let sharedPath = try #require(fixture.displayItem(id: secondID).photos.first?.localImagePath)

        try fixture.service.deleteBlogItem(id: firstID)

        #expect(FileManager.default.fileExists(atPath: sharedPath))
        #expect(try fixture.displayItem(id: secondID).photos.first?.availability == .available)
    }

    @Test func replacingOnlyPhotoAdoptsReplacementMetadata() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "Replacement",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x41, date: fixture.now)]
        )
        let display = try fixture.displayItem(id: id)
        let replacementDate = fixture.date("2026-11-05T08:30:00Z")
        let replacement = fixture.photoDraft(
            byte: 0x42,
            date: replacementDate,
            caption: "New",
            timeZoneIdentifier: "America/New_York",
            latitude: 40.7128,
            longitude: -74.006,
            locationName: "New York",
            countryCode: "US"
        )

        try fixture.service.updateBlogItem(
            fixture.updateRequest(for: display, photos: [.added(replacement)])
        )

        let stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.itemDate == replacementDate)
        #expect(stored.itemTimeZoneIdentifier == "America/New_York")
        #expect(stored.locationName == "New York")
        #expect(stored.latitude == 40.7128)
        #expect(stored.countryCode == "US")
    }

    @Test func creatingBlogItemWithMissingPhotoDataThrows() throws {
        let fixture = try JournalFixture()
        var draft = fixture.photoDraft(byte: 0x61, date: fixture.now)
        draft.imageData = nil

        #expect(throws: JournalCreationError.missingPhotoData) {
            _ = try fixture.service.createBlogItem(
                blogText: "Missing photo",
                date: fixture.now,
                timeZoneIdentifier: "UTC",
                photos: [draft]
            )
        }
    }

    @Test func textOnlyUpdateChangesOnlyTextAndPreservesWeatherPhotosAndFields() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "Original text",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x51, date: fixture.now, caption: "Kept")]
        )
        let display = try fixture.displayItem(id: id)
        let retainedPhoto = try #require(display.photos.first)
        var weatherRequest = fixture.updateRequest(
            for: display,
            photos: [.existing(retainedPhoto)]
        )
        weatherRequest.weatherCondition = "heavyRain"
        weatherRequest.temperatureCelsius = 12.5
        try fixture.service.updateBlogItem(weatherRequest)

        try fixture.service.updateBlogItemText(id: id, blogText: "New text")

        let stored = try fixture.displayItem(id: id)
        #expect(stored.blogText == "New text")
        #expect(stored.weather.conditionCode == "heavyRain")
        #expect(stored.weather.condition == "Heavy rain")
        #expect(stored.weather.systemImage == "cloud.rain.fill")
        #expect(stored.weather.temperatureCelsius == 12.5)
        #expect(stored.photos.map(\.caption) == ["Kept"])
        #expect(stored.location == display.location)
        #expect(stored.date == display.date)
    }

    @Test func deletingPostPreservesPhotosAndRecoveryRestoresPost() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "Recover me",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x50, date: fixture.now)]
        )
        let path = try #require(fixture.displayItem(id: id).photos.first?.localImagePath)

        try fixture.service.deleteBlogItem(id: id)

        #expect(try fixture.service.loadTrips().flatMap(\.days).flatMap(\.blogItems).contains { $0.id == id } == false)
        let deleted = try #require(fixture.service.loadDeletedBlogItems().first)
        #expect(deleted.id == id)
        #expect(deleted.photos.count == 1)
        #expect(FileManager.default.fileExists(atPath: path))

        try fixture.service.recoverBlogItem(id: id)

        #expect(try fixture.service.loadDeletedBlogItems().isEmpty)
        #expect(try fixture.displayItem(id: id).photos.count == 1)
    }

    @Test func deletingPostForeverHardDeletesPhotosButKeepsTripReferencedMedia() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "Hero",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x51, date: fixture.now)]
        )
        let asset = try fixture.database.read { db -> MediaAsset in
            let photo = try #require(try PhotoItem.where { $0.blogItemID.eq(id) }.fetchOne(db))
            return try MediaAsset.find(db, key: photo.mediaAssetID)
        }
        let path = fixture.mediaURL.appendingPathComponent(asset.filename).path
        try fixture.database.write { db in
            try Trip.find(fixture.tripID).update { $0.heroImageAssetID = #bind(asset.id) }.execute(db)
        }

        try fixture.service.deleteBlogItem(id: id)

        let stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.deletedAt != nil)
        #expect(try fixture.database.read { db in try PhotoItem.fetchCount(db) } == 1)

        try fixture.service.permanentlyDeleteBlogItem(id: id)

        #expect(try fixture.database.read { db in try BlogItem.find(id).fetchOne(db) } == nil)
        #expect(try fixture.database.read { db in try PhotoItem.fetchCount(db) } == 0)
        #expect(try fixture.database.read { db in try MediaAsset.fetchCount(db) } == 1)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func editingAnItemWhoseWeatherLookupFailedPreservesBlankWeather() throws {
        let fixture = try JournalFixture()
        let oldDate = fixture.date("1999-01-01T12:00:00Z")
        let id = try fixture.service.createBlogItem(
            blogText: "Old entry",
            date: oldDate,
            timeZoneIdentifier: "UTC",
            photos: [fixture.photoDraft(byte: 0x52, date: oldDate, caption: "Old photo")]
        )

        var stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.weatherTemperatureCelsius == nil)
        #expect(stored.weatherConditionCode == nil)

        let display = try fixture.displayItem(id: id)
        let retainedPhoto = try #require(display.photos.first)
        let request = fixture.updateRequest(for: display, photos: [.existing(retainedPhoto)])
        try fixture.service.updateBlogItem(request)

        stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.weatherTemperatureCelsius == nil, "Saving an edit must preserve a blank temperature when weather lookup failed")
        #expect(stored.weatherConditionCode == nil)
    }

    @Test func editingItemWithBlankWeatherCanSetWeatherOnSave() throws {
        let fixture = try JournalFixture()
        let id = try fixture.service.createBlogItem(
            blogText: "Blank weather",
            date: fixture.now,
            timeZoneIdentifier: "UTC",
            photos: []
        )
        let display = try fixture.displayItem(id: id)
        var request = fixture.updateRequest(for: display, photos: [])
        #expect(request.temperatureCelsius == nil)
        request.temperatureCelsius = 18.5
        request.weatherCondition = "partlyCloudy"
        try fixture.service.updateBlogItem(request)

        let stored = try fixture.database.read { db in try BlogItem.find(db, key: id) }
        #expect(stored.weatherTemperatureCelsius == 18.5)
        #expect(stored.weatherConditionCode == "partlyCloudy")
    }
}

private func trip(start: String, end: String?) -> Trip {
    Trip(
        id: UUID(),
        blogID: UUID(),
        title: "Test trip",
        description: "",
        startLocalDay: start,
        endLocalDay: end,
        heroImageAssetID: nil,
        createdAt: .now,
        updatedAt: .now,
        closedAt: end == nil ? nil : .now
    )
}

private func partitionInput(day: String) -> JournalTripPartitionInput {
    JournalTripPartitionInput(id: UUID(), localDay: day, sequence: 0)
}

private final class CountingHistoricalWeatherProvider: WeatherProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var historicalRequestCount: Int {
        lock.withLock { count }
    }

    func currentWeather(for location: WeatherLocation) async throws -> WeatherCapture {
        fatalError("The test only exercises historical weather.")
    }

    func weather(for location: WeatherLocation, near date: Date) async throws -> WeatherCapture? {
        lock.withLock { count += 1 }
        try await Task.sleep(for: .milliseconds(50))
        return WeatherCapture(
            latitude: location.latitude,
            longitude: location.longitude,
            temperatureCelsius: 20,
            conditionCode: "clear"
        )
    }
}

private final class JournalFixture {
    let database: any DatabaseWriter
    let now: Date
    let service: JournalService
    let rootURL: URL
    let mediaURL: URL
    let tripID: Trip.ID
    let currentBloggerID: Blogger.ID

    init(currentBloggerName: String? = nil) throws {
        let now = ISO8601DateFormatter().date(from: "2027-01-15T12:00:00Z")!
        let database = try AppDatabase.makeInMemory()
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("JournalFixture-\(UUID().uuidString)", isDirectory: true)
        let mediaURL = rootURL.appendingPathComponent("Media", isDirectory: true)
        let cacheURL = rootURL.appendingPathComponent("Cache", isDirectory: true)
        self.database = database
        self.now = now
        self.rootURL = rootURL
        self.mediaURL = mediaURL
        try FileManager.default.createDirectory(at: mediaURL, withIntermediateDirectories: true)
        let workspace = try BlogBootstrapService(database: database, now: { [now] in now }).bootstrap()
        let tripID = UUID()
        self.tripID = tripID
        try database.write { db in
            try Trip.insert {
                Trip.Draft(
                    id: tripID,
                    blogID: workspace.blog.id,
                    title: "January",
                    description: "",
                    startLocalDay: "2027-01-01",
                    endLocalDay: "2027-01-31",
                    createdAt: now,
                    updatedAt: now,
                    closedAt: now
                )
            }
            .execute(db)
        }
        let currentBloggerID: Blogger.ID
        if let currentBloggerName {
            currentBloggerID = UUID()
            try database.write { db in
                try Blogger.insert {
                    Blogger.Draft(
                        id: currentBloggerID,
                        blogID: workspace.blog.id,
                        displayName: currentBloggerName,
                        createdAt: now.addingTimeInterval(1),
                        updatedAt: now.addingTimeInterval(1)
                    )
                }.execute(db)
            }
        } else {
            currentBloggerID = workspace.blogger.id
        }
        self.currentBloggerID = currentBloggerID
        service = JournalService(
            database: database,
            now: { [now] in now },
            mediaDirectoryURL: mediaURL,
            mediaCacheDirectoryURL: cacheURL,
            blogID: workspace.blog.id,
            bloggerID: currentBloggerID
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    func photoDraft(
        byte: UInt8,
        date: Date,
        caption: String = "",
        timeZoneIdentifier: String? = "UTC",
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitude: Double? = nil,
        locationName: String? = nil,
        countryCode: String? = nil
    ) -> BlogItemPhotoAssetDraft {
        BlogItemPhotoAssetDraft(
            imageData: Data([byte]),
            mimeType: "image/jpeg",
            photoLibraryAssetIdentifier: nil,
            pixelWidth: 1,
            pixelHeight: 1,
            photoDate: date,
            photoCaption: caption,
            timeZoneIdentifier: timeZoneIdentifier,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            locationName: locationName,
            countryCode: countryCode
        )
    }

    func displayItem(id: BlogItem.ID) throws -> BlogItemDisplay {
        try #require(
            service.loadTrips()
                .flatMap(\.days)
                .flatMap(\.blogItems)
                .first { $0.id == id }
        )
    }

    func updateRequest(
        for item: BlogItemDisplay,
        photos: [BlogItemPhotoUpdate]
    ) -> BlogItemUpdateRequest {
        BlogItemUpdateRequest(
            id: item.id,
            blogText: item.blogText,
            date: item.date,
            location: item.location,
            latitude: item.latitude,
            longitude: item.longitude,
            altitude: item.altitude,
            showElevation: item.showElevation,
            temperatureCelsius: item.weather.temperatureCelsius,
            weatherCondition: item.weather.conditionCode,
            photos: photos
        )
    }
}

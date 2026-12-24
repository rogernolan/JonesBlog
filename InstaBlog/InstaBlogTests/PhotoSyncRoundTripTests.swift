import CloudKit
import Foundation
import SQLiteData
import Testing
import UIKit
@testable import InstaBlog

@Suite("Photo transfer between journals", .serialized)
struct PhotoSyncRoundTripTests {
    @Test @MainActor
    func textArrivesBeforePhoto() async throws {
        let store = TestPhotoCloud()
        let cloud = MediaAssetCloudOperations(
            fetch: { id, scope in
                #expect(scope == .privateDatabase)
                return await store.record(for: id)
            },
            save: { record, scope in
                #expect(scope == .privateDatabase)
                return await store.save(record)
            }
        )
        try await roundTrip(cloud: cloud, parent: CKRecord(recordType: "mediaAssets"))
        #expect(await store.saveCount == 1)
    }

    // Opt in explicitly. Never use the app's normal zone or a production build.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["INSTABLOG_TEST_CLOUDKIT"] == "1",
                   "Requires an iCloud test account and the Development environment."))
    @MainActor
    func developmentCloudKitPhotoTransfer() async throws {
        try #require(AppBuildVariant.current == .debug)
        try #require(AppRuntimeEnvironment.current.cloudKitEnvironment == .development)
        try #require(Bundle.main.bundleIdentifier == "com.jonesthevan.blog.InstaBlog.Debug")
        let identifier = try #require(AppCloudKitConfiguration.containerIdentifier)
        let container = CKContainer(identifier: identifier)
        // A signed-out simulator can leave the account request pending indefinitely.
        let (statuses, continuation) = AsyncThrowingStream<CKAccountStatus, Error>.makeStream()
        let request = Task {
            do {
                continuation.yield(try await container.accountStatus())
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(20))
            continuation.finish(throwing: URLError(.timedOut))
        }
        defer {
            request.cancel()
            timeout.cancel()
        }
        let status = try await statuses.first { _ in true }
        try #require(status == .available, "Sign in to a test iCloud account on this simulator.")
        let database = container.privateCloudDatabase
        let zone = CKRecordZone(zoneName: "InstaBlogPhotoTest-\(UUID().uuidString)")
        _ = try await database.save(zone)
        do {
            let id = CKRecord.ID(recordName: UUID().uuidString, zoneID: zone.zoneID)
            let parent = try await database.save(CKRecord(recordType: "mediaAssets", recordID: id))
            let cloud = MediaAssetCloudOperations(
                fetch: { id, _ in
                    try #require(id.zoneID == zone.zoneID)
                    do { return try await database.record(for: id) }
                    catch let error as CKError where error.code == .unknownItem { return nil }
                },
                save: { record, _ in
                    try #require(record.recordID.zoneID == zone.zoneID)
                    return try await database.save(record)
                }
            )
            try await roundTrip(cloud: cloud, parent: parent)
        } catch {
            do { _ = try await database.deleteRecordZone(withID: zone.zoneID) }
            catch { Issue.record("Could not remove test zone \(zone.zoneID): \(error)") }
            throw error
        }
        _ = try await database.deleteRecordZone(withID: zone.zoneID)
    }

    @MainActor
    private func roundTrip(cloud: MediaAssetCloudOperations, parent: CKRecord) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sender = try AppDatabase.makeInMemory()
        let receiver = try AppDatabase.makeInMemory()
        let workspace = try BlogBootstrapService(database: sender).bootstrap()
        let blogID = workspace.blog.id
        func journal(_ database: any DatabaseWriter, _ name: String) -> JournalService {
            JournalService(
                database: database, mediaDirectoryURL: root.appendingPathComponent(name),
                mediaCacheDirectoryURL: root.appendingPathComponent(name + "Cache"),
                blogID: blogID, bloggerID: workspace.blogger.id
            )
        }
        func transfer(_ journal: JournalService) async throws {
            let service = MediaAssetSyncService(
                database: journal.database, mediaDirectoryURL: journal.mediaDirectoryURL,
                synchronizeStructuredRecords: {}, serverRecordProvider: { _ in parent }, cloud: cloud
            )
            try await service.synchronize(blogID: blogID)
        }
        let phone = journal(sender, "phone")
        let pad = journal(receiver, "pad")
        let size = CGSize(width: 8, height: 8)
        let bytes = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.green.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let photo = BlogItemPhotoAssetDraft(
            imageData: bytes, mimeType: "image/jpeg", photoLibraryAssetIdentifier: nil,
            pixelWidth: 8, pixelHeight: 8, photoDate: date, photoCaption: "Hilltop"
        )
        let id = try phone.createBlogItem(blogText: "Day one", date: date, timeZoneIdentifier: "UTC", photos: [photo])
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove photo test files: \(error)") }
        }

        // Copy only SQLite rows to represent the two deliveries of structured data.
        // The journals never share a media directory or an image cache.
        try sender.backup(to: receiver)
        try await transfer(pad)
        let early = try #require(pad.loadTrips().flatMap(\.days).flatMap(\.blogItems).first { $0.id == id })
        #expect(early.blogText == "Day one")
        #expect(early.photos.first?.availability == .downloading)
        #expect(early.photos.first?.localImagePath == nil)

        try await transfer(phone)
        try sender.backup(to: receiver)
        try await transfer(pad)
        try await transfer(pad)
        let received = try #require(pad.loadTrips().flatMap(\.days).flatMap(\.blogItems).first { $0.id == id })
        #expect(received.photos.count == 1)
        let downloaded = try #require(received.photos.first)
        #expect(downloaded.availability == .available)
        #expect(downloaded.caption == "Hilltop")
        let url = URL(fileURLWithPath: try #require(downloaded.localImagePath))
        #expect(url.deletingLastPathComponent().standardizedFileURL.path == pad.mediaDirectoryURL.standardizedFileURL.path)
        #expect(try Data(contentsOf: url) == bytes)
    }
}

private actor TestPhotoCloud {
    private var saved: CKRecord?
    private(set) var saveCount = 0

    func record(for id: CKRecord.ID) -> CKRecord? {
        saved?.recordID == id ? saved : nil
    }

    func save(_ record: CKRecord) -> CKRecord {
        saveCount += 1
        saved = record
        return record
    }
}

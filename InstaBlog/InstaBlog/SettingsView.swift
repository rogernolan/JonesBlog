import CloudKit
import Observation
import SQLiteData
import SwiftUI
import UIKit

nonisolated struct SettingsSharingPresentation: Equatable {
    let status: String
    let actionTitle: String
    let showsDisclosureIndicator: Bool
    let isActionEnabled: Bool
    let alertMessage: String?

    init(state: BlogShareState, isLoading: Bool) {
        switch state {
        case .notShared:
            status = "This Blog is private."
            actionTitle = "Share Blog"
            showsDisclosureIndicator = false
            alertMessage = nil
        case .sharedOwner:
            status = "You own this shared Blog."
            actionTitle = "Manage Sharing"
            showsDisclosureIndicator = true
            alertMessage = nil
        case .sharedParticipant:
            status = "You participate in this shared Blog."
            actionTitle = "Manage Sharing"
            showsDisclosureIndicator = true
            alertMessage = nil
        case let .unavailable(message):
            status = "Blog sharing is unavailable."
            actionTitle = "Sharing Unavailable"
            showsDisclosureIndicator = false
            alertMessage = message
        case let .error(message):
            status = "Blog sharing could not be loaded."
            actionTitle = "Try Again"
            showsDisclosureIndicator = false
            alertMessage = message
        }
        isActionEnabled = !isLoading
    }
}

@MainActor
@Observable
final class SettingsIdentityModel {
    var displayName: String
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let persist: (String) async throws -> Void

    init(
        displayName: String,
        persist: @escaping (String) async throws -> Void
    ) {
        self.displayName = displayName
        self.persist = persist
    }

    func save() async {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "Display name cannot be empty."
            return
        }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await persist(trimmedName)
            displayName = trimmedName
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            AppTelemetry.record(
                "Display name update failed",
                category: "settings.identity",
                level: .error,
                error: error
            )
        }
    }
}

struct SettingsView: View {
    let blog: Blog
    let bloggerID: Blogger.ID
    let sharingService: (any BlogSharingServiceProtocol)?
    let journalService: JournalService?
    private let embedsNavigationStack: Bool
    private let isActive: Bool
    private let onEditingDisplayNameChange: (Bool) -> Void
    private let eraseAndImportArchive: (URL) -> Void

    @FocusState private var isEditingDisplayName: Bool
    @State private var shareState: BlogShareState = .notShared
    @State private var isLoadingShare = false
    @State private var preparedShare: PreparedBlogShare?
    @State private var didStopSharing = false
    @State private var shouldSyncShareOnDismiss = false
    @State private var sharingSheetError: SettingsAlert?
    @State private var alert: SettingsAlert?
    @State private var identity: SettingsIdentityModel
    @State private var archiveExport: BlogArchiveExport?
    @State private var isPreparingArchive = false
    @State private var isImportingArchive = false
    @State private var showsArchiveImporter = false
    @State private var pendingImportURL: URL?

    private var showsDisplayNameClearButton: Bool {
        isEditingDisplayName && !identity.displayName.isEmpty
    }

    private var displayNameEditingAnimation: Animation {
        .spring(response: 0.17, dampingFraction: 0.68)
    }

    init(
        blog: Blog,
        blogger: Blogger,
        sharingService: (any BlogSharingServiceProtocol)?,
        journalService: JournalService? = nil,
        eraseAndImportArchive: @escaping (URL) -> Void = { _ in },
        embedsNavigationStack: Bool = true,
        isActive: Bool = true,
        onEditingDisplayNameChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.blog = blog
        self.bloggerID = blogger.id
        self.sharingService = sharingService
        self.journalService = journalService
        self.eraseAndImportArchive = eraseAndImportArchive
        self.embedsNavigationStack = embedsNavigationStack
        self.isActive = isActive
        self.onEditingDisplayNameChange = onEditingDisplayNameChange
        _identity = State(
            initialValue: SettingsIdentityModel(displayName: blogger.displayName) { name in
                guard let sharingService else { return }
                try await sharingService.updateDisplayName(name, bloggerID: blogger.id)
            }
        )
    }

    var body: some View {
        Group {
            if embedsNavigationStack {
                NavigationStack {
                    VStack(spacing: 0) {
                        Text("Settings")
                            .font(AppTypography.screenTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.top, 8)
                            .padding(.bottom, 4)

                        settingsContent
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            } else {
                settingsContent
            }
        }
    }

    private var settingsContent: some View {
        Form {
                Section("Cloud Sharing") {
                    HStack(spacing: 12) {
                        JournalDetailRowIcon(systemName: "icloud")
                        Text(presentation.status)
                            .foregroundStyle(.secondary)
                    }

                    Button(action: sharingAction) {
                        HStack(spacing: 12) {
                            JournalDetailRowIcon(
                                systemName: "person.2",
                                color: AppColors.controlTint
                            )
                            Text(presentation.actionTitle)
                                .foregroundStyle(AppColors.controlTint)
                            Spacer()
                            if isLoadingShare {
                                ProgressView()
                            } else if presentation.showsDisclosureIndicator {
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(AppColors.controlTint.opacity(0.7))
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                        .disabled(!presentation.isActionEnabled || sharingService == nil)
                }

                Section {
                    HStack(spacing: 12) {
                        JournalDetailRowIcon(systemName: "person.crop.circle")
                        Text("Display name")
                        Spacer(minLength: 12)
                        ZStack(alignment: .trailing) {
                            TextField("Display name", text: $identity.displayName)
                                .focused($isEditingDisplayName)
                                .textContentType(.name)
                                .submitLabel(.done)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                                .padding(.trailing, showsDisplayNameClearButton ? 30 : 0)
                                .accessibilityIdentifier("Settings display name")
                                .disabled(identity.isSaving)
                                .onSubmit {
                                    isEditingDisplayName = false
                                }

                            if showsDisplayNameClearButton {
                                Button {
                                    identity.displayName = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Clear display name")
                                .transition(
                                    .scale(scale: 0.72, anchor: .trailing)
                                        .combined(with: .opacity)
                                )
                            }
                        }
                        .frame(maxWidth: 180)
                        .animation(
                            displayNameEditingAnimation,
                            value: showsDisplayNameClearButton
                        )
                    }
                }

                if let journalService {
                    Section {
                        NavigationLink {
                            WebsitePublishingSettingsView(
                                blogID: blog.id,
                                blogTitle: blog.title,
                                store: WebsiteSettingsStore(database: journalService.database),
                                refreshSharedHeader: { try await sharingService?.refreshWebsiteHeader(for: blog.id) }
                            )
                        } label: {
                            HStack(spacing: 12) {
                                JournalDetailRowIcon(systemName: "globe")
                                Text("Configure web server")
                            }
                        }
                    }
                }

                Section {
                    if let journalService {
                        NavigationLink {
                            DeletedEntriesView(journalService: journalService)
                        } label: {
                            HStack(spacing: 12) {
                                JournalDetailRowIcon(
                                    systemName: "trash",
                                    color: AppColors.alertRed
                                )
                                Text("Deleted entries")
                            }
                        }
                    }
                }

                if journalService != nil {
                    Section {
                        Button(action: prepareArchiveExport) {
                            HStack(spacing: 12) {
                                JournalDetailRowIcon(
                                    systemName: "square.and.arrow.up",
                                    color: AppColors.controlTint
                                )
                                Text("Export Blog Archive")
                                Spacer()
                                if isPreparingArchive {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isPreparingArchive || isImportingArchive)

                        Button {
                            showsArchiveImporter = true
                        } label: {
                            HStack(spacing: 12) {
                                JournalDetailRowIcon(
                                    systemName: "square.and.arrow.down",
                                    color: AppColors.controlTint
                                )
                                Text("Import Blog Archive")
                                Spacer()
                                if isImportingArchive {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isPreparingArchive || isImportingArchive)
                    } header: {
                        Text("Data Transfer")
                    } footer: {
                        Text(
                            "Archives include journal records and original photos, but not CloudKit sharing or sync state. Import erases this build’s current local and iCloud Blog first."
                        )
                    }
                }

                Text(AppBuildInformation.current.displayText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("Settings build information")

                Section("Attributions") {
                    VStack(alignment: .leading, spacing: 12) {
                        // Official marks from weatherkit.apple.com/attribution/en,
                        // bundled so attribution is also visible offline.
                        Image("AppleWeatherMark")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 110, height: 20)
                            .accessibilityLabel("Apple Weather")

                        Link(
                            "Weather data sources",
                            destination: URL(
                                string: "https://developer.apple.com/weatherkit/data-source-attribution/"
                            )!
                        )
                        .font(.footnote)
                        .accessibilityIdentifier("Settings weather attribution link")
                    }
                    .padding(.vertical, 4)
                }

            }
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: isEditingDisplayName) { _, isEditing in
                onEditingDisplayNameChange(isEditing)
                if !isEditing {
                    saveDisplayName()
                }
            }
            .onChange(of: isActive) { _, isActive in
                if !isActive {
                    isEditingDisplayName = false
                }
            }
            .task { await reloadShareState() }
            .sheet(item: $preparedShare, onDismiss: {
                if let sharingSheetError {
                    alert = sharingSheetError
                    self.sharingSheetError = nil
                }
                if didStopSharing {
                    didStopSharing = false
                    return
                }
                let shouldSync = shouldSyncShareOnDismiss
                shouldSyncShareOnDismiss = false
                Task { await reloadShareState(synchronize: shouldSync) }
            }) { share in
                switch share {
                case .new(let sharedRecord):
                    if let syncEngine = sharingService?.sharingSyncEngine {
                        CloudSharingView(
                            sharedRecord: sharedRecord,
                            availablePermissions: BlogSharingService.availablePermissions,
                            didStopSharing: {
                                didStopSharing = true
                                shareState = .notShared
                            },
                            syncEngine: syncEngine
                        )
                    } else {
                        ContentUnavailableView(
                            "Sharing Unavailable",
                            systemImage: "icloud.slash",
                            description: Text("Cloud sharing is not available in this build.")
                        )
                    }
                case .existing(let share, let container):
                    ExistingBlogSharingView(
                        share: share,
                        container: container,
                        title: blog.title,
                        didChange: { shouldSyncShareOnDismiss = true },
                        didFail: { error in
                            AppTelemetry.capture(error, message: "Share update failed", category: "cloud.sharing")
                            sharingSheetError = SettingsAlert(
                                title: "Could Not Update Sharing", message: error.localizedDescription
                            )
                            preparedShare = nil
                        }
                    )
                }
            }
            .sheet(item: $archiveExport) { archive in
                BlogArchiveShareSheet(url: archive.url)
            }
            .fileImporter(
                isPresented: $showsArchiveImporter,
                allowedContentTypes: [.instaBlogArchive]
            ) { result in
                stageArchiveImport(result)
            }
            .alert(item: $alert) { alert in
                switch alert.kind {
                case .message:
                    Alert(
                        title: Text(alert.title),
                        message: Text(alert.message),
                        dismissButton: .default(Text("OK"))
                    )
                case .confirmImport:
                    Alert(
                        title: Text(alert.title),
                        message: Text(alert.message),
                        primaryButton: .destructive(
                            Text("Erase and Import"),
                            action: importPendingArchive
                        ),
                        secondaryButton: .cancel(discardPendingImport)
                    )
                }
            }
    }

    private var presentation: SettingsSharingPresentation {
        SettingsSharingPresentation(state: shareState, isLoading: isLoadingShare)
    }

    private func saveDisplayName() {
        Task {
            await identity.save()
            if let message = identity.errorMessage {
                alert = SettingsAlert(
                    title: "Could Not Save Name",
                    message: message
                )
            }
        }
    }

    private var archiveService: BlogArchiveService? {
        guard let journalService else { return nil }
        return BlogArchiveService(
            database: journalService.database,
            fileManager: journalService.fileManager,
            mediaDirectoryURL: journalService.mediaDirectoryURL,
            mediaAssetSyncService: journalService.mediaAssetSyncService
        )
    }

    private func prepareArchiveExport() {
        guard let archiveService else { return }
        isPreparingArchive = true
        Task {
            defer { isPreparingArchive = false }
            do {
                archiveExport = try await archiveService.exportBlog(
                    blogID: blog.id,
                    selectedBloggerID: bloggerID
                )
            } catch {
                AppTelemetry.record(
                    "Blog archive export failed",
                    category: "data.transfer",
                    level: .error,
                    error: error
                )
                alert = SettingsAlert(
                    title: "Could Not Export Blog",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func stageArchiveImport(_ result: Result<URL, any Error>) {
        guard let archiveService else { return }
        var stagedDirectoryURL: URL?
        do {
            let sourceURL = try result.get()
            let hasSecurityScopedAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if hasSecurityScopedAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }
            let stagedURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("PendingInstaBlogImports", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(sourceURL.lastPathComponent, isDirectory: true)
            stagedDirectoryURL = stagedURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: stagedURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
            let summary = try archiveService.summary(of: stagedURL)
            pendingImportURL = stagedURL
            alert = SettingsAlert(
                title: "Import “\(summary.blogTitle)”?",
                message: [
                    summary.importDescription,
                    "This permanently erases this build’s current local Blog, photos, iCloud records, and shares. The archive will be imported into a new private Blog with new identifiers. CloudKit synchronization resumes only after the local import finishes."
                ]
                .joined(separator: "\n\n"),
                kind: .confirmImport
            )
        } catch {
            if let stagedDirectoryURL {
                try? FileManager.default.removeItem(at: stagedDirectoryURL)
            }
            alert = SettingsAlert(
                title: "Could Not Open Archive",
                message: error.localizedDescription
            )
        }
    }

    private func importPendingArchive() {
        guard let pendingImportURL else { return }
        self.pendingImportURL = nil
        isImportingArchive = true
        eraseAndImportArchive(pendingImportURL)
    }

    private func discardPendingImport() {
        guard let pendingImportURL else { return }
        self.pendingImportURL = nil
        try? FileManager.default.removeItem(
            at: pendingImportURL.deletingLastPathComponent()
        )
    }

    private func sharingAction() {
        switch shareState {
        case .notShared:
            Task { await prepareShare(action: .share) }
        case .sharedOwner, .sharedParticipant:
            Task { await prepareShare(action: .manage) }
        case .error:
            Task { await reloadShareState(synchronize: true) }
        case .unavailable:
            if let message = presentation.alertMessage {
                alert = SettingsAlert(title: "Sharing Unavailable", message: message)
            }
        }
    }

    private func prepareShare(action: BlogShareAction) async {
        guard let sharingService, !isLoadingShare else { return }
        isLoadingShare = true
        defer { isLoadingShare = false }
        do {
            preparedShare = try await sharingService.prepareShare(for: blog.id, title: blog.title, action: action)
        } catch {
            shareState = .error(message: error.localizedDescription)
            alert = SettingsAlert(
                title: action == .manage ? "Could Not Open Sharing" : "Could Not Share Blog",
                message: error.localizedDescription
            )
        }
    }

    private func reloadShareState(synchronize: Bool = false) async {
        guard let sharingService, !isLoadingShare else { return }
        isLoadingShare = true
        defer { isLoadingShare = false }
        if synchronize {
            await sharingService.synchronizeCloudState()
        }
        shareState = await sharingService.shareState(for: blog.id)
    }
}

private struct ExistingBlogSharingView: UIViewControllerRepresentable {
    let share: CKShare
    let container: CKContainer
    let title: String
    let didChange: () -> Void
    let didFail: (any Error) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(view: self)
    }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: container)
        controller.availablePermissions = BlogSharingService.availablePermissions
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {
        context.coordinator.view = self
    }

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        var view: ExistingBlogSharingView

        init(view: ExistingBlogSharingView) {
            self.view = view
        }

        func itemTitle(for controller: UICloudSharingController) -> String? {
            view.share[CKShare.SystemFieldKey.title] as? String ?? view.title
        }

        func itemThumbnailData(for controller: UICloudSharingController) -> Data? {
            view.share[CKShare.SystemFieldKey.thumbnailImageData] as? Data
        }

        func cloudSharingControllerDidSaveShare(_ controller: UICloudSharingController) {
            view.didChange()
        }

        func cloudSharingControllerDidStopSharing(_ controller: UICloudSharingController) {
            view.didChange()
        }

        func cloudSharingController(_ controller: UICloudSharingController, failedToSaveShareWithError error: any Error) {
            view.didFail(error)
        }
    }
}

private struct DeletedEntriesView: View {
    let journalService: JournalService

    @State private var items: [BlogItemDisplay] = []
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if items.isEmpty, errorMessage == nil {
                ContentUnavailableView(
                    "No Deleted Entries",
                    systemImage: "trash",
                    description: Text("Deleted posts will appear here until you recover or permanently delete them.")
                )
            } else {
                List(items) { item in
                    NavigationLink {
                        DeletedBlogItemDetailView(item: item, journalService: journalService) {
                            reload()
                        }
                    } label: {
                        DeletedEntryRow(item: item)
                    }
                }
            }
        }
        .navigationTitle("Deleted entries")
        .navigationBarTitleDisplayMode(.inline)
        .task { reload() }
        .alert("Could Not Load Deleted Entries", isPresented: errorIsPresented) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var errorIsPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func reload() {
        do {
            items = try journalService.loadDeletedBlogItems()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            AppTelemetry.log(
                "Unable to load deleted entries",
                category: "journal.deleted-items",
                level: .error,
                error: error
            )
        }
    }
}

private struct DeletedEntryRow: View {
    let item: BlogItemDisplay

    var body: some View {
        HStack(spacing: 12) {
            if let photo = item.photos.first {
                JournalPhotoSurface(photo: photo, scaling: .fill, maxPixelSize: 160)
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.blogText.isEmpty ? "Photo post" : item.blogText)
                    .lineLimit(2)
                Text(item.date, format: .dateTime.day().month().year())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DeletedBlogItemDetailView: View {
    let item: BlogItemDisplay
    let journalService: JournalService
    let didChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showsDeleteConfirmation = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Button("Recover", action: recover)
                        .buttonStyle(.borderedProminent)
                    Button("Delete forever", role: .destructive) {
                        showsDeleteConfirmation = true
                    }
                    .buttonStyle(.bordered)
                }

                ForEach(item.photos) { photo in
                    VStack(alignment: .leading, spacing: 6) {
                        JournalPhotoSurface(photo: photo)
                        if !photo.caption.isEmpty {
                            Text(photo.caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !item.blogText.isEmpty {
                    Text(item.blogText)
                }
                Text(item.date, format: .dateTime.weekday().day().month().year().hour().minute())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if !item.location.isEmpty {
                    Label(item.location, systemImage: "location")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Deleted entry")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Delete this entry forever?", isPresented: $showsDeleteConfirmation) {
            Button("Delete forever", role: .destructive, action: deleteForever)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This entry and its photos cannot be recovered.")
        }
        .alert("Could Not Update Entry", isPresented: errorIsPresented) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var errorIsPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func recover() {
        perform(operation: "recover") {
            try journalService.recoverBlogItem(id: item.id)
        }
    }

    private func deleteForever() {
        perform(operation: "delete_forever") {
            try journalService.permanentlyDeleteBlogItem(id: item.id)
        }
    }

    private func perform(operation operationName: String, _ operation: () throws -> Void) {
        do {
            try operation()
            didChange()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            AppTelemetry.record(
                "Deleted entry operation failed",
                category: "journal.deleted-items",
                level: .error,
                error: error,
                data: [
                    "blog_item_id": item.id.uuidString,
                    "operation": operationName,
                ]
            )
        }
    }
}

private enum SettingsAlertKind {
    case message
    case confirmImport
}

private struct SettingsAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let kind: SettingsAlertKind

    init(
        title: String,
        message: String,
        kind: SettingsAlertKind = .message
    ) {
        self.title = title
        self.message = message
        self.kind = kind
    }
}

#Preview {
    let now = Date.now
    let blogID = UUID()
    SettingsView(
        blog: Blog(id: blogID, title: "My Blog", createdAt: now, updatedAt: now),
        blogger: Blogger(id: UUID(), blogID: blogID, displayName: "Rog", createdAt: now, updatedAt: now),
        sharingService: nil
    )
}

#Preview("Shared owner") {
    let now = Date.now
    let blogID = UUID()
    SettingsView(
        blog: Blog(id: blogID, title: "Jones Blog", createdAt: now, updatedAt: now),
        blogger: Blogger(id: UUID(), blogID: blogID, displayName: "Rog", createdAt: now, updatedAt: now),
        sharingService: PreviewBlogSharingService(state: .sharedOwner)
    )
}

@MainActor
private final class PreviewBlogSharingService: BlogSharingServiceProtocol {
    let state: BlogShareState

    init(state: BlogShareState) {
        self.state = state
    }

    func restoreAcceptedSharedBlogIfNeeded() async {}

    func synchronizeCloudState() async {}

    func recoverSharedJournalRelationships() async {}

    func shareState(for blogID: Blog.ID) async -> BlogShareState {
        state
    }

    func prepareShare(for blogID: Blog.ID, title: String, action: BlogShareAction) async throws -> PreparedBlogShare {
        throw PreviewSharingError()
    }

    func isMeaningfulBlog(_ blogID: Blog.ID) async throws -> Bool {
        false
    }

    func acceptShare(_ metadata: CKShare.Metadata) async throws -> AcceptedBlog {
        throw PreviewSharingError()
    }

    func updateDisplayName(_ displayName: String, bloggerID: Blogger.ID) async throws {}
}

private struct PreviewSharingError: Error {}

private struct BlogArchiveShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}

import CoreLocation
import SwiftUI
import UIKit

@MainActor
enum IPadWindowChrome {
    static var hasVisibleTrafficLights: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else {
            return false
        }

        let sceneSize = scene.effectiveGeometry.coordinateSpace.bounds.size
        let screenSize = scene.screen.coordinateSpace.bounds.size
        let sizeDifference = abs(sceneSize.width - screenSize.width)
            + abs(sceneSize.height - screenSize.height)

        return sizeDifference > 1
    }
}

private enum IPadPrimarySelection: Hashable {
    case journal
    case trips
    case share
    case settings
}

struct IPadShell: View {
    @Binding private var trips: [TripDisplay]
    private let hasResolvedCurrentTrip: Bool
    private let isLoadingAllTrips: Bool
    private let isLoadingUnassigned: Bool
    private let isLoadingShareTrips: Bool
    private let journalService: JournalService?
    private let recipientStore: EmailRecipientStore?
    private let blog: Blog?
    private let blogger: Blogger?
    private let sharingService: (any BlogSharingServiceProtocol)?
    private let draftStore: JournalEditorDraftStore?
    private let onReloadTrips: () -> Void
    private let onReloadUnassigned: () -> Void
    private let onLoadAllTrips: () -> Void
    private let onRefresh: () async -> Void
    private let eraseAndImportArchive: (URL) -> Void

    @State private var primarySelection: IPadPrimarySelection = .journal
    @State private var isShowingMenu = false
    @State private var selectedTripID: TripDisplay.ID?
    @State private var journalPath: [JournalDestination] = []
    @State private var capturePresentation: PhotoPostCaptureStartMode?
    @State private var tripEditorPresentation: TripEditorPresentation?
    @State private var tripPendingDeletion: TripDisplay?
    @State private var tripDeletionMode: TripDeletionMode?
    @State private var tripClosingRequest: TripClosingRequest?
    @State private var tripReplacementRequest: TripReplacementRequest?
    @State private var tripClosingValidationMessage: String?
    @State private var actionErrors = JournalActionErrorState()
    @State private var journalSortOrders: [TripDisplay.ID: JournalSortOrder] = [:]
    @State private var journalScrollTrigger = UUID()
    @State private var hasAttemptedDraftRestoration = false
    @State private var hasAttemptedComposeAutoPresentation = false
    @State private var hasAttemptedUITestDeepLinkApplication = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(
        trips: Binding<[TripDisplay]>,
        hasResolvedCurrentTrip: Bool = true,
        isLoadingAllTrips: Bool = false,
        isLoadingUnassigned: Bool = false,
        isLoadingShareTrips: Bool = false,
        journalService: JournalService? = nil,
        recipientStore: EmailRecipientStore? = nil,
        blog: Blog? = nil,
        blogger: Blogger? = nil,
        sharingService: (any BlogSharingServiceProtocol)? = nil,
        draftStore: JournalEditorDraftStore? = nil,
        eraseAndImportArchive: @escaping (URL) -> Void = { _ in },
        onReloadTrips: @escaping () -> Void = {},
        onReloadUnassigned: @escaping () -> Void = {},
        onLoadAllTrips: @escaping () -> Void = {},
        onRefresh: @escaping () async -> Void = {}
    ) {
        _trips = trips
        self.hasResolvedCurrentTrip = hasResolvedCurrentTrip
        self.isLoadingAllTrips = isLoadingAllTrips
        self.isLoadingUnassigned = isLoadingUnassigned
        self.isLoadingShareTrips = isLoadingShareTrips
        self.journalService = journalService
        self.recipientStore = recipientStore
        self.blog = blog
        self.blogger = blogger
        self.sharingService = sharingService
        self.draftStore = draftStore
        self.eraseAndImportArchive = eraseAndImportArchive
        self.onReloadTrips = onReloadTrips
        self.onReloadUnassigned = onReloadUnassigned
        self.onLoadAllTrips = onLoadAllTrips
        self.onRefresh = onRefresh
    }

    var body: some View {
        ipadLayout
        .fullScreenCover(item: $capturePresentation) { startMode in
            captureFlow(for: startMode)
        }
        .sheet(item: $tripEditorPresentation) { presentation in
            let trip = presentation.trip
            TripDetailsEditor(
                mode: presentation.isCreating ? .create : .edit,
                trip: trip,
                existingTrips: trips,
                replacementTrip: presentation.isCreating ? currentOpenTrip : nil,
                onCancel: {
                    tripEditorPresentation = nil
                },
                onSave: { title, description, startLocalDay, endLocalDay in
                    updateTripDetails(
                        trip,
                        title: title,
                        description: description,
                        startLocalDay: startLocalDay,
                        endLocalDay: endLocalDay,
                        createsTrip: presentation.isCreating
                    )
                }
            )
            .alert(
                "Start new trip?",
                isPresented: tripReplacementRequestPresented,
                presenting: tripReplacementRequest
            ) { request in
                Button("Start Trip") {
                    tripReplacementRequest = nil
                    replaceOpenTrip(with: request)
                }
                Button("Cancel", role: .cancel) {
                    tripReplacementRequest = nil
                }
            } message: { request in
                Text(request.confirmationMessage)
            }
        }
        .confirmationDialog(
            "Delete Trip?",
            isPresented: tripDeletionChoicePresented,
            titleVisibility: .visible
        ) {
            Button("Delete Trip", role: .destructive) {
                tripDeletionMode = .tripOnly
            }

            Button("Cancel", role: .cancel) {
                clearTripDeletionState()
            }
        } message: {
            Text("The posts will remain available by date and may become unassigned.")
        }
        .alert(
            "Are you sure?",
            isPresented: tripDeletionConfirmationPresented,
            presenting: tripDeletionMode
        ) { mode in
            Button("Delete", role: .destructive) {
                confirmTripDeletion(mode)
            }
            Button("Cancel", role: .cancel) {
                clearTripDeletionState()
            }
        } message: { mode in
            Text(mode.confirmationMessage)
        }
        .confirmationDialog(
            tripClosingDialogTitle,
            isPresented: tripClosingRequestPresented,
            titleVisibility: .visible
        ) {
            if let request = tripClosingRequest {
                ForEach(request.plan.choices, id: \.localDay) { choice in
                    Button(choice.title) {
                        tripClosingRequest = nil
                        finishEndingTrip(request.trip, on: choice.localDay)
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                tripClosingRequest = nil
            }
        } message: {
            if let warning = tripClosingRequest?.plan.warning {
                Text(warning)
            }
        }
        .alert(
            "Cannot End Trip",
            isPresented: tripClosingValidationPresented
        ) {
            Button("OK") {
                tripClosingValidationMessage = nil
            }
        } message: {
            Text(tripClosingValidationMessage ?? "")
        }
        .journalActionErrors(actionErrors)
        .onChange(of: primarySelection) {
            journalPath = []
        }
        .onChange(of: trips.map(\.id)) {
            if let selectedTripID,
               !trips.contains(where: { $0.id == selectedTripID }) {
                if selectedTripID != TripDisplay.unassignedID {
                    self.selectedTripID = nil
                }
            }
        }
        .onChange(of: selectedJournalTrip) { _, refreshedTrip in
            guard let refreshedTrip else {
                journalPath = []
                return
            }
            journalPath = reconciledJournalPath(journalPath, with: refreshedTrip)
        }
        .onAppear {
            onLoadAllTrips()
            restorePendingDraftIfNeeded()
            autoPresentComposeIfRequested()
            applyUITestDeepLinksIfRequested()
        }
        .onChange(of: trips) {
            restorePendingDraftIfNeeded()
            autoPresentComposeIfRequested()
            applyUITestDeepLinksIfRequested()
        }
        .onAppear {
            if verticalSizeClass == .compact {
                isShowingMenu = true
            }
        }
        .onChange(of: verticalSizeClass) { _, newSizeClass in
            if newSizeClass == .compact {
                withTransaction(Transaction(animation: nil)) {
                    isShowingMenu = true
                }
            }
        }
    }

    private var ipadLayout: some View {
        GeometryReader { proxy in
            let menuWidth = min(max(proxy.size.width * 0.30, 300), 390)
            let detailWidth = isShowingMenu ? max(0, proxy.size.width - menuWidth) : proxy.size.width

            ZStack(alignment: .leading) {
                NavigationStack {
                    primarySidebar
                }
                .frame(width: menuWidth)
                .frame(maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .ignoresSafeArea()

                ZStack(alignment: .leading) {
                    Color(uiColor: .systemGroupedBackground)
                        .ignoresSafeArea()

                    detail
                        .frame(width: detailWidth)
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .bottom) {
                            if shouldShowComposeButton {
                                IPadComposeButton(
                                    onCompose: {
                                        capturePresentation = .photoPicker
                                    },
                                    onComposeLongPress: {
                                        capturePresentation = .camera
                                    }
                                )
                                .frame(width: 220)
                                .padding(.bottom, 28)
                            }
                        }
                }
                .clipShape(.rect)
                .shadow(color: .black.opacity(isShowingMenu ? 0.18 : 0), radius: 18, x: -8, y: 0)
                .offset(x: isShowingMenu ? menuWidth : 0)
                .animation(.snappy, value: isShowingMenu)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private var primarySidebar: some View {
        List {
            Section {
                IPadPrimarySidebarRow(
                    title: "Journal",
                    systemImage: "text.book.closed",
                    isSelected: primarySelection == .journal
                ) {
                    if primarySelection == .journal {
                        journalScrollTrigger = UUID()
                    }
                    primarySelection = .journal
                    selectedTripID = nil
                    closeMenu()
                }
                .listRowBackground(primarySelection == .journal ? AppColors.controlTint.opacity(0.32) : nil)

                IPadPrimarySidebarRow(
                    title: "Trips",
                    systemImage: "suitcase",
                    isSelected: primarySelection == .trips
                ) {
                    onLoadAllTrips()
                    primarySelection = .trips
                    selectedTripID = nil
                    closeMenu()
                }
                .listRowBackground(primarySelection == .trips ? AppColors.controlTint.opacity(0.32) : nil)

                IPadPrimarySidebarRow(
                    title: "Share",
                    systemImage: "square.and.arrow.up",
                    isSelected: primarySelection == .share
                ) {
                    onLoadAllTrips()
                    primarySelection = .share
                    selectedTripID = nil
                    closeMenu()
                }
                .listRowBackground(primarySelection == .share ? AppColors.controlTint.opacity(0.32) : nil)

            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            IPadPrimarySidebarRow(
                title: "Settings",
                systemImage: "gearshape",
                isSelected: primarySelection == .settings
            ) {
                primarySelection = .settings
                selectedTripID = nil
                closeMenu()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var shouldShowComposeButton: Bool {
        guard journalPath.isEmpty else { return false }

        switch primarySelection {
        case .journal:
            return true
        case .trips:
            return selectedTrip != nil
        case .share, .settings:
            return false
        }
    }

    private var tripsList: some View {
        NavigationStack {
            VStack(spacing: 0) {
                IPadScreenHeader(
                    title: "Trips",
                    trailingSystemImage: "plus",
                    trailingAccessibilityLabel: "Create trip",
                    onOpenSidebar: toggleMenu,
                    onTrailingAction: startNewTrip
                )

                if isLoadingAllTrips {
                    ProgressView("Loading trips…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if orderedTrips.isEmpty {
                    EmptyBlogPlaceholderView(
                        title: "No trips",
                        message: "You will see a list of your blog trips here",
                        actionTitle: "New Trip",
                        onAction: startNewTrip
                    )
                } else {
                    List {
                        Section {
                            ForEach(orderedTrips) { trip in
                                Button {
                                    selectedTripID = trip.id
                                    journalPath = []
                                } label: {
                                    IPadTripSidebarRow(trip: trip)
                                }
                                .buttonStyle(.plain)
                                .contentShape(.rect)
                                .listRowBackground(selectedTripID == trip.id ? AppColors.controlTint.opacity(0.32) : nil)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if !trip.isUnassigned {
                                        Button {
                                            beginEditingTrip(trip)
                                        } label: {
                                            Label("Edit", systemImage: "square.and.pencil")
                                        }

                                        Button(role: .destructive) {
                                            beginDeletingTrip(trip)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                                .contextMenu {
                                    if !trip.isUnassigned {
                                        Button("Edit Trip Details", systemImage: "square.and.pencil") {
                                            beginEditingTrip(trip)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .refreshable {
                        await onRefresh()
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch primarySelection {
        case .journal:
            journalView(for: .allEntries(from: trips), presentationMode: .allEntries)
        case .trips:
            if let trip = selectedTrip {
                journalView(for: trip)
            } else {
                tripsList
            }
        case .share:
            NavigationStack {
                VStack(spacing: 0) {
                    IPadScreenHeader(
                        title: "Share",
                        onOpenSidebar: toggleMenu
                    )

                    DayPostShareView(
                        trips: trips,
                        recipientStore: recipientStore,
                        isLoadingTrips: isLoadingShareTrips,
                        embedsNavigationStack: false
                    )
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
        case .settings:
            if let blog, let blogger {
                NavigationStack {
                    VStack(spacing: 0) {
                        IPadScreenHeader(
                            title: "Settings",
                            onOpenSidebar: toggleMenu
                        )

                        SettingsView(
                            blog: blog,
                            blogger: blogger,
                            sharingService: sharingService,
                            journalService: journalService,
                            eraseAndImportArchive: eraseAndImportArchive,
                            embedsNavigationStack: false
                        )
                        .padding(.top, 18)
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            } else {
                IPadPlaceholderView(
                    title: "Settings",
                    systemImage: "gearshape",
                    message: "Settings are unavailable in this preview.",
                    onOpenSidebar: toggleMenu
                )
            }
        }
    }

    private var currentTrip: TripDisplay? {
        trips.first(where: \.isCurrent)
    }

    private var currentOpenTrip: TripDisplay? {
        trips.first { !$0.isUnassigned && $0.isCurrent }
    }

    private var tripClosingRequestPresented: Binding<Bool> {
        Binding(
            get: { tripClosingRequest != nil },
            set: { if !$0 { tripClosingRequest = nil } }
        )
    }

    private var tripClosingDialogTitle: String {
        let title = tripClosingRequest?.trip.title ?? "this trip"
        return "When should \(title) end?"
    }

    private var tripReplacementRequestPresented: Binding<Bool> {
        Binding(
            get: { tripReplacementRequest != nil },
            set: { if !$0 { tripReplacementRequest = nil } }
        )
    }

    private var tripClosingValidationPresented: Binding<Bool> {
        Binding(
            get: { tripClosingValidationMessage != nil },
            set: { if !$0 { tripClosingValidationMessage = nil } }
        )
    }

    private func captureFlow(for startMode: PhotoPostCaptureStartMode) -> some View {
        PhotoPostCaptureFlow(
            journalService: journalService,
            startMode: startMode,
            onSave: onReloadTrips,
            trips: trips,
            onEntrySaved: reportSavedEntry
        )
    }

    private func reportSavedEntry(_ id: BlogItem.ID, placement: JournalTripPlacement, publishToWeb: Bool) async {
        guard let journalService else { return }
        await actionErrors.reportSavedEntry(placement: placement, publishToWeb: publishToWeb) {
            _ = try await journalService.changePublication(id: id, action: .publish)
        } reload: {
            onReloadTrips()
        }
    }

    private var selectedTrip: TripDisplay? {
        if let selectedTripID,
           let trip = trips.first(where: { $0.id == selectedTripID }) {
            return trip
        }
        if selectedTripID == TripDisplay.unassignedID {
            return .emptyUnassigned
        }
        return nil
    }

    private var selectedJournalTrip: TripDisplay? {
        switch primarySelection {
        case .journal:
            currentTrip
        case .trips:
            selectedTrip
        case .share, .settings:
            nil
        }
    }

    private var currentTripTitle: String {
        currentTrip?.title ?? "Current Trip"
    }

    private var orderedTrips: [TripDisplay] {
        trips.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent {
                return lhs.isCurrent
            }
            if lhs.isUnassigned != rhs.isUnassigned {
                return !lhs.isUnassigned
            }
            if lhs.startLocalDay != rhs.startLocalDay {
                return lhs.startLocalDay > rhs.startLocalDay
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private func sortBinding(for trip: TripDisplay) -> Binding<JournalSortOrder> {
        Binding(
            get: { journalSortOrders[trip.id] ?? (trip.isCurrent ? .newestFirst : .oldestFirst) },
            set: { journalSortOrders[trip.id] = $0 }
        )
    }

    private func journalView(
        for trip: TripDisplay,
        presentationMode: JournalPresentationMode = .trip
    ) -> some View {
        JournalView(
            trip: trip,
            trips: trips,
            presentationMode: presentationMode,
            isLoading: !hasResolvedCurrentTrip || isLoadingAllTrips,
            isLoadingUnassigned: isLoadingUnassigned,
            currentLocationProvider: {
                guard let journalService else { throw IPadShellLocationError.unavailable }
                let location = try await journalService.currentLocation()
                return CLLocationCoordinate2D(
                    latitude: location.latitude,
                    longitude: location.longitude
                )
            },
            reverseGeocodeProvider: { coordinate in
                guard let journalService else { throw IPadShellLocationError.unavailable }
                return try await journalService.placeName(
                    for: WeatherLocation(
                        latitude: coordinate.latitude,
                        longitude: coordinate.longitude
                    )
                )
            },
            historicalWeatherProvider: { location, date in
                guard let journalService else { throw IPadShellLocationError.unavailable }
                return try await journalService.historicalWeather(for: location, near: date)
            },
            onRefresh: onRefresh,
            path: $journalPath,
            onUpdate: { request in update(request, sourceTrip: trip) },
            onUpdateText: updateText,
            onCreateBlogItem: { source, request in createNewBlogItem(request, timeZoneIdentifier: source.timeZoneIdentifier) },
            onDelete: delete,
            onRecover: recoverBlogItem,
            onAddBlogItem: newBlogItemDestination,
            onNewEntry: {
                capturePresentation = .photoPicker
            },
            onEditTrip: {
                tripEditorPresentation = TripEditorPresentation(trip: trip, isCreating: false)
            },
            embedsNavigationStack: true,
            centersHeaderTitle: true,
            onOpenSidebar: toggleMenu,
            onEndTrip: { endTrip(trip) },
            sortOrder: presentationMode == .allEntries
                ? .constant(.newestFirst)
                : sortBinding(for: trip),
            scrollTrigger: presentationMode == .allEntries ? journalScrollTrigger : nil,
            draftStore: draftStore
        )
    }

    private func restorePendingDraftIfNeeded() {
        guard let draftStore, !hasAttemptedDraftRestoration, !trips.isEmpty else { return }
        let drafts = draftStore.pendingDrafts().sorted { $0.updatedAt > $1.updatedAt }
        guard let draft = drafts.first else {
            hasAttemptedDraftRestoration = true
            return
        }
        guard
              let restored = draftStore.restoredJournalDestination(
                  for: draft,
                  in: trips,
                  makeBlankAfterSource: { source in
                      guard let journalService else { return nil }
                      do {
                          return try journalService.makeBlankBlogItemDraft(after: source)
                      } catch {
                          actionErrors.reportMutationFailure(error, action: .startEntry)
                          return nil
                      }
                  }
              )
        else { return }
        hasAttemptedDraftRestoration = true

        if restored.trip.isCurrent {
            primarySelection = .journal
            selectedTripID = nil
        } else {
            primarySelection = .trips
            selectedTripID = restored.trip.id
        }
        Task { @MainActor in
            guard !Task.isCancelled else { return }
            journalPath = [restored.destination]
        }
    }

    private func autoPresentComposeIfRequested() {
        guard !hasAttemptedComposeAutoPresentation else { return }
        guard ProcessInfo.processInfo.arguments.contains("-ui-testing-open-compose") else { return }
        guard !trips.isEmpty || ProcessInfo.processInfo.arguments.contains("-ui-testing-seed-photo-post-draft") else { return }
        hasAttemptedComposeAutoPresentation = true
        capturePresentation = .photoPicker
    }

    private func applyUITestDeepLinksIfRequested() {
        guard !hasAttemptedUITestDeepLinkApplication else { return }
        let arguments = ProcessInfo.processInfo.arguments

        if arguments.contains("-ui-testing-open-detail") {
            guard journalPath.isEmpty else { return }
            guard let trip = currentTrip,
                  let firstItem = firstJournalItem(of: trip) else { return }
            hasAttemptedUITestDeepLinkApplication = true
            primarySelection = .journal
            selectedTripID = nil
            journalPath = [.blogItem(firstItem)]
            return
        }

        if let tabValue = uiTestingArgumentValue("ui-testing-open-tab") {
            hasAttemptedUITestDeepLinkApplication = true
            switch tabValue {
            case "journal": primarySelection = .journal
            case "trips": primarySelection = .trips
            case "share":
                onLoadAllTrips()
                primarySelection = .share
            case "settings": primarySelection = .settings
            default: break
            }
            return
        }

        if arguments.contains("-ui-testing-open-trip-editor") {
            guard let trip = currentTrip else { return }
            hasAttemptedUITestDeepLinkApplication = true
            tripEditorPresentation = TripEditorPresentation(trip: trip, isCreating: false)
        }
    }

    private func uiTestingArgumentValue(_ name: String) -> String? {
        ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("-\(name)=") }
            .map { String($0.dropFirst("-\(name)=".count)) }
    }

    private func firstJournalItem(of trip: TripDisplay) -> BlogItemDisplay? {
        TripDisplay.re_sorted(trip, newestFirst: true).days.first?.blogItems.first
    }

    private func update(_ request: BlogItemUpdateRequest, sourceTrip: TripDisplay? = nil) {
        guard let journalService else { return }
        Task {
            do {
                try await JournalMutationRunner.run {
                    try journalService.updateBlogItem(request)
                }
                try await journalService.refreshPublicationIfNeeded(id: request.id)
                journalPath.removeAll {
                    let item: BlogItemDisplay
                    switch $0 {
                    case .blogItem(let value), .newBlogItem(let value, _):
                        item = value
                    }
                    return item.id == request.id
                }
                let placement = JournalTripPlacement.resolveAfterUpdate(
                    request,
                    sourceItem: sourceTrip?.journalItem(withID: request.id),
                    in: trips
                )
                if sourceTrip?.isUnassigned == true, placement == .unassigned {
                    onReloadUnassigned()
                } else {
                    onReloadTrips()
                }
            } catch {
                actionErrors.reportMutationFailure(error, action: .updateEntry)
            }
        }
    }

    private func updateText(_ id: BlogItem.ID, blogText: String) {
        guard let journalService else { return }
        Task {
            do {
                try await JournalMutationRunner.run {
                    try journalService.updateBlogItemText(id: id, blogText: blogText)
                }
                try await journalService.refreshPublicationIfNeeded(id: id)
                journalPath.removeAll {
                    let item: BlogItemDisplay
                    switch $0 {
                    case .blogItem(let value), .newBlogItem(let value, _):
                        item = value
                    }
                    return item.id == id
                }
                onReloadTrips()
            } catch {
                actionErrors.reportMutationFailure(error, action: .updateEntry)
            }
        }
    }

    private func createNewBlogItem(_ request: BlogItemUpdateRequest, timeZoneIdentifier: String?) {
        guard let journalService else { return }
        let photos = request.photos.compactMap { update -> BlogItemPhotoAssetDraft? in
            guard case .added(let draft) = update else { return nil }
            return draft
        }
        Task {
            do {
                let id = try await JournalMutationRunner.run {
                    try journalService.createBlogItem(
                        blogText: request.blogText,
                        date: request.date,
                        timeZoneIdentifier: timeZoneIdentifier ?? TimeZone.autoupdatingCurrent.identifier,
                        photos: photos,
                        latitude: request.latitude,
                        longitude: request.longitude,
                        showElevation: request.showElevation,
                        showMap: request.showMap,
                        locationName: request.location
                    )
                }
                let placement = JournalTripPlacement.resolve(
                    date: request.date,
                    timeZoneIdentifier: timeZoneIdentifier,
                    photos: photos,
                    in: trips
                )
                onReloadTrips()
                await reportSavedEntry(id, placement: placement, publishToWeb: request.publishOnCreate)
            } catch {
                actionErrors.reportMutationFailure(error, action: .createEntry)
            }
        }
    }

    private func newBlogItemDestination(after item: BlogItemDisplay) -> JournalDestination? {
        guard let journalService else { return nil }
        do {
            let draft = try journalService.makeBlankBlogItemDraft(after: item)
            return .newBlogItem(draft, after: item)
        } catch {
            actionErrors.reportMutationFailure(error, action: .startEntry)
            return nil
        }
    }

    private func delete(_ item: BlogItemDisplay) {
        guard let journalService else { return }
        Task {
            do {
                try await journalService.refreshPublicationIfNeeded(id: item.id, deleting: true)
                try await JournalMutationRunner.run {
                    try journalService.deleteBlogItem(id: item.id)
                }
                onReloadTrips()
            } catch {
                actionErrors.reportMutationFailure(error, action: .deleteEntry)
            }
        }
    }

    private func recoverBlogItem(_ id: BlogItem.ID) {
        guard let journalService else { return }
        Task {
            do {
                try await JournalMutationRunner.run {
                    try journalService.recoverBlogItem(id: id)
                }
                onReloadTrips()
            } catch {
                actionErrors.reportMutationFailure(error, action: .recoverEntry)
            }
        }
    }

    private func updateTripDetails(
        _ trip: TripDisplay,
        title: String,
        description: String,
        startLocalDay: String,
        endLocalDay: String?,
        createsTrip: Bool
    ) {
        if createsTrip {
            createTrip(
                title: title,
                description: description,
                startLocalDay: startLocalDay,
                endLocalDay: endLocalDay
            )
            return
        }
        guard let journalService else {
            tripEditorPresentation = nil
            return
        }
        Task {
            do {
                try await JournalMutationRunner.run {
                    try journalService.updateTripDetails(
                        id: trip.id,
                        title: title,
                        description: description,
                        startLocalDay: startLocalDay,
                        endLocalDay: endLocalDay
                    )
                }
                tripEditorPresentation = nil
                onReloadTrips()
            } catch {
                actionErrors.reportMutationFailure(error, action: .updateTrip)
            }
        }
    }

    private func beginEditingTrip(_ trip: TripDisplay) {
        guard !trip.isUnassigned else { return }
        tripEditorPresentation = TripEditorPresentation(trip: trip, isCreating: false)
    }

    private func beginDeletingTrip(_ trip: TripDisplay) {
        guard !trip.isUnassigned else { return }
        tripPendingDeletion = trip
        tripDeletionMode = nil
    }

    private func confirmTripDeletion(_ mode: TripDeletionMode) {
        guard let trip = tripPendingDeletion else { return }
        guard let journalService else {
            trips.removeAll { $0.id == trip.id }
            clearTripDeletionState()
            return
        }

        Task {
            do {
                try await JournalMutationRunner.run {
                    try journalService.deleteTrip(id: trip.id)
                }
                if selectedTripID == trip.id {
                    selectedTripID = nil
                    journalPath = []
                }
                clearTripDeletionState()
                onReloadTrips()
            } catch {
                clearTripDeletionState()
                actionErrors.reportMutationFailure(error, action: .deleteTrip)
            }
        }
    }

    private func createTrip(
        title: String,
        description: String,
        startLocalDay: String,
        endLocalDay: String?
    ) {
        guard journalService != nil else {
            tripEditorPresentation = nil
            return
        }
        if endLocalDay == nil, let currentOpenTrip {
            guard let request = TripClosingWorkflow.replacementRequest(
                oldTrip: currentOpenTrip,
                title: title,
                description: description,
                startLocalDay: startLocalDay
            ) else {
                tripClosingValidationMessage = TripClosingWorkflow.invalidReplacementMessage(for: currentOpenTrip)
                return
            }
            tripReplacementRequest = request
            return
        }
        guard let journalService else { return }
        Task {
            do {
                _ = try await JournalMutationRunner.run {
                    try journalService.createTrip(
                        title: title,
                        description: description,
                        startLocalDay: startLocalDay,
                        endLocalDay: endLocalDay
                    )
                }
                tripEditorPresentation = nil
                primarySelection = .journal
                isShowingMenu = false
                selectedTripID = nil
                onReloadTrips()
            } catch {
                actionErrors.reportMutationFailure(error, action: .createTrip)
            }
        }
    }

    private func endTrip(_ trip: TripDisplay) {
        let todayLocalDay = localDay(from: Date())
        let plan = TripClosurePlanner.endPlan(
            entryLocalDays: trip.days.map(\.localDay),
            todayLocalDay: todayLocalDay
        )
        if let automaticallySelectedDay = plan.automaticallySelectedDay {
            guard automaticallySelectedDay >= trip.startLocalDay else {
                tripClosingValidationMessage = TripClosingWorkflow.invalidEndMessage(for: trip)
                return
            }
            finishEndingTrip(trip, on: automaticallySelectedDay)
            return
        }
        guard let request = TripClosingWorkflow.closureRequest(for: trip, todayLocalDay: todayLocalDay) else {
            tripClosingValidationMessage = TripClosingWorkflow.invalidEndMessage(for: trip)
            return
        }
        tripClosingRequest = request
    }

    private func finishEndingTrip(_ trip: TripDisplay, on endLocalDay: String) {
        guard let journalService else { return }
        Task {
            do {
                try await JournalMutationRunner.run {
                    try journalService.endTrip(id: trip.id, endLocalDay: endLocalDay)
                }
                primarySelection = .journal
                isShowingMenu = false
                selectedTripID = nil
                journalPath = []
                onReloadTrips()
            } catch {
                if error as? JournalServiceError == .invalidTripRange {
                    tripClosingValidationMessage = TripClosingWorkflow.invalidEndMessage(for: trip)
                } else {
                    actionErrors.reportMutationFailure(error, action: .endTrip)
                }
            }
        }
    }

    private func replaceOpenTrip(with request: TripReplacementRequest) {
        guard let journalService else { return }
        Task {
            do {
                _ = try await JournalMutationRunner.run {
                    try journalService.replaceOpenTrip(
                        id: request.oldTrip.id,
                        title: request.title,
                        description: request.description,
                        startLocalDay: request.startLocalDay
                    )
                }
                tripEditorPresentation = nil
                primarySelection = .journal
                isShowingMenu = false
                selectedTripID = nil
                onReloadTrips()
            } catch {
                if error as? JournalServiceError == .invalidTripRange {
                    tripClosingValidationMessage = TripClosingWorkflow.invalidReplacementMessage(for: request.oldTrip)
                } else {
                    actionErrors.reportMutationFailure(error, action: .createTrip)
                }
            }
        }
    }

    private func startNewTrip() {
        let trip = TripDisplay(
            title: "",
            description: "",
            startLocalDay: localDay(from: Date()),
            endLocalDay: nil,
            days: []
        )
        tripEditorPresentation = TripEditorPresentation(trip: trip, isCreating: true)
    }

    private func closeMenu() {
        guard verticalSizeClass != .compact else { return }
        withTransaction(Transaction(animation: nil)) {
            isShowingMenu = false
        }
    }

    private func toggleMenu() {
        withTransaction(Transaction(animation: nil)) {
            isShowingMenu.toggle()
        }
    }

    private func clearTripDeletionState() {
        tripPendingDeletion = nil
        tripDeletionMode = nil
    }

    private var tripDeletionChoicePresented: Binding<Bool> {
        Binding(
            get: { tripPendingDeletion != nil && tripDeletionMode == nil },
            set: { isPresented in
                if !isPresented && tripDeletionMode == nil {
                    clearTripDeletionState()
                }
            }
        )
    }

    private var tripDeletionConfirmationPresented: Binding<Bool> {
        Binding(
            get: { tripPendingDeletion != nil && tripDeletionMode != nil },
            set: { isPresented in
                if !isPresented {
                    clearTripDeletionState()
                }
            }
        )
    }

    private func localDay(from date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }
}

private enum IPadShellLocationError: Error {
    case unavailable
}

private struct IPadScreenHeader: View {
    let title: String
    var trailingSystemImage: String?
    var trailingAccessibilityLabel: String?
    let onOpenSidebar: () -> Void
    var onTrailingAction: (() -> Void)?
    @State private var menuLeadingPadding: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .center, spacing: 28) {
                Button {
                    onOpenSidebar()
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppColors.controlTint)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .accessibilityLabel("Show menu")
                .padding(.leading, menuLeadingPadding)

                Text(title)
                    .font(AppTypography.screenTitle)
                    .foregroundStyle(.primary)
                    .frame(height: 44)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let trailingSystemImage, let onTrailingAction {
                    Button {
                        onTrailingAction()
                    } label: {
                        Image(systemName: trailingSystemImage)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(AppColors.controlTint)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel(trailingAccessibilityLabel ?? "Action")
                } else {
                    Color.clear
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 18)
            .safeAreaPadding(.top, 8)
            .onChange(of: proxy.size) { _, _ in
                updateMenuLeadingPadding(animated: true, value: 42)
            }
        }
        .frame(height: 60)
        .onAppear {
            updateMenuLeadingPadding(animated: false, value: 42)
        }
    }

    private func updateMenuLeadingPadding(animated: Bool, value: CGFloat) {
        let newPadding = IPadWindowChrome.hasVisibleTrafficLights ? value : 0
        if animated {
            withAnimation(.easeInOut(duration: 0.5)) {
                menuLeadingPadding = newPadding
            }
        } else {
            menuLeadingPadding = newPadding
        }
    }
}

private struct IPadPrimarySidebarRow: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? Color.black : Color.primary)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct IPadComposeButton: View {
    let onCompose: () -> Void
    let onComposeLongPress: () -> Void
    @State private var isPressActive = false
    @State private var didTriggerLongPress = false
    @State private var longPressWorkItem: DispatchWorkItem?

    var body: some View {
        Label("New Entry", systemImage: "square.and.pencil")
            .font(.headline)
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(AppColors.controlTint, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
            .highPriorityGesture(pressGesture)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("New Entry")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("New BlogItem")
            .accessibilityAction {
                onCompose()
            }
    }

    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isPressActive else { return }
                isPressActive = true
                didTriggerLongPress = false
                scheduleLongPress()
            }
            .onEnded { _ in
                longPressWorkItem?.cancel()
                longPressWorkItem = nil

                defer {
                    isPressActive = false
                    didTriggerLongPress = false
                }

                guard !didTriggerLongPress else { return }
                onCompose()
            }
    }

    private func scheduleLongPress() {
        longPressWorkItem?.cancel()

        let workItem = DispatchWorkItem {
            guard isPressActive, !didTriggerLongPress else { return }
            didTriggerLongPress = true
            onComposeLongPress()
        }
        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: workItem)
    }
}

private struct IPadTripSidebarRow: View {
    let trip: TripDisplay

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(AppTypography.listTitle)
                .foregroundStyle(trip.isUnassigned ? AppColors.alertRed : .primary)
                .lineLimit(1)

            if let description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.72))
                    .lineLimit(2)
            }

            if let dateSummary {
                Text(dateSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(.rect)
    }

    private var title: String {
        trip.isUnassigned ? "Unassigned entries" : trip.title
    }

    private var description: String? {
        if trip.isUnassigned {
            return "Entries outside any trip"
        }
        return trip.description.isEmpty ? nil : trip.description
    }

    private var dateSummary: String? {
        if trip.isUnassigned {
            return nil
        }

        guard let startDate = Self.tripRowDate(from: trip.startLocalDay) else {
            return nil
        }

        if trip.isCurrent || trip.endLocalDay == nil {
            return "Started on \(Self.formattedTripRowDate(startDate, includeYear: true))"
        }

        guard let endLocalDay = trip.endLocalDay,
              let endDate = Self.tripRowDate(from: endLocalDay) else {
            return "Started on \(Self.formattedTripRowDate(startDate, includeYear: true))"
        }

        let includeYear = !Calendar.autoupdatingCurrent.isDate(startDate, equalTo: endDate, toGranularity: .year)
        return "Started on \(Self.formattedTripRowDate(startDate, includeYear: includeYear)), ended on \(Self.formattedTripRowDate(endDate, includeYear: includeYear))"
    }

    private static func tripRowDate(from localDay: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: localDay)
    }

    private static func formattedTripRowDate(_ date: Date, includeYear: Bool) -> String {
        date.formatted(
            .dateTime
                .day()
                .month(.wide)
                .year(includeYear ? .defaultDigits : .omitted)
        )
    }
}

private struct IPadPlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String
    let onOpenSidebar: () -> Void
    let actionTitle: String?
    let onAction: (() -> Void)?

    init(
        title: String,
        systemImage: String,
        message: String,
        onOpenSidebar: @escaping () -> Void,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.message = message
        self.onOpenSidebar = onOpenSidebar
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                IPadScreenHeader(
                    title: title,
                    onOpenSidebar: onOpenSidebar
                )

                ContentUnavailableView {
                    Label(title, systemImage: systemImage)
                } description: {
                    Text(message)
                } actions: {
                    if let actionTitle, let onAction {
                        Button(actionTitle, systemImage: "plus", action: onAction)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

private struct IPadSecondaryPlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ContentUnavailableView(
            title,
            systemImage: systemImage,
            description: Text(message)
        )
        .navigationTitle(title)
    }
}

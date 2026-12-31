import SwiftUI
import UIKit
import ImageIO
import MapKit
import CoreLocation
import WeatherKit

struct JournalHeaderPresentation: Equatable {
    let progress: CGFloat

    init(scrollOffset: CGFloat, collapseDistance: CGFloat = 120) {
        progress = min(max(scrollOffset / max(collapseDistance, 1), 0), 1)
    }

    var sizeProgress: CGFloat {
        min(progress * 2, 1)
    }

    var positionProgress: CGFloat {
        max((progress - 0.5) * 2, 0)
    }
}

struct JournalCompactTitleLayout: Equatable {
    let width: CGFloat
    let offset: CGFloat

    init(containerWidth: CGFloat, measuredTitleWidth: CGFloat, sideReservation: CGFloat = 52) {
        let availableWidth = max(0, containerWidth - (sideReservation * 2))
        width = min(availableWidth, max(44, measuredTitleWidth + 28))
        offset = (containerWidth - width) / 2
    }
}

enum JournalPresentationMode: Equatable {
    case allEntries
    case trip
}

struct JournalTitlePresentation: Equatable {
    let title: String

    init(
        scrollOffset: CGFloat,
        firstVisibleDayID: DayPostDisplay.ID?,
        tripTitleByDayID: [DayPostDisplay.ID: String],
        mode: JournalPresentationMode,
        search: JournalSearch? = nil
    ) {
        let header = JournalHeaderPresentation(scrollOffset: scrollOffset)
        guard mode == .allEntries, header.sizeProgress == 1 else {
            title = "Journal"
            return
        }
        title = search?.query ?? firstVisibleDayID.flatMap { tripTitleByDayID[$0] } ?? "Journal"
    }
}

struct JournalView: View {
    let trip: TripDisplay
    let trips: [TripDisplay]
    let presentationMode: JournalPresentationMode
    let isLoading: Bool
    let isLoadingUnassigned: Bool
    let currentLocationProvider: @MainActor () async throws -> CLLocationCoordinate2D
    let reverseGeocodeProvider: (CLLocationCoordinate2D) async throws -> String?
    let historicalWeatherProvider: (WeatherLocation, Date) async throws -> WeatherCapture?
    let onRefresh: () async -> Void
    let onUpdate: (BlogItemUpdateRequest) -> Void
    let onUpdateText: (BlogItem.ID, String) -> Void
    let onCreateBlogItem: (BlogItemDisplay, BlogItemUpdateRequest) -> Void
    let onDelete: (BlogItemDisplay) -> Void
    let onRecover: (BlogItem.ID) -> Void
    let onAddBlogItem: (BlogItemDisplay) -> JournalDestination?
    let onNewEntry: () -> Void
    let onEditTrip: () -> Void
    let onEndTrip: () -> Void
    let embedsNavigationStack: Bool
    let centersHeaderTitle: Bool
    let onOpenSidebar: (() -> Void)?
    let showsNavigationBackButton: Bool
    let onTripSubdetailVisibilityChange: (Bool) -> Void
    let draftStore: JournalEditorDraftStore?
    @Binding var path: [JournalDestination]
    @Binding var sortOrder: JournalSortOrder
    let scrollTrigger: UUID?

    @Environment(\.dismiss) private var dismiss
    @State private var scrollOffset = CGFloat.zero
    @State private var scrollPosition = ScrollPosition()
    @State private var addedItemDestination: JournalDestination?
    @State private var displayedTripStorage: TripDisplay
    @State private var searchText = ""
    @State private var submittedSearch: JournalSearch?
    @FocusState private var searchFocused: Bool

    private var displayedTrip: TripDisplay {
        displayedTripStorage
    }

    private var readingEdge: Edge {
        if submittedSearch != nil { return .top }
        let isClosedTrip = presentationMode == .trip && !trip.isUnassigned && !trip.isCurrent
        let openingOrder: JournalSortOrder = isClosedTrip ? .oldestFirst : .newestFirst
        return sortOrder == openingOrder ? .top : .bottom
    }

    private var isInlineEditingEnabled: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    init(
        trip: TripDisplay,
        trips: [TripDisplay] = [],
        presentationMode: JournalPresentationMode = .trip,
        isLoading: Bool = false,
        isLoadingUnassigned: Bool = false,
        currentLocationProvider: @escaping @MainActor () async throws -> CLLocationCoordinate2D = {
            CLLocationCoordinate2D(latitude: 51.5074, longitude: -0.1278)
        },
        reverseGeocodeProvider: @escaping (CLLocationCoordinate2D) async throws -> String? = { _ in nil },
        historicalWeatherProvider: @escaping (WeatherLocation, Date) async throws -> WeatherCapture? = { _, _ in nil },
        onRefresh: @escaping () async -> Void = {},
        path: Binding<[JournalDestination]> = .constant([]),
        onUpdate: @escaping (BlogItemUpdateRequest) -> Void = { _ in },
        onUpdateText: @escaping (BlogItem.ID, String) -> Void = { _, _ in },
        onCreateBlogItem: @escaping (BlogItemDisplay, BlogItemUpdateRequest) -> Void = { _, _ in },
        onDelete: @escaping (BlogItemDisplay) -> Void = { _ in },
        onRecover: @escaping (BlogItem.ID) -> Void = { _ in },
        onAddBlogItem: @escaping (BlogItemDisplay) -> JournalDestination? = { _ in nil },
        onNewEntry: @escaping () -> Void = {},
        onEditTrip: @escaping () -> Void = {},
        embedsNavigationStack: Bool = true,
        centersHeaderTitle: Bool = false,
        onOpenSidebar: (() -> Void)? = nil,
        showsNavigationBackButton: Bool = false,
        onTripSubdetailVisibilityChange: @escaping (Bool) -> Void = { _ in },
        onEndTrip: @escaping () -> Void = {},
        sortOrder: Binding<JournalSortOrder> = .constant(.newestFirst),
        scrollTrigger: UUID? = nil,
        draftStore: JournalEditorDraftStore? = nil
    ) {
        self.trip = trip
        self.trips = trips
        self.presentationMode = presentationMode
        self.isLoading = isLoading
        self.isLoadingUnassigned = isLoadingUnassigned
        self.currentLocationProvider = currentLocationProvider
        self.reverseGeocodeProvider = reverseGeocodeProvider
        self.historicalWeatherProvider = historicalWeatherProvider
        self.onRefresh = onRefresh
        self.onUpdate = onUpdate
        self.onUpdateText = onUpdateText
        self.onCreateBlogItem = onCreateBlogItem
        self.onDelete = onDelete
        self.onRecover = onRecover
        self.onAddBlogItem = onAddBlogItem
        self.onNewEntry = onNewEntry
        self.onEditTrip = onEditTrip
        self.embedsNavigationStack = embedsNavigationStack
        self.centersHeaderTitle = centersHeaderTitle
        self.onOpenSidebar = onOpenSidebar
        self.showsNavigationBackButton = showsNavigationBackButton
        self.onTripSubdetailVisibilityChange = onTripSubdetailVisibilityChange
        self.onEndTrip = onEndTrip
        self.draftStore = draftStore
        _path = path
        _sortOrder = sortOrder
        self.scrollTrigger = scrollTrigger
        _displayedTripStorage = State(
            initialValue: TripDisplay.re_sorted(trip, newestFirst: sortOrder.wrappedValue == .newestFirst)
        )
    }

    var body: some View {
        GeometryReader { proxy in
            rootContent
                .environment(\.journalViewportSize, proxy.size)
        }
            .onChange(of: sortOrder) {
                refreshDisplayedTrip()
                scrollPosition.scrollTo(edge: trip.isCurrent ? .top : readingEdge)
            }
            .onChange(of: trip) { oldTrip, newTrip in
                refreshDisplayedTrip()
                if oldTrip.id != newTrip.id { scrollPosition.scrollTo(edge: readingEdge) }
            }
    }

    @ViewBuilder
    private var rootContent: some View {
        if embedsNavigationStack {
            NavigationStack(path: $path) {
                content
                    .navigationDestination(for: JournalDestination.self) { destination in
                        destinationView(destination)
                    }
            }
        } else {
            content
        }
    }

    private var content: some View {
        ScrollView {
            if presentationMode == .allEntries {
                searchField
            }
            if isLoading && displayedTrip.days.isEmpty {
                ProgressView("Loading journal…")
                    .containerRelativeFrame(.vertical)
            } else if isLoadingUnassigned && displayedTrip.isUnassigned && displayedTrip.days.isEmpty {
                ProgressView("Loading unassigned entries…")
                    .containerRelativeFrame(.vertical)
            } else if displayedTrip.isUnassigned && displayedTrip.days.isEmpty {
                ContentUnavailableView(
                    "No Unassigned Entries",
                    systemImage: "tray",
                    description: Text("All entries belong to a trip.")
                )
                .containerRelativeFrame(.vertical)
            } else if let submittedSearch, displayedTrip.days.isEmpty {
                ContentUnavailableView.search(text: submittedSearch.query)
            } else if displayedTrip.days.isEmpty {
                EmptyBlogPlaceholderView(
                    title: "No entries",
                    message: "You will see a list of your blog entries here",
                    actionTitle: "New Entry",
                    onAction: onNewEntry
                )
                .containerRelativeFrame(.vertical)
            } else {
                LazyVStack(alignment: .leading, spacing: 34) {
                    ForEach(Array(displayedTrip.days.enumerated()), id: \.element.id) { index, day in
                        let sourceTrip = presentationMode == .allEntries
                            ? TripDisplay.tripContaining(localDay: day.localDay, in: trips)
                            : displayedTrip
                        let progress = sourceTrip.flatMap { trip in
                            JournalDayProgress(
                                startLocalDay: trip.startLocalDay,
                                dayLocalDay: day.localDay,
                                endLocalDay: trip.endLocalDay ?? JournalDayProgress.localDay(from: Date())
                            )
                        }
                        DayPostSection(
                            dayPost: day,
                            dayNumber: progress?.dayNumber,
                            totalDays: progress?.totalDays,
                            showsNewestFirst: false,
                            showsActions: presentationMode == .trip && !displayedTrip.isUnassigned,
                            blogItemDestination: embedsNavigationStack ? nil : { item in
                                AnyView(destinationView(.blogItem(item)))
                            },
                            onAddBlogItem: displayedTrip.isUnassigned ? nil : { item in
                                addedItemDestination = onAddBlogItem(item)
                            },
                            inlineEditingEnabled: isInlineEditingEnabled,
                            onUpdate: onUpdate,
                            onUpdateText: onUpdateText,
                            onDelete: onDelete,
                            onRecover: onRecover
                        )
                        .id(day.id)
                        if index < displayedTrip.days.count - 1 { Divider() }
                    }
                }
                .padding(.horizontal, presentationMode == .allEntries ? 0 : 18)
                .padding(.vertical, 16)
                .scrollTargetLayout()
                .environment(\.journalSearch, submittedSearch)
            }
        }
        .refreshable { await onRefresh() }
        .scrollDismissesKeyboard(.immediately)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, newOffset in
            scrollOffset = newOffset
        }
        // A day can contain enough entries to be taller than the viewport. The
        // default 50% threshold then reports no visible target while the reader
        // is still inside that day, which incorrectly resets the title to Journal.
        .onScrollTargetVisibilityChange(idType: DayPostDisplay.ID.self, threshold: 0.01) { visibleDayIDs in
            guard let topmostVisibleDayID = visibleDayIDs.first else { return }
            firstVisibleDayID = topmostVisibleDayID
        }
        .padding(.horizontal, presentationMode == .allEntries ? 18 : 0)
        .safeAreaInset(edge: .top) { tripHeader.padding(.horizontal, 18) }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(
            isPresented: Binding(
                get: { addedItemDestination != nil },
                set: { if !$0 { addedItemDestination = nil } }
            )
        ) {
            if let addedItemDestination {
                destinationView(addedItemDestination)
            }
        }
        .onAppear {
            if !embedsNavigationStack {
                onTripSubdetailVisibilityChange(false)
            }
        }
        .scrollPosition($scrollPosition)
        .defaultScrollAnchor(readingEdge == .top ? .top : .bottom, for: .initialOffset)
        .onChange(of: displayedTrip.days.isEmpty) { _, isEmpty in
            // The initial anchor already positions the Journal below its expanded header.
            // Scrolling again when the first days arrive slides Search under the header.
            if !isEmpty && (presentationMode == .trip || submittedSearch != nil) {
                scrollPosition.scrollTo(edge: readingEdge)
            }
        }
        .onChange(of: scrollTrigger) {
            withAnimation { scrollPosition.scrollTo(edge: readingEdge) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search", text: $searchText)
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { submitSearch() }
            if !searchText.isEmpty || submittedSearch != nil {
                Button {
                    searchText = ""
                    submitSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.orange)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 12))
    }

    private func submitSearch() {
        submittedSearch = JournalSearch(searchText)
        searchFocused = false
        refreshDisplayedTrip()
        scrollPosition.scrollTo(edge: readingEdge)
    }

    private func refreshDisplayedTrip() {
        displayedTripStorage = submittedSearch?.results(in: trip)
            ?? TripDisplay.re_sorted(trip, newestFirst: sortOrder == .newestFirst)
    }

    @ViewBuilder
    private func destinationView(_ destination: JournalDestination) -> some View {
        switch destination {
        case .blogItem(let item):
            BlogItemDetailView(
                item: trip.journalItem(withID: item.id) ?? item,
                trips: trips,
                currentLocationProvider: currentLocationProvider,
                reverseGeocodeProvider: reverseGeocodeProvider,
                historicalWeatherProvider: historicalWeatherProvider,
                onUpdate: onUpdate,
                onDelete: onDelete,
                draftStore: draftStore,
                draftDestination: draftStore.map { _ in .editing(itemID: item.id) }
            )
            .toolbar(.hidden, for: .tabBar)
            .onAppear { onTripSubdetailVisibilityChange(true) }
        case .newBlogItem(let item, let source):
            BlogItemDetailView(
                item: item,
                trips: trips,
                currentLocationProvider: currentLocationProvider,
                reverseGeocodeProvider: reverseGeocodeProvider,
                historicalWeatherProvider: historicalWeatherProvider,
                onUpdate: onUpdate,
                onCreate: { onCreateBlogItem(source, $0) },
                onDelete: onDelete,
                isNewItem: true,
                draftStore: draftStore,
                draftDestination: draftStore.map { _ in .newItem(sourceID: source.id) }
            )
            .toolbar(.hidden, for: .tabBar)
            .onAppear { onTripSubdetailVisibilityChange(true) }
        }
    }

    private var tripHeader: some View {
        GeometryReader { proxy in
            let presentation = JournalHeaderPresentation(scrollOffset: headerScrollOffset)
            let progress = presentation.progress
            let sizeProgress = presentation.sizeProgress
            let positionProgress = presentation.positionProgress
            let actionReservation: CGFloat = onOpenSidebar == nil ? 52 : 68
            let reservesLeadingAction = onOpenSidebar != nil || showsNavigationBackButton
            let isFloatingSearchTitle = submittedSearch != nil && sizeProgress == 1
            let expandedWidth = max(
                0,
                proxy.size.width - (actionReservation * (reservesLeadingAction ? 2 : 1))
            )
            let title = presentationMode == .trip
                ? trip.title
                : JournalTitlePresentation(
                    // Trip names follow the Journal's actual scroll position. A search
                    // term appears whenever its floating header is presented.
                    scrollOffset: submittedSearch == nil ? scrollOffset : headerScrollOffset,
                    firstVisibleDayID: firstVisibleDayID,
                    tripTitleByDayID: tripTitleByDayID,
                    mode: presentationMode,
                    search: submittedSearch
                ).title
            let measuredTitleWidth = ceil(
                (title as NSString).size(
                    withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .bold)]
                ).width
            )
            let compactLayout = JournalCompactTitleLayout(
                containerWidth: proxy.size.width,
                measuredTitleWidth: measuredTitleWidth
            )
            let expandedOffset = reservesLeadingAction ? actionReservation : 0
            let searchLeadingInset: CGFloat = isFloatingSearchTitle && reservesLeadingAction ? 52 : 0
            // Balance the menu clearance while the title fits. A long query can use the trailing space.
            let remainingTitleSpace = proxy.size.width - searchLeadingInset - measuredTitleWidth - 28
            let searchTrailingInset = min(searchLeadingInset, max(0, remainingTitleSpace))
            let titleWidth = expandedWidth + (compactLayout.width - expandedWidth) * sizeProgress
            let titleOffset = expandedOffset + (compactLayout.offset - expandedOffset) * positionProgress

            ZStack(alignment: .topLeading) {
                Color.clear

                if let onOpenSidebar {
                    Button(action: onOpenSidebar) {
                        Image(systemName: "line.3.horizontal")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AppColors.controlTint)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .accessibilityLabel("Show menu")
                } else if showsNavigationBackButton {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AppColors.controlTint)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .glassEffect(.regular, in: .circle)
                    .accessibilityLabel("Back")
                }

            Text(title)
                .font(
                    sizeProgress == 0
                        ? AppTypography.screenTitle
                        : .system(
                            size: 34 - (17 * sizeProgress),
                            weight: .bold,
                            design: .rounded
                        )
                )
                .multilineTextAlignment(.leading)
                .lineLimit(sizeProgress < 1 ? nil : 1)
                .padding(.horizontal, 14 * sizeProgress)
                .padding(.vertical, 9 * sizeProgress)
                .frame(width: isFloatingSearchTitle ? nil : titleWidth, alignment: sizeProgress < 1 ? .leading : .center)
                .background(.regularMaterial.opacity(progress), in: .capsule)
                .accessibilityIdentifier("Journal trip title")
                .frame(maxWidth: isFloatingSearchTitle ? .infinity : nil)
                .padding(.leading, searchLeadingInset)
                .padding(.trailing, searchTrailingInset)
                .offset(x: isFloatingSearchTitle ? 0 : titleOffset)

            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                if presentationMode == .trip && !trip.isUnassigned {
                    Menu {
                        Button(sortOrder.toggleLabel, systemImage: "arrow.up.arrow.down") {
                            sortOrder = sortOrder == .newestFirst ? .oldestFirst : .newestFirst
                        }
                        Button("Edit Trip", systemImage: "square.and.pencil", action: onEditTrip)
                        if trip.isCurrent {
                            Button("End Trip", systemImage: "flag.checkered", action: onEndTrip)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(AppColors.controlTint)
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: .circle)
                    }
                    .accessibilityLabel("Trip actions")
                }
            }
            .animation(.easeInOut(duration: 0.18), value: title)
            .animation(.easeInOut(duration: 0.2), value: presentation)
        }
        .frame(height: 92)
        .padding(.vertical, 8)
    }

    private var headerScrollOffset: CGFloat {
        if ProcessInfo.processInfo.arguments.contains("-ui-testing-collapsed-journal-header") {
            return 120
        }
        return scrollOffset
    }

    private var tripTitleByDayID: [DayPostDisplay.ID: String] {
        Dictionary(uniqueKeysWithValues: displayedTrip.days.map { day in
            let title = TripDisplay.tripContaining(localDay: day.localDay, in: trips)?.title ?? "Journal"
            return (day.id, title)
        })
    }

    @State private var firstVisibleDayID: DayPostDisplay.ID?
}

extension EnvironmentValues {
    @Entry var publicationJournal: JournalService? = nil
}

struct BlogItemDetailView: View {
    @Environment(\.publicationJournal) private var publicationJournal
    @State private var confirmedPublication: Bool?
    @State private var changingPublication = false
    @State private var publicationFailure: String?
    @State private var retryAction: WebsitePublishingService.EntryAction?
    private struct EditablePhoto: Identifiable {
        let id: UUID
        var existing: PhotoItemDisplay?
        var draft: BlogItemPhotoAssetDraft?
        var preview: UIImage?
        var dataLoader: SharedPhotoLibraryDataLoader?

        var caption: String {
            get { existing?.caption ?? draft?.photoCaption ?? "" }
            set {
                if existing != nil { existing?.caption = newValue }
                if draft != nil { draft?.photoCaption = newValue }
            }
        }

        var date: Date {
            existing?.date ?? draft?.photoDate ?? Date()
        }
    }

    /// The automatic state an editor session arrives at without user edits.
    ///
    /// Initialised from the item and advanced only by `loadInitialMetadataIfNeeded`,
    /// so camera-captured enrichment (location/weather) does not count as a user
    /// edit when deciding whether cancelling needs a confirmation.
    nonisolated struct BlogItemCancelBaseline: Equatable {
        var location: String
        var temperatureText: String
        var condition: String
        var date: Date
    }

    private let originalItem: BlogItemDisplay
    private let trips: [TripDisplay]
    private let currentLocationProvider: @MainActor () async throws -> CLLocationCoordinate2D
    private let reverseGeocodeProvider: (CLLocationCoordinate2D) async throws -> String?
    private let historicalWeatherProvider: (WeatherLocation, Date) async throws -> WeatherCapture?
    private let onUpdate: (BlogItemUpdateRequest) -> Void
    private let onCreate: ((BlogItemUpdateRequest) -> Void)?
    private let onDelete: (BlogItemDisplay) -> Void
    private let isNewItem: Bool
    private let allowsDeletion: Bool
    private let canSave: Bool
    private let isSaving: Bool
    private let dismissAfterSave: Bool
    private let usesCurrentLocationForNewItem: Bool
    private let draftStore: JournalEditorDraftStore?
    private let draftDestination: JournalEditorDraftStore.Destination?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var blogText: String
    @State private var date: Date
    @State private var location: String
    @State private var latitude: Double?
    @State private var longitude: Double?
    @State private var altitude: Double?
    @State private var altitudeText: String
    @State private var showElevation: Bool
    @State private var showMap: Bool
    @State private var publishOnCreate = false
    @State private var temperature: Double
    @State private var temperatureText: String
    @State private var condition: String
    @State private var photos: [EditablePhoto]
    @State private var draggingPhotoID: UUID?
    @State private var dragSourceIndex: Int?
    @State private var photoDropIndex: Int?
    @State private var photoDragTranslation: CGFloat = 0
    @State private var isShowingPhotoPicker = false
    @State private var selectedMapCoordinate: LocationPickerCoordinate?
    @State private var isLoadingLocationPicker = false
    @State private var isResolvingPlaceName = false
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingCancelConfirmation = false
    @State private var didReorderPhotos = false
    @State private var cancelBaseline: BlogItemCancelBaseline
    @State private var errorMessage: String?
    @State private var locationErrorMessage: String?
    @State private var notices = JournalActionErrorState()
    @State private var hasLoadedInitialMetadata = false
    @State private var hasRestoredDraft = false
    @State private var hasEditedDate = false
    @State private var lastPersistedDraft: JournalEditorDraft?

    private let photoLiftAnimation = Animation.easeInOut(duration: 0.1)

    private func changePublication(_ action: WebsitePublishingService.EntryAction, using journal: JournalService) {
        guard !changingPublication else { return }
        changingPublication = true
        Task {
            defer { changingPublication = false }
            do {
                confirmedPublication = try await journal.changePublication(id: originalItem.id, action: action)
                retryAction = nil
                publicationFailure = nil
            } catch {
                AppTelemetry.log("Entry website update failed", category: "publishing", level: .error, error: error)
                publicationFailure = (action == .withdraw ? "Still published. " : "") + error.localizedDescription
                retryAction = action == .publish ? .check : action
            }
        }
    }
    private let photoReflowAnimation = Animation.spring(
        response: 0.2,
        dampingFraction: 0.82,
        blendDuration: 0
    )
    @State private var activeOriginalLoadIDs: Set<UUID> = []
    @FocusState private var isBlogTextFocused: Bool
    @FocusState private var focusedPhotoCaptionID: UUID?
    @State private var editorFrame = CGRect.zero
    @State private var keyboardFrame = CGRect.null
    @ScaledMetric(relativeTo: .body) private var photoCaptionAndRowSpacing: CGFloat = 64

    private var photoFilmstripContent: some View {
        // Keep the dragged cell mounted while its layout slot scrolls offscreen.
        HStack(alignment: .top, spacing: 12) {
            ForEach(photos) { photo in
                let position = photoPosition(for: photo.id)
                photoEditor(photo: photoBinding(for: photo))
                    .frame(width: detailPhotoSize.width)
                    .offset(x: photoCellOffset(for: photo.id))
                    .zIndex(draggingPhotoID == photo.id ? 1 : 0)
                    .animation(
                        draggingPhotoID == photo.id ? nil : photoReflowAnimation,
                        value: photoDropIndex
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("Imported photo \(position + 1)")
                    .accessibilityValue(
                        photo.draft?.photoLibraryAssetIdentifier
                            ?? photo.existing?.id.uuidString
                            ?? ""
                    )
            }

            addPhotoFilmstripTile
        }
    }

    init(
        item: BlogItemDisplay,
        trips: [TripDisplay] = [],
        currentLocationProvider: @escaping @MainActor () async throws -> CLLocationCoordinate2D = {
            CLLocationCoordinate2D(latitude: 51.5074, longitude: -0.1278)
        },
        reverseGeocodeProvider: @escaping (CLLocationCoordinate2D) async throws -> String? = { _ in nil },
        historicalWeatherProvider: @escaping (WeatherLocation, Date) async throws -> WeatherCapture? = { _, _ in nil },
        onUpdate: @escaping (BlogItemUpdateRequest) -> Void = { _ in },
        onCreate: ((BlogItemUpdateRequest) -> Void)? = nil,
        onDelete: @escaping (BlogItemDisplay) -> Void = { _ in },
        isNewItem: Bool = false,
        allowsDeletion: Bool = true,
        canSave: Bool = true,
        isSaving: Bool = false,
        dismissAfterSave: Bool = true,
        usesCurrentLocationForNewItem: Bool = false,
        draftStore: JournalEditorDraftStore? = nil,
        draftDestination: JournalEditorDraftStore.Destination? = nil,
        initialPhotoDraft: BlogItemPhotoAssetDraft? = nil,
        initialPreviewImage: UIImage? = nil,
        initialPhotoDraftLoader: SharedPhotoLibraryDataLoader? = nil,
        initialPhotoDrafts: [BlogItemPhotoAssetDraft] = [],
        initialPreviewImages: [UIImage?] = [],
        initialPhotoDraftLoaders: [SharedPhotoLibraryDataLoader?] = []
    ) {
        originalItem = item
        self.trips = trips
        self.currentLocationProvider = currentLocationProvider
        self.reverseGeocodeProvider = reverseGeocodeProvider
        self.historicalWeatherProvider = historicalWeatherProvider
        self.onUpdate = onUpdate
        self.onCreate = onCreate
        self.onDelete = onDelete
        self.isNewItem = isNewItem
        self.allowsDeletion = allowsDeletion
        self.canSave = canSave
        self.isSaving = isSaving
        self.dismissAfterSave = dismissAfterSave
        self.usesCurrentLocationForNewItem = usesCurrentLocationForNewItem
        self.draftStore = draftStore
        self.draftDestination = draftDestination
        _blogText = State(initialValue: item.blogText)
        _date = State(initialValue: item.date)
        _location = State(initialValue: item.location)
        _latitude = State(initialValue: item.latitude)
        _longitude = State(initialValue: item.longitude)
        _altitude = State(initialValue: item.altitude.map(AltitudeValue.normalized))
        _altitudeText = State(
            initialValue: item.altitude.map {
                AltitudeValue.normalized($0).formatted(.number.precision(.fractionLength(0)).grouping(.never))
            } ?? ""
        )
        _showElevation = State(initialValue: item.showElevation)
        _showMap = State(initialValue: item.showMap)
        _temperature = State(initialValue: item.weather.temperatureCelsius ?? 0)
        _temperatureText = State(
            initialValue: item.weather.temperatureCelsius.map {
                $0.formatted(.number.precision(.fractionLength(0...1)))
            } ?? TemperatureText.missingValue
        )
        _condition = State(initialValue: item.weather.conditionCode ?? "")
        _cancelBaseline = State(initialValue: BlogItemCancelBaseline(
            location: item.location,
            temperatureText: item.weather.temperatureCelsius.map {
                $0.formatted(.number.precision(.fractionLength(0...1)))
            } ?? TemperatureText.missingValue,
            condition: item.weather.conditionCode ?? "",
            date: item.date
        ))
        var initialPhotos = item.photos.map {
            EditablePhoto(id: $0.id, existing: $0, draft: nil, preview: nil, dataLoader: nil)
        }
        if let initialPhotoDraft {
            initialPhotos.append(
                EditablePhoto(
                    id: UUID(),
                    existing: nil,
                    draft: initialPhotoDraft,
                    preview: initialPreviewImage,
                    dataLoader: initialPhotoDraftLoader
                )
            )
        }
        for (index, draft) in initialPhotoDrafts.enumerated() {
            initialPhotos.append(
                EditablePhoto(
                    id: UUID(),
                    existing: nil,
                    draft: draft,
                    preview: index < initialPreviewImages.count ? initialPreviewImages[index] : nil,
                    dataLoader: index < initialPhotoDraftLoaders.count ? initialPhotoDraftLoaders[index] : nil
                )
            )
        }
        _photos = State(initialValue: initialPhotos)
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            Form {
                Section("Photos") {
                    if photos.isEmpty {
                        addPhotoButton(title: "Add Photo")
                    } else {
                        ScrollView(.horizontal) {
                            photoFilmstripContent
                        }
                        .scrollDisabled(draggingPhotoID != nil)
                        .scrollIndicators(.hidden)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("Photo editor filmstrip")
                        .id("Photo editor filmstrip")
                        addPhotoButton(title: "Add Another Photo")
                    }
                }

                Section("Text") {
                    HStack(alignment: .top, spacing: 12) {
                        JournalDetailRowIcon(systemName: "text.alignleft")
                            .padding(.top, 9)
                        TextEditor(text: $blogText)
                            .frame(minHeight: 96)
                            .accessibilityIdentifier("BlogItem blog text")
                            .focused($isBlogTextFocused)
                            .simultaneousGesture(
                                TapGesture().onEnded {
                                    scrollProxy.scrollTo("BlogItem blog text", anchor: .center)
                                }
                            )
                        JournalClearTextButton(
                            accessibilityLabel: "Clear post",
                            isVisible: isBlogTextFocused && !blogText.isEmpty
                        ) {
                            blogText = ""
                        }
                        .padding(.top, 9)
                    }
                }
                .id("BlogItem blog text")

                Section("Details") {
                    if isNewItem {
                        Toggle("Publish to web", isOn: $publishOnCreate)
                    } else if let publicationJournal {
                        Toggle("Publish to web", isOn: Binding(
                            get: { confirmedPublication ?? originalItem.isPublished },
                            set: { changePublication($0 ? .publish : .withdraw, using: publicationJournal) }
                        ))
                        if let publicationFailure { Text(publicationFailure).font(.footnote) }
                        if let retryAction {
                            Button(retryAction == .check ? "Check website status" : "Retry website update") {
                                changePublication(retryAction, using: publicationJournal)
                            }
                        } else if originalItem.publicationUnconfirmed && confirmedPublication == nil {
                            Button("Retry website update") { changePublication(.edit, using: publicationJournal) }
                        }
                    }
                    if let placement = datePlacement {
                        datePlacementWarning(placement)
                    }
                    dateEditor
                    timeEditor
                    JournalLocationEditor(
                        location: $location,
                        isLoading: isLoadingLocationPicker,
                        isResolving: isResolvingPlaceName,
                        onAdjustLocation: presentLocationPicker,
                        accessibilityIdentifier: "BlogItem location"
                    )
                    JournalTemperatureEditor(
                        temperature: $temperature,
                        temperatureText: $temperatureText
                    )
                    JournalWeatherConditionEditor(
                        condition: $condition,
                        accessibilityIdentifier: "BlogItem weather condition"
                    )
                    altitudeEditor
                    Toggle("Show Map", isOn: $showMap)
                        .accessibilityIdentifier("BlogItem show map")
                        .disabled(!hasMapLocations)
                    Toggle("Show elevation", isOn: $showElevation)
                        .accessibilityIdentifier("BlogItem show elevation")
                        .disabled(parsedAltitude == nil)
                        .onAppear {
                            altitude = parsedAltitude
                        }
                        .onChange(of: altitudeText) { _, _ in
                            altitude = parsedAltitude
                        }
                    authorEditor
                    if let lastEditor = originalItem.lastEditor {
                        lastEditorDetails(lastEditor)
                    }
                }

                if allowsDeletion && !isNewItem {
                    Section {
                        Button("Delete Post", systemImage: "trash", role: .destructive) {
                            isShowingDeleteConfirmation = true
                        }
                    }
                }
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                editorFrame = frame
            }
            .environment(\.defaultMinListRowHeight, 44)
            .listSectionSpacing(.compact)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: date) { _, _ in
                refreshHistoricalWeatherForCurrentSelection()
            }
            .onChange(of: focusedPhotoCaptionID) { _, id in
                guard id != nil else { return }
                scrollProxy.scrollTo("Photo editor filmstrip", anchor: .top)
            }
            .onChange(of: isBlogTextFocused) { _, focused in
                guard focused, focusedPhotoCaptionID == nil else { return }
                scrollProxy.scrollTo("BlogItem blog text", anchor: .center)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
                updateKeyboardFrame(from: notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                Task { @MainActor in
                    await Task.yield()
                    if focusedPhotoCaptionID != nil {
                        scrollProxy.scrollTo("Photo editor filmstrip", anchor: .top)
                    } else if isBlogTextFocused {
                        withAnimation(.easeOut(duration: 0.15)) {
                            scrollProxy.scrollTo("BlogItem blog text", anchor: .center)
                        }
                    }
                }
            }
        }
        .navigationTitle(location.isEmpty ? "Post" : location)
        .disabled(changingPublication)
        .onChange(of: originalItem.isPublished) { _, value in confirmedPublication = value }
        .interactiveDismissDisabled(changingPublication)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .tint(AppColors.controlTint)
        .journalActionErrors(notices)
        .onAppear {
            restoreDraftIfNeeded()
        }
        .task {
            startPendingOriginalLoads()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                persistDraftIfNeeded()
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") {
                    if isNewItem && hasUnsavedChanges {
                        isShowingCancelConfirmation = true
                    } else {
                        clearDraft()
                        dismiss()
                    }
                }
                    .foregroundStyle(AppColors.controlTint)
                    .disabled(isSaving)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSaving ? "Saving…" : "Save") { save() }
                    .foregroundStyle(AppColors.controlTint)
                    .disabled(isSaving || !canSave || !hasContent || !areOriginalsReady)
            }
        }
        .sheet(isPresented: $isShowingPhotoPicker) {
            SharedMultiPhotoLibraryPicker(
                onComplete: { result in
                    isShowingPhotoPicker = false
                    switch result {
                    case .success(let selections):
                        addPhotos(selections)
                    case .failure:
                        errorMessage = "The selected photo could not be loaded."
                    }
                }
            )
        }
        .sheet(item: $selectedMapCoordinate) { selectedMapCoordinate in
            NavigationStack {
                BlogItemLocationPickerSheet(
                    coordinate: selectedMapCoordinate.coordinate,
                    onCancel: { self.selectedMapCoordinate = nil },
                    onConfirm: applySelectedMapCoordinate
                )
            }
        }
        .alert("Are you sure?", isPresented: $isShowingDeleteConfirmation) {
            Button("Yes", role: .destructive) {
                clearDraft()
                onDelete(originalItem)
                dismiss()
            }
            Button("No", role: .cancel) {}
        } message: {
            Text("You can recover this post later from Deleted entries in Settings.")
        }
        .alert("Discard changes?", isPresented: $isShowingCancelConfirmation) {
            Button("Discard", role: .destructive) {
                clearDraft()
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your changes will be lost.")
        }
        .alert("Photo Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Unable to update location", isPresented: Binding(
            get: { locationErrorMessage != nil },
            set: { if !$0 { locationErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(locationErrorMessage ?? "")
        }
        .task {
            await loadInitialMetadataIfNeeded()
        }
        .task {
            guard isNewItem,
                  !ProcessInfo.processInfo.arguments.contains("-ui-testing-disable-initial-post-focus")
            else { return }
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch is CancellationError {
                return
            } catch {
                AppTelemetry.log(
                    "Unable to schedule initial post focus",
                    category: "journal.presentation",
                    level: .warning,
                    error: error
                )
                return
            }
            isBlogTextFocused = true
        }
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: { date },
            set: { newValue in
                hasEditedDate = true
                date = newValue
            }
        )
    }

    private var dateEditor: some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(systemName: "calendar")
            Text("Date")
                .foregroundStyle(isCompletedTripPlacement ? Color.red : Color.primary)
            Spacer(minLength: 12)
            DatePicker("Date", selection: dateBinding, in: ...Date(), displayedComponents: [.date])
                .labelsHidden()
                .datePickerStyle(.compact)
                .tint(isCompletedTripPlacement ? .red : AppColors.controlTint)
                .accessibilityLabel("Change date")
                .accessibilityIdentifier("BlogItem date")
        }
        .listRowBackground(
            isUnassignedPlacement ? Color.red.opacity(0.15) : nil
        )
        .environment(\.timeZone, editingTimeZone)
    }

    @ViewBuilder
    private func datePlacementWarning(_ placement: JournalTripPlacement) -> some View {
        switch placement {
        case .openTrip:
            EmptyView()
        case .closedTrip(let trip):
            if isCompletedTripPlacement {
                datePlacementWarningRow(
                    message: "This entry will be added to the completed trip “\(trip.title)”."
                )
            }
        case .unassigned:
            datePlacementWarningRow(message: "This entry will not be assigned to a trip.")
        }
    }

    private func datePlacementWarningRow(message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Color.red)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("BlogItem date placement warning")
    }

    private var datePlacement: JournalTripPlacement? {
        guard isNewItem else { return nil }
        return JournalTripPlacement.resolve(
            date: date,
            timeZoneIdentifier: editingTimeZone.identifier,
            photos: photos.compactMap(\.draft),
            in: trips
        )
    }

    private var isCompletedTripPlacement: Bool {
        datePlacement?.isCompleted(asOf: JournalDayProgress.localDay(from: .now)) == true
    }

    private var isUnassignedPlacement: Bool {
        if case .unassigned = datePlacement { return true }
        return false
    }

    private var timeEditor: some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(systemName: "clock")
            Text("Time")
            Spacer(minLength: 12)
            DatePicker("Time", selection: dateBinding, in: ...Date(), displayedComponents: [.hourAndMinute])
                .labelsHidden()
                .datePickerStyle(.compact)
                .accessibilityLabel("Change time")
                .accessibilityIdentifier("BlogItem time")
        }
        .environment(\.timeZone, editingTimeZone)
    }

    private var authorEditor: some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(systemName: "person.crop.circle")
            Text("Author")
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(originalItem.author)
                    .foregroundStyle(.primary)
                Text(createdDateDisplayText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("BlogItem created date")
            }
        }
    }

    private func lastEditorDetails(_ lastEditor: String) -> some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(systemName: "person.crop.circle.badge.checkmark")
            Text("Last Edit")
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(lastEditor)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("BlogItem last editor")
                if let lastEditedAt = originalItem.lastEditedAt {
                    Text(editDateDisplayText(lastEditedAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("BlogItem last edit date")
                }
            }
        }
    }

    private var editingTimeZone: TimeZone {
        originalItem.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
    }

    private var createdDateDisplayText: String {
        "Created \(formattedDetailDate(originalItem.createdAt ?? originalItem.date))"
    }

    private func editDateDisplayText(_ date: Date) -> String {
        "Edited \(formattedDetailDate(date))"
    }

    private func formattedDetailDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = editingTimeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func presentLocationPicker() {
        if let latitude, let longitude {
            selectedMapCoordinate = LocationPickerCoordinate(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            )
            return
        }

        isLoadingLocationPicker = true
        Task {
            do {
                let coordinate = try await currentLocationProvider()
                selectedMapCoordinate = LocationPickerCoordinate(coordinate: coordinate)
                isLoadingLocationPicker = false
            } catch {
                isLoadingLocationPicker = false
                locationErrorMessage = "The current location could not be loaded."
                AppTelemetry.log(
                    "Unable to load current location for location picker",
                    category: "location.selection",
                    level: .error,
                    error: error
                )
            }
        }
    }

    private func applySelectedMapCoordinate(_ coordinate: CLLocationCoordinate2D) {
        selectedMapCoordinate = nil
        latitude = coordinate.latitude
        longitude = coordinate.longitude
        isResolvingPlaceName = true

        Task {
            do {
                let placeName = try await reverseGeocodeProvider(coordinate)
                if let placeName, !placeName.isEmpty {
                    location = placeName
                }
                isResolvingPlaceName = false
            } catch {
                isResolvingPlaceName = false
                locationErrorMessage = "The selected location could not be reverse geocoded."
                AppTelemetry.log(
                    "Unable to reverse geocode selected location",
                    category: "location.selection",
                    level: .error,
                    error: error
                )
            }
            refreshHistoricalWeatherForCurrentSelection()
        }
    }

    private func refreshHistoricalWeatherForCurrentSelection() {
        guard let latitude, let longitude else { return }
        Task {
            do {
                guard let weather = try await historicalWeatherProvider(
                    WeatherLocation(latitude: latitude, longitude: longitude),
                    date
                ) else { return }
                updateTemperature(to: Double(weather.temperatureCelsius))
                condition = weather.conditionCode
            } catch {
                AppTelemetry.log(
                    "Unable to load historical weather after an explicit selection",
                    category: "weather.selection",
                    level: .error,
                    error: error
                )
                // Weather is optional enrichment; keep the existing values when it is unavailable.
                notices.presentToast(.weatherUpdateUnavailable)
            }
        }
    }

    private func updateTemperature(to value: Double) {
        let normalized = TemperatureValue.normalized(value)
        temperature = normalized
        temperatureText = normalized.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func addPhotoButton(title: String) -> some View {
        Button {
            isShowingPhotoPicker = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "photo.badge.plus")
                    .foregroundStyle(.secondary)
                Text(title)
                    .foregroundStyle(AppColors.controlTint)
            }
        }
        .accessibilityLabel(title)
    }

    private var addPhotoFilmstripTile: some View {
        Button {
            isShowingPhotoPicker = true
        } label: {
            RoundedRectangle(cornerRadius: 18)
                .fill(Color(uiColor: .secondarySystemFill))
                .overlay {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: detailPhotoSize.width, height: detailPhotoSize.height)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add photo")
        .accessibilityIdentifier("Add photo filmstrip tile")
    }

    private var detailPhotoSize: CGSize {
        let usesProductionSizeForUItest = ProcessInfo.processInfo.arguments
            .contains("-ui-testing-use-production-photo-size")
        let size: CGSize
        if ProcessInfo.processInfo.arguments.contains("-ui-testing-seed-multi-photo-import"),
           !usesProductionSizeForUItest {
            size = CGSize(width: 110, height: 84)
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            size = CGSize(width: 435, height: 330)
        } else {
            size = CGSize(width: 290, height: 220)
        }

        guard focusedPhotoCaptionID != nil, !editorFrame.isEmpty else { return size }

        let keyboardOverlap = editorFrame.intersection(keyboardFrame)
        let visibleHeight = keyboardOverlap.isEmpty ? editorFrame.height : keyboardOverlap.minY - editorFrame.minY
        let photoHeight = max(44, visibleHeight - photoCaptionAndRowSpacing)
        let scale = min(1, photoHeight / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    private func updateKeyboardFrame(from notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let scene = UIApplication.shared.connectedScenes
                  .compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil }),
              let window = scene.keyWindow else {
            keyboardFrame = .null
            return
        }
        keyboardFrame = window.convert(frame, from: scene.screen.coordinateSpace)
    }

    private func photoPosition(for id: UUID) -> Int {
        photos.firstIndex(where: { $0.id == id }) ?? 0
    }

    private func photoBinding(for photo: EditablePhoto) -> Binding<EditablePhoto> {
        Binding(
            get: { photos.first(where: { $0.id == photo.id }) ?? photo },
            set: { updatedPhoto in
                guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
                photos[index] = updatedPhoto
            }
        )
    }

    private func photoEditor(photo: Binding<EditablePhoto>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            reorderablePhotoSurface(photo.wrappedValue)
                .overlay {
                    photoStatusOverlay(for: photo.wrappedValue)
                }
                .overlay(alignment: .topTrailing) {
                    if draggingPhotoID == nil {
                        Button(role: .destructive) {
                            photos.removeAll { $0.id == photo.wrappedValue.id }
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 36, height: 36)
                                .background(.regularMaterial, in: .circle)
                        }
                        .padding(8)
                        .accessibilityLabel("Remove photo")
                    }
                }
            HStack(spacing: 10) {
                JournalDetailRowIcon(systemName: "text.quote")
                TextField("Photo caption", text: Binding(
                    get: { photo.wrappedValue.caption },
                    set: {
                        photo.wrappedValue.caption = PhotoCaptionText.updating(
                            photo.wrappedValue.caption,
                            with: $0
                        )
                    }
                ))
                .textFieldStyle(.plain)
                .lineLimit(1)
                .accessibilityIdentifier("Photo caption")
                .accessibilityValue(photo.wrappedValue.caption)
                .submitLabel(.done)
                .focused($focusedPhotoCaptionID, equals: photo.wrappedValue.id)
                .onSubmit {
                    focusedPhotoCaptionID = nil
                }
                JournalClearTextButton(
                    accessibilityLabel: "Clear photo caption",
                    isVisible: focusedPhotoCaptionID == photo.wrappedValue.id
                        && !photo.wrappedValue.caption.isEmpty
                ) {
                    photo.wrappedValue.caption = ""
                }
            }
                .padding(.horizontal, 4)
            }
        }

    private func reorderablePhotoSurface(_ photo: EditablePhoto) -> some View {
        photoSurface(photo)
            .frame(width: detailPhotoSize.width, height: detailPhotoSize.height)
            .clipShape(.rect(cornerRadius: 18))
            .opacity(draggingPhotoID == photo.id ? 0.55 : 1)
            .scaleEffect(draggingPhotoID == photo.id ? 0.7 : 1)
            .rotationEffect(.degrees(photoDragRotation(for: photo.id)))
            .shadow(
                color: .black.opacity(draggingPhotoID == photo.id ? 0.25 : 0),
                radius: 12
            )
            .animation(photoLiftAnimation, value: draggingPhotoID)
            .animation(photoLiftAnimation, value: photoDragTranslation < 0)
            .overlay {
                PhotoReorderGestureOverlay(
                    onBegan: { beginPhotoReorder(for: photo.id) },
                    onChanged: { updatePhotoDrag(for: photo.id, translation: $0) },
                    onEnded: { finishPhotoReorder(for: photo.id, translation: $0) },
                    onCancelled: { cancelPhotoReorder(for: photo.id) }
                )
                .accessibilityHidden(true)
            }
    }

    private func beginPhotoReorder(for id: UUID) {
        guard draggingPhotoID == nil,
              let sourceIndex = photos.firstIndex(where: { $0.id == id }) else { return }
        draggingPhotoID = id
        dragSourceIndex = sourceIndex
        photoDropIndex = sourceIndex
        photoDragTranslation = 0
    }

    private func updatePhotoDrag(for id: UUID, translation: CGFloat) {
        guard draggingPhotoID == id,
              let sourceIndex = dragSourceIndex else { return }
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            photoDragTranslation = translation
        }

        let stride = detailPhotoSize.width + 12
        let normalizedTranslation = translation / stride
        let hysteresis = normalizedTranslation >= 0 ? 0.15 : -0.15
        let indexOffset = Int((normalizedTranslation + hysteresis).rounded())
        let proposedIndex = min(max(sourceIndex + indexOffset, 0), photos.count - 1)
        guard proposedIndex != photoDropIndex else { return }
        withAnimation(photoReflowAnimation) {
            photoDropIndex = proposedIndex
        }
    }

    private func finishPhotoReorder(for id: UUID, translation: CGFloat) {
        guard draggingPhotoID == id,
              let sourceIndex = dragSourceIndex else { return }
        let stride = detailPhotoSize.width + 12
        let normalizedTranslation = translation / stride
        let hysteresis = normalizedTranslation >= 0 ? 0.15 : -0.15
        let indexOffset = Int((normalizedTranslation + hysteresis).rounded())
        let destinationIndex = min(max(sourceIndex + indexOffset, 0), photos.count - 1)

        withAnimation(photoReflowAnimation) {
            if destinationIndex != sourceIndex {
                let insertionIndex = destinationIndex > sourceIndex
                    ? destinationIndex + 1
                    : destinationIndex
                photos.move(
                    fromOffsets: IndexSet(integer: sourceIndex),
                    toOffset: insertionIndex
                )
                didReorderPhotos = true
            }
            resetPhotoReorder()
        }
    }

    private func cancelPhotoReorder(for id: UUID) {
        guard draggingPhotoID == id else { return }
        withAnimation(photoReflowAnimation) {
            resetPhotoReorder()
        }
    }

    private func photoDragRotation(for id: UUID) -> Double {
        guard draggingPhotoID == id else { return 0 }
        return photoDragTranslation < 0 ? -5 : 5
    }

    private func photoCellOffset(for id: UUID) -> CGFloat {
        guard let sourceIndex = dragSourceIndex,
              let destinationIndex = photoDropIndex,
              let index = photos.firstIndex(where: { $0.id == id }) else { return 0 }

        if id == draggingPhotoID {
            return photoDragTranslation
        }

        let stride = detailPhotoSize.width + 12
        if destinationIndex < sourceIndex,
           (destinationIndex..<sourceIndex).contains(index) {
            return stride
        }
        if destinationIndex > sourceIndex,
           (sourceIndex + 1...destinationIndex).contains(index) {
            return -stride
        }
        return 0
    }

    private func resetPhotoReorder() {
        draggingPhotoID = nil
        dragSourceIndex = nil
        photoDropIndex = nil
        photoDragTranslation = 0
    }

    @ViewBuilder
    private func photoSurface(_ photo: EditablePhoto) -> some View {
        if let preview = photo.preview {
            Image(uiImage: preview).resizable().scaledToFill()
        } else if let existing = photo.existing {
            JournalPhotoSurface(photo: existing, scaling: .fill)
        } else {
            MissingPhotoPlaceholder()
        }
    }

    @ViewBuilder
    private func photoStatusOverlay(for photo: EditablePhoto) -> some View {
        if photo.existing == nil,
           photo.draft?.imageData == nil,
           let originalStatus = photo.draft?.originalStatus {
            switch originalStatus {
            case .loading:
                ProgressView()
                    .controlSize(.large)
                    .padding(12)
                    .background(.regularMaterial, in: .circle)
            case .failed:
                VStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("Couldn't load photo")
                        .font(.caption)
                }
                .padding(10)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
            case .loaded:
                EmptyView()
            }
        }
    }

    private func startPendingOriginalLoads() {
        for photo in photos {
            guard photo.dataLoader != nil,
                  photo.draft?.imageData == nil,
                  photo.draft?.originalStatus != .failed,
                  !activeOriginalLoadIDs.contains(photo.id)
            else { continue }
            Task { @MainActor in
                await loadOriginalDataIfNeeded(for: photo.id)
            }
        }
    }

    private func loadOriginalDataIfNeeded(for photoID: UUID) async {
        guard !activeOriginalLoadIDs.contains(photoID),
              let index = photos.firstIndex(where: { $0.id == photoID }),
              photos[index].existing == nil,
              photos[index].draft?.imageData == nil,
              photos[index].draft?.originalStatus != .failed,
              let loader = photos[index].dataLoader
        else { return }

        activeOriginalLoadIDs.insert(photoID)
        defer { activeOriginalLoadIDs.remove(photoID) }

        photos[index].draft?.originalStatus = .loading
        do {
            let loaded = try await loader.loadOriginal()
            guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
            photos[index].draft?.imageData = loaded.data
            photos[index].draft?.pixelWidth = loaded.pixelWidth
            photos[index].draft?.pixelHeight = loaded.pixelHeight
            photos[index].draft?.timeZoneIdentifier =
                loaded.embeddedMetadata?.timeZoneIdentifier
                ?? photos[index].draft?.timeZoneIdentifier
            photos[index].draft?.latitude =
                loaded.embeddedMetadata?.coordinate?.latitude
                ?? photos[index].draft?.latitude
            photos[index].draft?.longitude =
                loaded.embeddedMetadata?.coordinate?.longitude
                ?? photos[index].draft?.longitude
            photos[index].draft?.altitude =
                loaded.embeddedMetadata?.altitude
                ?? loaded.altitude
                ?? photos[index].draft?.altitude
            if let embeddedDate = loaded.embeddedMetadata?.createdAt {
                photos[index].draft?.photoDate = embeddedDate
                if NewEntryPhotoDatePolicy.shouldAdoptEmbeddedCaptureDate(
                    isNewItem: isNewItem,
                    photoCount: photos.count,
                    userHasEditedEntryDate: hasEditedDate
                ) {
                    date = embeddedDate
                }
            }
            photos[index].draft?.originalStatus = .loaded
            if let preview = loaded.previewImage {
                photos[index].preview = preview
            }
        } catch {
            AppTelemetry.log(
                "Unable to load photo original",
                category: "photo.import",
                level: .error,
                error: error
            )
            guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
            photos[index].draft?.originalStatus = .failed
            errorMessage = "A selected photo could not be loaded. Remove it and try adding it again."
        }
    }

    private var hasContent: Bool {
        !photos.isEmpty || !blogText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (showMap && hasMapLocations)
    }

    private var hasMapLocations: Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = editingTimeZone
        let localDay = JournalDayProgress.localDay(from: date, calendar: calendar)
        let otherItems = trips.flatMap(\.days).filter { $0.localDay == localDay }
            .flatMap(\.blogItems).filter { $0.id != originalItem.id }
        return PostMapContent.isAvailable(latitude: latitude, longitude: longitude, otherItems: otherItems)
    }

    private var hasUnsavedChanges: Bool {
        if isNewItem && publishOnCreate { return true }
        if showMap != originalItem.showMap { return true }
        return Self.hasUnsavedChanges(
            isNewItem: isNewItem,
            blogText: blogText,
            location: location,
            temperatureText: temperatureText,
            condition: condition,
            currentDate: date,
            baseline: cancelBaseline,
            didReorderPhotos: didReorderPhotos,
            hasNonEmptyPhotoCaption: photos.contains {
                !$0.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        )
    }

    static func hasUnsavedChanges(
        isNewItem: Bool,
        blogText: String,
        location: String,
        temperatureText: String,
        condition: String,
        currentDate: Date,
        baseline: BlogItemCancelBaseline,
        didReorderPhotos: Bool,
        hasNonEmptyPhotoCaption: Bool
    ) -> Bool {
        guard isNewItem else { return false }
        if !blogText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if hasNonEmptyPhotoCaption { return true }
        if location.trimmingCharacters(in: .whitespacesAndNewlines)
            != baseline.location.trimmingCharacters(in: .whitespacesAndNewlines) { return true }
        if temperatureText != baseline.temperatureText { return true }
        if condition != baseline.condition { return true }
        if currentDate != baseline.date { return true }
        if didReorderPhotos { return true }
        return false
    }

    private var areOriginalsReady: Bool {
        photos.allSatisfy { photo in
            guard let draft = photo.draft else { return true }
            return draft.imageData != nil || draft.originalStatus == .loaded
        }
    }

    private func addPhotos(_ selections: [SharedPhotoLibrarySelection]) {
        let isReplacingOnlyPhoto = originalItem.photos.count == 1
            && photos.isEmpty
            && selections.count == 1
        let drafts = selections.map { selection in
            let metadata = selection.embeddedMetadata
                ?? PhotoAssetMetadata(createdAt: nil, timeZoneIdentifier: nil, coordinate: nil, altitude: nil)
            return BlogItemPhotoAssetDraft(
                imageData: selection.data,
                mimeType: selection.mimeType,
                photoLibraryAssetIdentifier: selection.assetIdentifier,
                pixelWidth: selection.pixelWidth,
                pixelHeight: selection.pixelHeight,
                photoDate: selection.createdAt ?? metadata.createdAt ?? date,
                photoCaption: "",
                timeZoneIdentifier: metadata.timeZoneIdentifier ?? TimeZone.autoupdatingCurrent.identifier,
                latitude: (selection.coordinate ?? metadata.coordinate)?.latitude,
                longitude: (selection.coordinate ?? metadata.coordinate)?.longitude,
                altitude: selection.altitude ?? metadata.altitude,
                originalStatus: selection.data == nil ? .loading : nil
            )
        }
        photos.append(contentsOf: zip(selections, drafts).map { selection, draft in
            EditablePhoto(
                id: UUID(),
                existing: nil,
                draft: draft,
                preview: selection.previewImage,
                dataLoader: selection.dataLoader
            )
        })
        startPendingOriginalLoads()
        if isReplacingOnlyPhoto, let draft = drafts.first {
            Task { await adoptReplacementMetadata(from: draft) }
        }
    }

    private func adoptReplacementMetadata(from draft: BlogItemPhotoAssetDraft) async {
        date = draft.photoDate
        guard let latitude = draft.latitude, let longitude = draft.longitude else { return }
        self.latitude = latitude
        self.longitude = longitude
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        do {
            location = try await reverseGeocodeProvider(coordinate) ?? ""
        } catch {
            AppTelemetry.log(
                "Unable to reverse geocode replacement photo",
                category: "location.enrichment",
                level: .warning,
                error: error
            )
            location = ""
        }
        do {
            if let weather = try await historicalWeatherProvider(
                WeatherLocation(latitude: latitude, longitude: longitude),
                draft.photoDate
            ) {
                updateTemperature(to: Double(weather.temperatureCelsius))
                condition = weather.conditionCode
            }
        } catch {
            AppTelemetry.log(
                "Unable to load weather for replacement photo",
                category: "weather.enrichment",
                level: .warning,
                error: error
            )
        }
    }

    private func loadInitialMetadataIfNeeded() async {
        guard isNewItem, !hasLoadedInitialMetadata else { return }
        hasLoadedInitialMetadata = true

        var coordinate = latitude.flatMap { latitude in
            longitude.map { CLLocationCoordinate2D(latitude: latitude, longitude: $0) }
        }
        if coordinate == nil, usesCurrentLocationForNewItem {
            do {
                coordinate = try await currentLocationProvider()
            } catch {
                AppTelemetry.log(
                    "Unable to enrich new entry with current location",
                    category: "location.enrichment",
                    level: .warning,
                    error: error
                )
            }
        }
        guard let coordinate else { return }

        latitude = coordinate.latitude
        longitude = coordinate.longitude
        if location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                if let resolvedLocation = try await reverseGeocodeProvider(coordinate) {
                    location = resolvedLocation
                }
            } catch {
                AppTelemetry.log(
                    "Unable to enrich new entry with a place name",
                    category: "location.enrichment",
                    level: .warning,
                    error: error
                )
            }
        }
        do {
            if let weather = try await historicalWeatherProvider(
                WeatherLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
                date
            ) {
                updateTemperature(to: Double(weather.temperatureCelsius))
                condition = weather.conditionCode
            }
        } catch {
            AppTelemetry.log(
                "Unable to enrich new entry with weather",
                category: "weather.enrichment",
                level: .warning,
                error: error
            )
        }
        cancelBaseline = BlogItemCancelBaseline(
            location: location,
            temperatureText: temperatureText,
            condition: condition,
            date: date
        )
    }

    private func save() {
        guard areOriginalsReady else {
            errorMessage = "One or more photos are still loading. Wait a moment and try again."
            return
        }
        clearDraft()
        let photoUpdates = photos.compactMap { photo -> BlogItemPhotoUpdate? in
            if let existing = photo.existing { return .existing(existing) }
            if let draft = photo.draft { return .added(draft) }
            return nil
        }
        let request = BlogItemUpdateRequest(
            id: originalItem.id,
            blogText: blogText,
            date: date,
            location: location,
            latitude: latitude,
            longitude: longitude,
            altitude: parsedAltitude,
            showElevation: showElevation,
            showMap: showMap && hasMapLocations,
            publishOnCreate: publishOnCreate,
            temperatureCelsius: TemperatureText.isMissing(temperatureText) ? nil : temperature,
            weatherCondition: condition.isEmpty ? nil : condition,
            photos: photoUpdates
        )
        if let onCreate { onCreate(request) } else { onUpdate(request) }
        if dismissAfterSave { dismiss() }
    }

    private var parsedAltitude: Double? {
        let trimmed = altitudeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .decimal
        let normalized = trimmed
            .replacingOccurrences(of: formatter.groupingSeparator ?? ",", with: "")
        guard let value = Double(normalized), value.isFinite else { return nil }
        return AltitudeValue.normalized(value)
    }

    private var altitudeEditor: some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(systemName: "mountain.2")
            Text("Altitude")
            Spacer(minLength: 12)
            TextField("—", text: altitudeTextBinding)
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
                .accessibilityIdentifier("BlogItem altitude")
            Text("m")
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }

    private var altitudeTextBinding: Binding<String> {
        Binding(
            get: { altitudeText },
            set: { newValue in
                altitudeText = AltitudeText.sanitized(newValue)
                altitude = parsedAltitude
                if altitude == nil { showElevation = false }
            }
        )
    }

    private func restoreDraftIfNeeded() {
        guard !hasRestoredDraft, let draftStore, let draftDestination else { return }
        hasRestoredDraft = true
        guard let draft = draftStore.load(draftDestination) else { return }
        apply(draft)
    }

    private func persistDraftIfNeeded() {
        guard draftStore != nil, draftDestination != nil else { return }
        guard hasContent, let draft = makeDraft() else { return }
        guard draft != lastPersistedDraft else { return }
        lastPersistedDraft = draft
        draftStore?.save(draft)
    }

    private func clearDraft() {
        guard let draftStore, let draftDestination else { return }
        draftStore.remove(draftDestination)
        lastPersistedDraft = nil
    }

    private var draftSourceID: UUID? {
        guard case .newItem(let sourceID) = draftDestination else { return nil }
        return sourceID
    }

    private func makeDraft() -> JournalEditorDraft? {
        guard hasContent else { return nil }
        let photoSnapshots = photos.compactMap { photo -> JournalEditorDraft.Photo? in
            if let existing = photo.existing {
                return JournalEditorDraft.Photo(
                    kind: .existing,
                    editablePhotoID: existing.id,
                    existingPhotoID: existing.id,
                    existingCaption: existing.caption,
                    existingDate: existing.date,
                    addedPhoto: nil,
                    addedPhotoPreviewData: nil
                )
            }
            if let draft = photo.draft {
                return JournalEditorDraft.Photo(
                    kind: .added,
                    editablePhotoID: photo.id,
                    existingPhotoID: nil,
                    existingCaption: nil,
                    existingDate: nil,
                    addedPhoto: draft,
                    addedPhotoPreviewData: photo.preview?.jpegData(compressionQuality: 0.85)
                )
            }
            return nil
        }
        return JournalEditorDraft(
            itemID: originalItem.id,
            isNewItem: isNewItem,
            sourceID: draftSourceID,
            blogText: blogText,
            date: date,
            location: location,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            showElevation: showElevation,
            showMap: showMap,
            publishOnCreate: publishOnCreate,
            temperature: temperature,
            temperatureText: temperatureText,
            condition: condition,
            photos: photoSnapshots,
            updatedAt: Date(),
            didReorderPhotos: didReorderPhotos
        )
    }

    private func apply(_ draft: JournalEditorDraft) {
        blogText = draft.blogText
        date = draft.date
        hasEditedDate = true
        location = draft.location
        latitude = draft.latitude
        longitude = draft.longitude
        showMap = draft.showMap
        publishOnCreate = isNewItem && draft.publishOnCreate
        if draft.hasElevationFields {
            altitude = draft.altitude.map(AltitudeValue.normalized)
            altitudeText = draft.altitude.map {
                AltitudeValue.normalized($0).formatted(.number.precision(.fractionLength(0)).grouping(.never))
            } ?? ""
            showElevation = draft.showElevation
        }
        temperature = draft.temperature
        temperatureText = draft.temperatureText
        condition = draft.condition
        hasLoadedInitialMetadata = true
        photos = rebuildPhotos(from: draft.photos)
        didReorderPhotos = draft.didReorderPhotos == true
        lastPersistedDraft = draft
    }

    private func rebuildPhotos(from snapshots: [JournalEditorDraft.Photo]) -> [EditablePhoto] {
        snapshots.compactMap { snapshot in
            switch snapshot.kind {
            case .existing:
                guard let existingPhotoID = snapshot.existingPhotoID,
                      var existing = originalItem.photos.first(where: { $0.id == existingPhotoID })
                else { return nil }
                if let caption = snapshot.existingCaption { existing.caption = caption }
                if let date = snapshot.existingDate { existing.date = date }
                return EditablePhoto(id: snapshot.editablePhotoID, existing: existing, draft: nil, preview: nil)
            case .added:
                guard let addedPhoto = snapshot.addedPhoto else { return nil }
                let photo = addedPhoto.withRestoredOriginalStatus()
                let preview = snapshot.addedPhotoPreviewData.flatMap(UIImage.init(data:))
                return EditablePhoto(
                    id: snapshot.editablePhotoID,
                    existing: nil,
                    draft: photo,
                    preview: preview,
                    dataLoader: nil
                )
            }
        }
    }

    private static func pixelSize(from data: Data) -> (width: Int?, height: Int?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (nil, nil) }
        return (
            properties[kCGImagePropertyPixelWidth] as? Int,
            properties[kCGImagePropertyPixelHeight] as? Int
        )
    }
}

private struct LocationPickerCoordinate: Identifiable {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

private struct BlogItemLocationPickerSheet: View {
    @State private var coordinate: CLLocationCoordinate2D
    let onCancel: () -> Void
    let onConfirm: (CLLocationCoordinate2D) -> Void

    init(
        coordinate: CLLocationCoordinate2D,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (CLLocationCoordinate2D) -> Void
    ) {
        _coordinate = State(initialValue: coordinate)
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        DraggablePinMapView(coordinate: $coordinate)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Adjust location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Use This Location") {
                        onConfirm(coordinate)
                    }
                }
            }
    }
}

private struct DraggablePinMapView: UIViewRepresentable {
    @Binding var coordinate: CLLocationCoordinate2D

    func makeCoordinator() -> Coordinator {
        Coordinator(coordinate: $coordinate)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsCompass = true

        let annotation = MKPointAnnotation()
        annotation.coordinate = coordinate
        context.coordinator.annotation = annotation
        mapView.addAnnotation(annotation)
        mapView.setRegion(
            MKCoordinateRegion(
                center: coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
            ),
            animated: false
        )
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        guard let annotation = context.coordinator.annotation else { return }
        if abs(annotation.coordinate.latitude - coordinate.latitude) > 0.000_001
            || abs(annotation.coordinate.longitude - coordinate.longitude) > 0.000_001 {
            annotation.coordinate = coordinate
            mapView.setCenter(coordinate, animated: true)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        @Binding var coordinate: CLLocationCoordinate2D
        var annotation: MKPointAnnotation?

        init(coordinate: Binding<CLLocationCoordinate2D>) {
            _coordinate = coordinate
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard !(annotation is MKUserLocation) else { return nil }
            let identifier = "DraggablePin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view.annotation = annotation
            view.isDraggable = true
            view.canShowCallout = false
            if let markerView = view as? MKMarkerAnnotationView {
                markerView.markerTintColor = .systemGreen
                markerView.glyphImage = UIImage(systemName: "mappin")
            }
            return view
        }

        func mapView(
            _ mapView: MKMapView,
            annotationView view: MKAnnotationView,
            didChange newState: MKAnnotationView.DragState,
            fromOldState oldState: MKAnnotationView.DragState
        ) {
            switch newState {
            case .ending, .canceling:
                if let annotation = view.annotation {
                    coordinate = annotation.coordinate
                }
                view.dragState = .none
            default:
                break
            }
        }
    }
}

struct JournalDetailRowIcon: View {
    let systemName: String
    var color: Color = .secondary

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .regular))
            .foregroundStyle(color)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

struct JournalClearTextButton: View {
    let accessibilityLabel: String
    var isVisible = true
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if isVisible {
            Button(action: action) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
        } else {
            Color.clear
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }
}

private struct JournalLocationEditor: View {
    @Binding var location: String
    let isLoading: Bool
    let isResolving: Bool
    let onAdjustLocation: () -> Void
    let accessibilityIdentifier: String
    @FocusState private var isLocationFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(systemName: "mappin")
            Text("Location")
                .layoutPriority(1)
            TextField("", text: $location)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier(accessibilityIdentifier)
                .focused($isLocationFocused)
            if isLocationFocused && !location.isEmpty {
                JournalClearTextButton(accessibilityLabel: "Clear location") {
                    location = ""
                }
            }
            if isLoading || isResolving {
                ProgressView().frame(width: 18, height: 18)
            } else {
                Button(action: onAdjustLocation) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 28, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Adjust location on map")
            }
        }
    }
}

private struct JournalTemperatureEditor: View {
    @Binding var temperature: Double
    @Binding var temperatureText: String
    @FocusState private var isTemperatureFocused: Bool

    private var isMissing: Bool { TemperatureText.isMissing(temperatureText) }

    var body: some View {
        HStack(spacing: 8) {
            JournalDetailRowIcon(
                systemName: "thermometer.medium",
                color: isMissing ? AppColors.weatherMissingTint : .secondary
            )
            Text("Temperature °C")
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            HStack(spacing: 0) {
                Button {
                    updateTemperature(to: steppingTemperature - 1)
                } label: {
                    Image(systemName: "minus")
                        .font(.headline.weight(.semibold))
                        .frame(width: 38, height: 40)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(.rect(topLeadingRadius: 16, bottomLeadingRadius: 16))
                }
                .buttonStyle(.plain)
                .disabled(temperature <= TemperatureValue.minimumCelsius)
                .accessibilityLabel("Decrease temperature")

                TextField("", text: Binding(
                    get: { temperatureText },
                    set: syncTemperature
                ))
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.center)
                    .foregroundStyle(isMissing ? Color.secondary : Color.primary)
                    .frame(width: 52, height: 40)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .accessibilityIdentifier("BlogItem temperature")
                    .focused($isTemperatureFocused)
                    .onChange(of: isTemperatureFocused) { wasFocused, isFocused in
                        if wasFocused, !isFocused {
                            normalizeTemperatureInput()
                        }
                    }
                    .onSubmit {
                        normalizeTemperatureInput()
                    }

                Button {
                    updateTemperature(to: steppingTemperature + 1)
                } label: {
                    Image(systemName: "plus")
                        .font(.headline.weight(.semibold))
                        .frame(width: 38, height: 40)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(.rect(bottomTrailingRadius: 16, topTrailingRadius: 16))
                }
                .buttonStyle(.plain)
                .disabled(temperature >= TemperatureValue.maximumCelsius)
                .accessibilityLabel("Increase temperature")
            }
        }
        .listRowBackground(
            isMissing ? AppColors.weatherMissingTint.opacity(0.12) : nil
        )
    }

    /// Stepping from a missing temperature starts at a sensible default instead of zero.
    private var steppingTemperature: Double {
        isMissing ? TemperatureValue.editorDefaultCelsius : temperature
    }

    private func updateTemperature(to value: Double) {
        let normalized = TemperatureValue.normalized(value)
        temperature = normalized
        temperatureText = normalized.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func syncTemperature(from rawValue: String) {
        let constrained = TemperatureText.constrained(rawValue)
        temperatureText = constrained
        guard !TemperatureText.isMissing(constrained),
              let value = Double(constrained) else { return }
        temperature = TemperatureValue.normalized(value)
    }

    private func normalizeTemperatureInput() {
        guard let value = Double(temperatureText) else {
            temperatureText = TemperatureText.isMissing(temperatureText)
                ? TemperatureText.missingValue
                : temperature.formatted(.number.precision(.fractionLength(0...1)))
            return
        }
        updateTemperature(to: value)
    }
}

private struct PhotoReorderGestureOverlay: UIViewRepresentable {
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void
    let onCancelled: () -> Void

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onBegan: onBegan,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isOpaque = false

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.6
        longPress.allowableMovement = 12
        longPress.cancelsTouchesInView = false
        longPress.delaysTouchesBegan = false
        longPress.delaysTouchesEnded = false
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onBegan = onBegan
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
    }

    final class Coordinator: NSObject {
        var onBegan: () -> Void
        var onChanged: (CGFloat) -> Void
        var onEnded: (CGFloat) -> Void
        var onCancelled: () -> Void
        private var startX: CGFloat?
        private var currentGlobalX: CGFloat?
        private var initialContentOffsetX: CGFloat = 0
        private weak var horizontalScrollView: UIScrollView?
        private weak var window: UIWindow?
        private var autoScrollDisplayLink: CADisplayLink?
        private var autoScrollDisplayLinkTarget: DisplayLinkTarget?

        init(
            onBegan: @escaping () -> Void,
            onChanged: @escaping (CGFloat) -> Void,
            onEnded: @escaping (CGFloat) -> Void,
            onCancelled: @escaping () -> Void
        ) {
            self.onBegan = onBegan
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let window = gesture.view?.window else { return }
            let currentX = gesture.location(in: window).x

            switch gesture.state {
            case .began:
                startX = currentX
                currentGlobalX = currentX
                self.window = window
                horizontalScrollView = nearestHorizontalScrollView(from: gesture.view)
                initialContentOffsetX = horizontalScrollView?.contentOffset.x ?? 0
                onBegan()
                onChanged(0)
                startAutoScrollIfNeeded()
            case .changed:
                currentGlobalX = currentX
                onChanged(effectiveTranslation(at: currentX))
            case .ended:
                guard startX != nil else { return }
                currentGlobalX = currentX
                let translation = effectiveTranslation(at: currentX)
                stopAutoScroll()
                onEnded(translation)
                clearDragTracking()
            case .cancelled, .failed:
                if startX != nil {
                    stopAutoScroll()
                    onCancelled()
                }
                clearDragTracking()
            default:
                break
            }
        }

        private func nearestHorizontalScrollView(from view: UIView?) -> UIScrollView? {
            var ancestor = view?.superview
            while let current = ancestor {
                if let scrollView = current as? UIScrollView,
                   scrollView.contentSize.width > scrollView.bounds.width + 1 {
                    return scrollView
                }
                ancestor = current.superview
            }
            return nil
        }

        private func effectiveTranslation(at currentX: CGFloat) -> CGFloat {
            guard let startX else { return 0 }
            let scrolledDistance = (horizontalScrollView?.contentOffset.x ?? initialContentOffsetX)
                - initialContentOffsetX
            return currentX - startX + scrolledDistance
        }

        private func startAutoScrollIfNeeded() {
            guard horizontalScrollView != nil,
                  autoScrollDisplayLink == nil else { return }
            let target = DisplayLinkTarget(owner: self)
            autoScrollDisplayLinkTarget = target
            let displayLink = CADisplayLink(
                target: target,
                selector: #selector(DisplayLinkTarget.handle(_:))
            )
            displayLink.add(to: .main, forMode: .common)
            autoScrollDisplayLink = displayLink
        }

        private func stopAutoScroll() {
            autoScrollDisplayLink?.invalidate()
            autoScrollDisplayLink = nil
            autoScrollDisplayLinkTarget = nil
        }

        private func clearDragTracking() {
            startX = nil
            currentGlobalX = nil
            horizontalScrollView = nil
            window = nil
            initialContentOffsetX = 0
        }

        private func autoScroll(_ displayLink: CADisplayLink) {
            guard let scrollView = horizontalScrollView,
                  let window,
                  let currentGlobalX else { return }

            let viewportFrame = scrollView.convert(scrollView.bounds, to: window)
            let edgeWidth: CGFloat = 48
            let direction: CGFloat
            let intensity: CGFloat

            if currentGlobalX > viewportFrame.maxX - edgeWidth {
                direction = 1
                let edgeProgress = (currentGlobalX - (viewportFrame.maxX - edgeWidth)) / edgeWidth
                intensity = min(max(edgeProgress, 0.25), 1)
            } else if currentGlobalX < viewportFrame.minX + edgeWidth {
                direction = -1
                let edgeProgress = ((viewportFrame.minX + edgeWidth) - currentGlobalX) / edgeWidth
                intensity = min(max(edgeProgress, 0.25), 1)
            } else {
                return
            }

            let minimumOffsetX = -scrollView.adjustedContentInset.left
            let maximumOffsetX = max(
                minimumOffsetX,
                scrollView.contentSize.width - scrollView.bounds.width
                    + scrollView.adjustedContentInset.right
            )
            let speed: CGFloat = 900
            let step = direction * speed * intensity * displayLink.duration
            let nextOffsetX = min(
                max(scrollView.contentOffset.x + step, minimumOffsetX),
                maximumOffsetX
            )
            guard abs(nextOffsetX - scrollView.contentOffset.x) > 0.1 else { return }

            scrollView.setContentOffset(
                CGPoint(x: nextOffsetX, y: scrollView.contentOffset.y),
                animated: false
            )
            onChanged(effectiveTranslation(at: currentGlobalX))
        }

        private final class DisplayLinkTarget: NSObject {
            weak var owner: Coordinator?

            init(owner: Coordinator) {
                self.owner = owner
            }

            @objc func handle(_ displayLink: CADisplayLink) {
                owner?.autoScroll(displayLink)
            }
        }

        func dismantle() {
            let wasDragging = startX != nil
            stopAutoScroll()
            if wasDragging {
                onCancelled()
            }
            clearDragTracking()
        }
    }
}

private struct JournalWeatherConditionEditor: View {
    @Binding var condition: String
    let accessibilityIdentifier: String

    private var isMissing: Bool { condition.isEmpty }

    var body: some View {
        HStack(spacing: 12) {
            JournalDetailRowIcon(
                systemName: condition.isEmpty
                    ? "cloud.sun"
                    : WeatherConditionCatalog.systemImage(for: condition),
                color: isMissing ? AppColors.weatherMissingTint : .secondary
            )
            Text("Weather")
            Spacer(minLength: 12)
            Menu {
                Button {
                    condition = ""
                } label: {
                    Label("Unknown", systemImage: "questionmark.circle")
                }
                ForEach(WeatherConditionCatalog.supportedConditions, id: \.rawValue) { weatherCondition in
                    Button {
                        condition = weatherCondition.rawValue
                    } label: {
                        Label(
                            WeatherConditionCatalog.description(for: weatherCondition.rawValue),
                            systemImage: WeatherConditionCatalog.systemImage(for: weatherCondition.rawValue)
                        )
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(
                        condition.isEmpty
                            ? "Unknown"
                            : WeatherConditionCatalog.description(for: condition)
                    )
                    .foregroundStyle(isMissing ? AppColors.weatherMissingTint : .primary)
                    .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.trailing)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityIdentifier)
        }
        .listRowBackground(
            isMissing ? AppColors.weatherMissingTint.opacity(0.12) : nil
        )
    }
}

import SwiftUI
import UIKit
import ImageIO
import Combine

struct SyncStatusIndicator: View {
    let status: BlogItemSyncStatus

    var body: some View {
        switch status {
        case .storedLocally:
            Label("Stored locally", systemImage: "dot.circle.fill").foregroundStyle(.red)
        case .synced:
            Label("Uploaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .pending:
            Label("Uploading", systemImage: "arrow.up.circle.fill").foregroundStyle(.orange)
        case .failed:
            Label("Upload failed", systemImage: "exclamationmark.icloud.fill").foregroundStyle(.red)
        }
    }
}

struct PhotoAvailabilityIndicator: View {
    let item: BlogItemDisplay

    var body: some View {
        if item.photos.contains(where: { $0.availability == .unavailable }) {
            Label("Photo unavailable", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        } else if item.photos.contains(where: { $0.availability == .downloading }) {
            Label("Downloading photo", systemImage: "arrow.down.circle.fill")
                .foregroundStyle(.orange)
        } else {
            SyncStatusIndicator(status: item.syncStatus)
        }
    }
}

private struct PhotoSyncStatusIndicator: View {
    let photo: PhotoItemDisplay
    let syncStatus: BlogItemSyncStatus

    var body: some View {
        if photo.availability == .unavailable {
            Label("Photo unavailable", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        } else if photo.availability == .downloading {
            Label("Downloading photo", systemImage: "arrow.down.circle.fill")
                .foregroundStyle(.orange)
        } else {
            SyncStatusIndicator(status: syncStatus)
        }
    }
}

struct JournalPhotoPlaceholder: View {
    let palette: JournalPalette

    var body: some View {
        ZStack {
            palette.gradient
            Image(systemName: palette.symbol)
                .font(.system(.largeTitle, design: .rounded, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .accessibilityHidden(true)
        }
        .accessibilityLabel(palette.accessibilityLabel)
    }
}

struct MissingPhotoPlaceholder: View {
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: "photo.badge.arrow.down")
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .accessibilityLabel("Photo downloading")
    }
}

struct BrokenPhotoPlaceholder: View {
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .foregroundStyle(.red)
        }
        .accessibilityLabel("Photo unavailable")
    }
}

struct JournalPhotoSurface: View {
    nonisolated enum Scaling: Equatable {
        case fill
        case fit
    }

    let photo: PhotoItemDisplay
    let scaling: Scaling
    let maxPixelSize: Int
    @State private var image: UIImage?

    init(photo: PhotoItemDisplay, scaling: Scaling = .fit, maxPixelSize: Int = 1_600) {
        self.photo = photo
        self.scaling = scaling
        self.maxPixelSize = maxPixelSize
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .modifier(PhotoScalingModifier(scaling: scaling))
                    .accessibilityLabel(photo.caption.isEmpty ? "Photo attached to post" : photo.caption)
            } else if photo.availability == .downloading {
                MissingPhotoPlaceholder()
            } else if photo.availability == .unavailable {
                BrokenPhotoPlaceholder()
            } else if let palette = photo.palette {
                JournalPhotoPlaceholder(palette: palette)
            } else {
                MissingPhotoPlaceholder()
            }
        }
        .task(id: "\(photo.id.uuidString)#\(photo.localImagePath ?? String())#\(maxPixelSize)") {
            image = await JournalPhotoImageLoader.load(
                path: photo.localImagePath,
                cacheKey: photo.id.uuidString,
                maxPixelSize: maxPixelSize
            )
        }
    }
}

private struct PhotoScalingModifier: ViewModifier {
    let scaling: JournalPhotoSurface.Scaling

    func body(content: Content) -> some View {
        switch scaling {
        case .fill:
            content.scaledToFill().frame(maxWidth: .infinity)
        case .fit:
            content.scaledToFit().frame(maxWidth: .infinity)
        }
    }
}

private struct BlogItemPhotoStrip: View {
    private let photoSpacing: CGFloat = 10
    private let photoPeekWidth: CGFloat = 40

    let photos: [PhotoItemDisplay]
    let syncStatus: BlogItemSyncStatus

    @Environment(\.journalViewportSize) private var journalViewportSize
    @Environment(\.journalSearch) private var search

    var body: some View {
        if photos.count == 1, let photo = photos.first {
            let layout = FilmstripPhotoLayout(photo: photo)
            singlePhotoView(photo, layout: layout)
        } else {
            PhotoFilmstripLayout(
                maximumHeight: maximumPhotoHeight,
                trailingPeekWidth: photoPeekWidth + photoSpacing
            ) {
                GeometryReader { geometry in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: photoSpacing) {
                            ForEach(photos) { photo in
                                let layout = FilmstripPhotoLayout(photo: photo)
                                photoView(photo, layout: layout)
                                    .frame(width: layout.clampedAspectRatio * geometry.size.height)
                                    .frame(height: geometry.size.height)
                                    .id(photo.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                    .scrollIndicators(.hidden)
                }
            }
            .overlay {
                Color.clear
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Photo filmstrip")
                    .accessibilityIdentifier("Journal blog item photo strip")
                    .allowsHitTesting(false)
            }
        }
    }

    private var maximumPhotoHeight: CGFloat {
        FilmstripPhotoLayout.maximumPhotoHeight(for: journalViewportSize)
    }

    private func photoView(_ photo: PhotoItemDisplay, layout: FilmstripPhotoLayout) -> some View {
        Color.clear
            .overlay {
                JournalPhotoSurface(photo: photo, scaling: .fill, maxPixelSize: 1_600)
            }
            .clipShape(.rect(cornerRadius: 22))
            .accessibilityIdentifier("Journal blog item photo")
            .overlay(alignment: .bottom) {
                photoOverlay(for: photo)
            }
    }

    private func singlePhotoView(
        _ photo: PhotoItemDisplay,
        layout: FilmstripPhotoLayout
    ) -> some View {
        Color.clear
            .aspectRatio(layout.sourceAspectRatio, contentMode: .fit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: maximumPhotoHeight)
            .overlay {
                JournalPhotoSurface(photo: photo, scaling: .fill, maxPixelSize: 1_600)
            }
            .clipShape(.rect(cornerRadius: 22))
            .overlay(alignment: .bottom) {
                photoOverlay(for: photo)
            }
            .overlay {
                Color.clear
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("Journal blog item photo")
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func photoOverlay(for photo: PhotoItemDisplay) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            captionPill(for: photo)
            Spacer(minLength: 0)
            photoStatusPill(for: photo)
        }
        .padding(10)
    }

    @ViewBuilder
    private func captionPill(for photo: PhotoItemDisplay) -> some View {
        if !photo.caption.isEmpty {
            Text(search?.highlighted(AttributedString(photo.caption)) ?? AttributedString(photo.caption))
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: .capsule)
        }
    }

    @ViewBuilder
    private func photoStatusPill(for photo: PhotoItemDisplay) -> some View {
        if photo.availability == .unavailable
            || photo.availability == .downloading
            || syncStatus != .storedLocally {
            PhotoSyncStatusIndicator(photo: photo, syncStatus: syncStatus)
                .font(.caption2.weight(.semibold))
                .labelStyle(.iconOnly)
                .padding(8)
                .background(.regularMaterial, in: .circle)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(photoStatusAccessibilityLabel(for: photo))
                .accessibilityIdentifier("Journal blog item upload status pill")
        }
    }

    private func photoStatusAccessibilityLabel(for photo: PhotoItemDisplay) -> String {
        switch photo.availability {
        case .unavailable:
            "Photo unavailable"
        case .downloading:
            "Downloading photo"
        case .none, .available:
            syncStatus.accessibilityDescription
        }
    }
}

// Resolve height during layout so recycled lazy rows never resize after appearing.
struct PhotoFilmstripLayout: Layout {
    let maximumHeight: CGFloat
    let trailingPeekWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.replacingUnspecifiedDimensions().width
        let width = proposedWidth.isFinite
            ? proposedWidth
            : maximumHeight * FilmstripPhotoLayout.landscapeAspectRatio + trailingPeekWidth
        return CGSize(
            width: width,
            height: FilmstripPhotoLayout.stripHeight(
                availableWidth: width,
                maximumHeight: maximumHeight,
                trailingPeekWidth: trailingPeekWidth
            )
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(bounds.size)
        )
    }
}

struct FilmstripPhotoLayout {
    static let portraitAspectRatio: CGFloat = 3 / 4
    static let landscapeAspectRatio: CGFloat = 4 / 3
    static let verticalPhotoInset: CGFloat = 32

    let sourceAspectRatio: CGFloat

    init(photo: PhotoItemDisplay) {
        guard let width = photo.pixelWidth,
              let height = photo.pixelHeight,
              width > 0,
              height > 0 else {
            sourceAspectRatio = Self.landscapeAspectRatio
            return
        }
        sourceAspectRatio = CGFloat(width) / CGFloat(height)
    }

    init(sourceAspectRatio: CGFloat) {
        self.sourceAspectRatio = sourceAspectRatio
    }

    var clampedAspectRatio: CGFloat {
        min(max(sourceAspectRatio, Self.portraitAspectRatio), Self.landscapeAspectRatio)
    }

    static func stripHeight(
        availableWidth: CGFloat,
        maximumHeight: CGFloat,
        trailingPeekWidth: CGFloat
    ) -> CGFloat {
        guard availableWidth > trailingPeekWidth else { return maximumHeight }
        let widthLimitedHeight = (availableWidth - trailingPeekWidth) / landscapeAspectRatio
        return min(maximumHeight, widthLimitedHeight)
    }

    static func maximumPhotoHeight(for viewportSize: CGSize) -> CGFloat {
        max(0, viewportSize.height - verticalPhotoInset)
    }

}

private struct JournalViewportSizeKey: EnvironmentKey {
    static let defaultValue = CGSize(
        width: CGFloat.greatestFiniteMagnitude,
        height: CGFloat.greatestFiniteMagnitude
    )
}

extension EnvironmentValues {
    var journalViewportSize: CGSize {
        get { self[JournalViewportSizeKey.self] }
        set { self[JournalViewportSizeKey.self] = newValue }
    }
}

@MainActor
enum JournalPhotoImageLoader {
    /// Building a downsampled thumbnail requires decoding the full source image,
    /// which is tens to hundreds of megabytes for modern phone photos. Decoding
    /// every photo a scroll passes over at once can pin many concurrent full-size
    /// decodes in memory, so decode work is throttled to a small number at a time.
    nonisolated private static let maximumConcurrentDecodes = 2
    nonisolated private static let decodeLimiter = DispatchSemaphore(value: maximumConcurrentDecodes)

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 100
        cache.totalCostLimit = 48 * 1_024 * 1_024
        return cache
    }()

    /// In-flight decodes shared between concurrent requesters for the same key,
    /// so the same photo is never decoded twice at once.
    private static var inflight: [String: Task<UIImage?, Never>] = [:]

    static func load(path: String?, cacheKey: String, maxPixelSize: Int) async -> UIImage? {
        guard let path else { return nil }
        let key = "\(cacheKey)#\(path)#\(maxPixelSize)" as NSString
        let keyString = key as String
        if let cached = cache.object(forKey: key) { return cached }
        if let running = inflight[keyString] { return await running.value }

        let task = Task { () -> UIImage? in
            let image = await Self.decode(path: path, maxPixelSize: maxPixelSize)
            if let image {
                let cost = image.cgImage.map { $0.width * $0.height * 4 } ?? 0
                cache.setObject(image, forKey: key, cost: cost)
            }
            return image
        }
        inflight[keyString] = task
        defer { inflight[keyString] = nil }
        return await task.value
    }

    private static func decode(path: String, maxPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            Self.decodeThumbnail(path: path, maxPixelSize: maxPixelSize)
        }.value
    }

    nonisolated private static func decodeThumbnail(path: String, maxPixelSize: Int) -> UIImage? {
        decodeLimiter.wait()
        defer { decodeLimiter.signal() }
#if DEBUG
        JournalPhotoDecodeMetrics.shared.beginDecode()
        defer { JournalPhotoDecodeMetrics.shared.endDecode() }
#endif
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
            return Optional<UIImage>.none
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(UIImage.init(cgImage:))
    }

    /// Releases all decoded images. Called on memory pressure so scrolling leaves
    /// the app with only the images currently on screen.
    static func clearCache() {
        cache.removeAllObjects()
    }
}

#if DEBUG
/// Test-only counters that let unit tests verify the loader bounds decode
/// concurrency, deduplicates in-flight work, and releases cached images.
nonisolated final class JournalPhotoDecodeMetrics: @unchecked Sendable {
    static let shared = JournalPhotoDecodeMetrics()

    private let lock = NSLock()
    private var activeDecodes = 0
    private var peakConcurrency = 0
    private var totalDecodes = 0

    var snapshot: (peakConcurrency: Int, totalDecodes: Int) {
        lock.withLock { (peakConcurrency, totalDecodes) }
    }

    func reset() {
        lock.withLock {
            activeDecodes = 0
            peakConcurrency = 0
            totalDecodes = 0
        }
    }

    fileprivate func beginDecode() {
        lock.withLock {
            activeDecodes += 1
            peakConcurrency = max(peakConcurrency, activeDecodes)
            totalDecodes += 1
        }
    }

    fileprivate func endDecode() {
        lock.withLock { activeDecodes -= 1 }
    }
}
#endif

struct BlogItemCard: View {
    let item: BlogItemDisplay
    var dayItems: [BlogItemDisplay] = []
    var destination: (() -> AnyView)? = nil
    var onAdd: (() -> Void)? = nil
    var inlineEditingEnabled: Bool = false
    var onUpdate: ((BlogItemUpdateRequest) -> Void)? = nil
    var onUpdateText: ((BlogItem.ID, String) -> Void)? = nil
    var onDelete: ((BlogItemDisplay) -> Void)? = nil
    var onRecover: ((BlogItem.ID) -> Void)? = nil

    @StateObject private var editorState = InlineEditorState()
    @State private var metadataPillHeight: CGFloat = 29
    @State private var isEditingText = false
    @State private var isShowingLocationMap = false
    @State private var editorHeight: CGFloat = InlineTextEditorMetrics.minHeight
    @FocusState private var isTextFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.undoManager) private var undoManager
    @Environment(\.journalSearch) private var search

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardLink
                .contextMenu {
                    if inlineEditingEnabled, !isEditingText, !item.blogText.isEmpty {
                        Button("Edit text", systemImage: "pencil", action: beginInlineEditing)
                    }
                }
                .overlay(
                    alignment: Alignment(
                        horizontal: .trailing,
                        vertical: .blogItemMetadataCenter
                    )
                ) {
                    addButton
                }
                .overlay(
                    alignment: Alignment(
                        horizontal: .trailing,
                        vertical: .blogItemTextCenter
                    )
                ) {
                    if showsDetailDisclosure {
                        detailDisclosureLink
                    }
                }
            if !item.location.isEmpty {
                Button {
                    isShowingLocationMap = true
                } label: {
                    Label {
                        Text(search?.highlighted(AttributedString(item.location)) ?? AttributedString(item.location))
                    } icon: {
                        Image(systemName: "mappin.and.ellipse")
                    }
                        .font(.footnote)
                        .foregroundStyle(AppColors.locationGreen)
                        .accessibilityIdentifier("Journal blog item location")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens a map of this location")
            }
            if item.isPublished && item.publicationUnconfirmed {
                Label("Website status unconfirmed", systemImage: "icloud.slash").font(.caption)
            }
            if item.syncStatus == .failed {
                SyncStatusIndicator(status: item.syncStatus).font(.caption)
            }
        }
        .sheet(isPresented: $isShowingLocationMap) {
            BlogItemLocationMap(item: item)
        }
        .onChange(of: isTextFocused) { _, focused in
            if !focused && isEditingText {
                commitInlineEditing()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background && isEditingText {
                commitInlineEditing()
            }
        }
        .onDisappear {
            commitInlineEditing()
        }
        .onKeyPress(.escape) {
            guard isEditingText else { return .ignored }
            isTextFocused = false
            return .handled
        }
    }

    @ViewBuilder
    private var cardLink: some View {
        if isEditingText, inlineEditingEnabled {
            content
        } else if let destination {
            NavigationLink { destination() } label: { content }
                .buttonStyle(.plain)
                .contentShape(.rect)
                .accessibilityIdentifier("Journal blog item card")
                .accessibilityLabel(accessibilitySummary)
                .accessibilityValue(photoSyncAccessibilityValue)
                .accessibilityHint("Opens BlogItem details")
        } else {
            NavigationLink(value: JournalDestination.blogItem(item)) { content }
                .buttonStyle(.plain)
                .contentShape(.rect)
                .accessibilityIdentifier("Journal blog item card")
                .accessibilityLabel(accessibilitySummary)
                .accessibilityValue(photoSyncAccessibilityValue)
                .accessibilityHint("Opens BlogItem details")
        }
    }

    @ViewBuilder
    private var addButton: some View {
        if let onAdd, !isMapOnly {
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                    .frame(width: 22, height: 22)
                    .background(Color.secondary.opacity(0.16), in: .circle)
            }
            .frame(width: 44, height: 44)
            .background(Color.secondary.opacity(0.04), in: .circle)
            .contentShape(.rect)
            .buttonStyle(.plain)
            .offset(x: 11)
            .accessibilityLabel("Add blog item")
        }
    }

    private var showsDetailDisclosure: Bool {
        inlineEditingEnabled && item.photos.isEmpty && !isEditingText
    }

    private var isMapOnly: Bool {
        item.showMap && item.photos.isEmpty
            && item.blogText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var detailDisclosureLink: some View {
        if let destination {
            NavigationLink { destination() } label: { detailDisclosureLabel }
        } else {
            NavigationLink(value: JournalDestination.blogItem(item)) { detailDisclosureLabel }
        }
    }

    private var detailDisclosureLabel: some View {
        Image(systemName: "chevron.right")
            .font(.body.weight(.semibold))
            .foregroundStyle(AppColors.controlTint.opacity(0.7))
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .accessibilityLabel("View entry details")
            .accessibilityIdentifier("Journal blog item detail disclosure")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !item.photos.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    BlogItemPhotoStrip(photos: item.photos, syncStatus: item.syncStatus)
                    metadataRow
                }
            } else if !isMapOnly {
                metadataRow
            }
            if item.showMap {
                PostMapView(pins: PostMapContent.pins(for: item, dayItems: dayItems))
                if isMapOnly { publicationLock }
            }
            if isEditingText, inlineEditingEnabled {
                inlineTextEditor
            } else if !item.blogText.isEmpty {
                let linkedText = PostTextLinkifier.attributedString(item.blogText)
                Text(search?.highlighted(linkedText) ?? linkedText)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .alignmentGuide(.blogItemTextCenter) { dimensions in
                        dimensions[VerticalAlignment.center]
                    }
                    .padding(.trailing, showsDetailDisclosure ? 36 : 0)
                    .accessibilityIdentifier("Journal blog item text")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var inlineTextEditor: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $editorState.editedText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($isTextFocused)
                    .onAppear { isTextFocused = true }
                    .accessibilityLabel("Edit blog item text")
                    .accessibilityIdentifier("Journal blog item text editor")
                    .frame(height: editorHeight)
                    .padding(.trailing, 28)
                    .padding(.top, 2)

                editorMeasureText
            }
            .onPreferenceChange(InlineTextEditorHeightPreference.self) { measured in
                editorHeight = min(
                    max(
                        measured + InlineTextEditorMetrics.verticalTextInset,
                        InlineTextEditorMetrics.minHeight
                    ),
                    InlineTextEditorMetrics.maxHeight
                )
            }
            .background(alignment: .topLeading) {
                if !isTextFocused && editorState.editedText.isEmpty {
                    Text("Write an entry…")
                        .font(.body)
                        .foregroundStyle(.placeholder)
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .padding(6)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(AppColors.controlTint, lineWidth: 1)
            }
            .overlay(alignment: .topTrailing) {
                if isTextFocused, !editorState.editedText.isEmpty {
                    Button(action: clearAllText) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.tertiary)
                            .frame(width: 22, height: 22)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear all text")
                    .transition(.opacity)
                }
            }
            .onKeyPress { press in
                guard press.key == .return,
                      press.modifiers.contains(.command),
                      isEditingText else { return .ignored }
                commitFromButton()
                return .handled
            }

            if isTextFocused {
                Button(action: commitFromButton) {
                    Text("Done")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(AppColors.controlTint, in: .capsule)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Commit edits")
                .accessibilityHint("Saves your changes")
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isTextFocused)
    }

    private var editorMeasureText: some View {
        Text(editorState.editedText.isEmpty ? " " : editorState.editedText)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, InlineTextEditorMetrics.horizontalTextInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: InlineTextEditorHeightPreference.self,
                        value: proxy.size.height
                    )
                }
            }
    }

    private func beginInlineEditing() {
        guard inlineEditingEnabled else { return }
        editorState.editedText = item.blogText
        withAnimation(.easeInOut(duration: 0.15)) {
            isEditingText = true
        }
    }

    private func commitInlineEditing() {
        guard isEditingText else { return }
        switch InlineTextEditor.commitOutcome(
            originalText: item.blogText,
            editedText: editorState.editedText,
            hasPhotos: !item.photos.isEmpty || item.showMap
        ) {
        case .noChange:
            isTextFocused = false
            isEditingText = false
        case .updated:
            onUpdateText?(item.id, editorState.editedText)
            isTextFocused = false
            isEditingText = false
        case .delete:
            isEditingText = false
            editorState.editedText = item.blogText
            isTextFocused = false
            onDelete?(item)
        }
    }

    private func clearAllText() {
        let previousText = editorState.editedText
        editorState.editedText = ""
        undoManager?.registerUndo(withTarget: editorState) { target in
            target.editedText = previousText
        }
        undoManager?.setActionName("Clear Text")
    }

    private func commitFromButton() {
        guard isEditingText else { return }
        let outcome = InlineTextEditor.commitOutcome(
            originalText: item.blogText,
            editedText: editorState.editedText,
            hasPhotos: !item.photos.isEmpty || item.showMap
        )
        switch outcome {
        case .noChange:
            break
        case .updated:
            let previousSavedText = item.blogText
            undoManager?.registerUndo(withTarget: editorState) { target in
                target.undoCommit(restoredText: previousSavedText, itemID: item.id, onUpdateText: onUpdateText)
            }
            undoManager?.setActionName("Commit")
        case .delete:
            undoManager?.registerUndo(withTarget: editorState) { target in
                target.undoDelete(itemID: item.id, onRecover: onRecover)
            }
            undoManager?.setActionName("Commit")
        }
        commitInlineEditing()
    }

    @ViewBuilder
    private var publicationLock: some View {
        if !item.isPublished {
            let lockSize = metadataPillHeight * 0.8
            Image(systemName: "lock.fill")
                .resizable()
                .scaledToFit()
                .frame(width: lockSize, height: lockSize, alignment: .leading)
                .scaleEffect(x: 1, y: 0.8)
                .frame(height: lockSize * 0.8)
                .foregroundStyle(AppColors.alertRed)
                .accessibilityLabel(item.publicationUnconfirmed ? "Website status unconfirmed" : "Private")
                .accessibilityIdentifier("Journal blog item publication lock")
        }
    }

    private var metadataRow: some View {
        HStack(spacing: 6) {
            Group {
                if item.photos.isEmpty {
                    metadataPillContent
                        .foregroundStyle(.secondary)
                        .background(.regularMaterial.opacity(0.75), in: .rect(cornerRadius: 12))
                } else {
                    metadataPillContent
                        .background(Color.gray.opacity(0.28), in: .rect(cornerRadius: 12))
                }
            }
            .modifier(MetadataPillAccessibility(label: metadataAccessibilityLabel))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                metadataPillHeight = $0
            }
            publicationLock
        }
        .padding(.trailing, onAdd == nil ? 0 : 36)
        .alignmentGuide(.blogItemMetadataCenter) { dimensions in
            dimensions[VerticalAlignment.center]
        }
    }

    private var metadataPillContent: some View {
        HStack(spacing: 6) {
            Text(item.author)
            Text("·")
            Text(item.metadataDateTimeText())
            if let temperature = item.weather.temperatureCelsius {
                Text("·")
                Text("\(temperature.formatted(.number))°")
            }
            if let symbol = item.weather.systemImage {
                Text("·")
                Image(systemName: symbol)
            }
            if let altitude = item.displayAltitude {
                Text("·")
                Text(altitude)
            }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var metadataAccessibilityLabel: String {
        var components = [item.author, item.metadataDateTimeText()]
        if let temperature = item.weather.temperatureCelsius {
            components.append("\(temperature.formatted(.number)) degrees")
        }
        if let condition = item.weather.condition {
            components.append(condition)
        }
        if let altitude = item.displayAltitude {
            components.append(altitude)
        }
        return components.joined(separator: ", ")
    }

    private var accessibilitySummary: String {
        var weatherComponents: [String] = []
        if let temperature = item.weather.temperatureCelsius {
            weatherComponents.append("\(temperature) degrees")
        }
        if let condition = item.weather.condition {
            weatherComponents.append(condition)
        }
        let weatherSummary = weatherComponents.isEmpty
            ? ""
            : ", \(weatherComponents.joined(separator: ", "))"
        let summary = "BlogItem by \(item.author), \(item.metadataDateTimeText()), \(item.blogText), \(item.location)\(weatherSummary)"
        if item.isPublished { return summary }
        return summary + (item.publicationUnconfirmed ? ", Website status unconfirmed" : ", Private")
    }

    private var photoSyncAccessibilityValue: String {
        guard !item.photos.isEmpty else { return "" }
        if item.photos.contains(where: { $0.availability == .unavailable }) {
            return "Photo sync status: Unavailable"
        }
        if item.photos.contains(where: { $0.availability == .downloading }) {
            return "Photo sync status: Downloading"
        }
        return "Photo sync status: \(item.syncStatus.accessibilityDescription)"
    }

}

private enum InlineTextEditorMetrics {
    static let minHeight: CGFloat = 30
    static let maxHeight: CGFloat = 252
    static let horizontalTextInset: CGFloat = 5
    static let verticalTextInset: CGFloat = 10
}

private final class InlineEditorState: ObservableObject {
    @Published var editedText: String = ""

    func undoCommit(restoredText: String, itemID: BlogItem.ID, onUpdateText: ((BlogItem.ID, String) -> Void)?) {
        editedText = restoredText
        onUpdateText?(itemID, restoredText)
    }

    func undoDelete(itemID: BlogItem.ID, onRecover: ((BlogItem.ID) -> Void)?) {
        onRecover?(itemID)
    }
}

private struct InlineTextEditorHeightPreference: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private extension VerticalAlignment {
    struct BlogItemMetadataCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }

    static let blogItemMetadataCenter = VerticalAlignment(BlogItemMetadataCenter.self)

    struct BlogItemTextCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }

    static let blogItemTextCenter = VerticalAlignment(BlogItemTextCenter.self)
}

private struct MetadataPillAccessibility: ViewModifier {
    let label: String

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier("Journal blog item metadata pill")
    }
}

struct DayPostSection: View {
    let dayPost: DayPostDisplay
    let dayNumber: Int?
    let totalDays: Int?
    var showsNewestFirst: Bool = true
    var showsActions: Bool = true
    var blogItemDestination: ((BlogItemDisplay) -> AnyView)? = nil
    var onAddBlogItem: ((BlogItemDisplay) -> Void)? = nil
    var inlineEditingEnabled: Bool = false
    var onUpdate: ((BlogItemUpdateRequest) -> Void)? = nil
    var onUpdateText: ((BlogItem.ID, String) -> Void)? = nil
    var onDelete: ((BlogItemDisplay) -> Void)? = nil
    var onRecover: ((BlogItem.ID) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            dayHeader
            ForEach(displayedItems) { item in
                if let blogItemDestination {
                    BlogItemCard(
                        item: item,
                        dayItems: dayPost.blogItems,
                        destination: { blogItemDestination(item) },
                        onAdd: onAddBlogItem.map { add in { add(item) } },
                        inlineEditingEnabled: inlineEditingEnabled,
                        onUpdate: onUpdate,
                        onUpdateText: onUpdateText,
                        onDelete: onDelete,
                        onRecover: onRecover
                    )
                } else {
                    BlogItemCard(
                        item: item,
                        dayItems: dayPost.blogItems,
                        onAdd: onAddBlogItem.map { add in { add(item) } },
                        inlineEditingEnabled: inlineEditingEnabled,
                        onUpdate: onUpdate,
                        onUpdateText: onUpdateText,
                        onDelete: onDelete,
                        onRecover: onRecover
                    )
                }
            }
        }
    }

    private var displayedItems: [BlogItemDisplay] {
        showsNewestFirst ? Array(dayPost.blogItems.reversed()) : dayPost.blogItems
    }

    private var dayHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(dayPost.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(AppTypography.listTitle)
            if let dayNumber, let totalDays {
                Text("DAY \(dayNumber) OF \(totalDays)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(dayPost.routeBreadcrumb)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppColors.locationGreen)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private extension JournalPalette {
    var gradient: LinearGradient {
        switch self {
        case .saltMarsh:
            LinearGradient(colors: [.teal.opacity(0.75), .yellow.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .harbour:
            LinearGradient(colors: [.cyan.opacity(0.75), .orange.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .lunch:
            LinearGradient(colors: [.orange.opacity(0.72), .yellow.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .flamingos:
            LinearGradient(colors: [.pink.opacity(0.7), .indigo.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .train:
            LinearGradient(colors: [.indigo.opacity(0.7), .green.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    var symbol: String {
        switch self {
        case .saltMarsh: "water.waves"
        case .harbour: "sailboat.fill"
        case .lunch: "fork.knife"
        case .flamingos: "bird.fill"
        case .train: "tram.fill"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .saltMarsh: "Placeholder image of salt marshes"
        case .harbour: "Placeholder image of the harbour"
        case .lunch: "Placeholder image of lunch"
        case .flamingos: "Placeholder image of flamingos"
        case .train: "Placeholder image of the train journey"
        }
    }
}

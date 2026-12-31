import Foundation
import GRDB
import PhotosUI
import Security
import SwiftUI
import UIKit

private nonisolated enum WebsiteHeaderPreference: Codable, Sendable {
    case gradient
    case photo(UUID)
}

nonisolated struct WebsitePublishingConfiguration: Codable, Sendable {
    let serverURL: URL
    let publishingKey: String
    fileprivate var headerPreferences: [UUID: WebsiteHeaderPreference]?

    init(serverAddress: String, publishingKey: String) throws {
        self.serverURL = try Self.serverURL(for: serverAddress)
        self.publishingKey = try Self.validatedKey(publishingKey)
    }

    static func serverURL(for serverAddress: String) throws -> URL {
        let address = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65_535).contains($0) }) ?? true,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && Self.isLocalHost(host)) else {
            throw WebsitePublishingError.message("Enter an HTTPS server address. Local servers can use HTTP.")
        }
        return url
    }

    static func validatedKey(_ publishingKey: String) throws -> String {
        let key = publishingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (16...256).contains(key.count), key.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else {
            throw WebsitePublishingError.message("Paste the publishing key from the server’s publishing-key.txt file.")
        }
        return key
    }

    static func origin(for url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
    }

    func key(for url: URL) -> String? {
        Self.origin(for: serverURL) == Self.origin(for: url) ? publishingKey : nil
    }

    private static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host == "[::1]" || host.hasSuffix(".local") { return true }
        let components = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = components.compactMap { Int($0) }
        guard components.count == 4, parts.count == 4,
              parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 127 || parts[0] == 10
            || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1]))
            || (parts[0] == 169 && parts[1] == 254)
    }
}

nonisolated enum WebsitePublishingConfigurationStore {
    private static var testAccount: String? {
#if DEBUG
        ProcessInfo.processInfo.environment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"]
#else
        nil
#endif
    }

    private static func query(account: String, synchronizable: Bool) -> [String: Any] {
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "InstaBlog.WebsitePublishing",
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: synchronizable]
    }

    private static func credentialQuery(for url: URL) -> [String: Any] {
        let account = testAccount ?? "server"
        return query(
            account: account + ":" + WebsitePublishingConfiguration.origin(for: url),
            synchronizable: testAccount == nil
        )
    }

    private static func read(_ attributes: [String: Any]) throws -> Data? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return data
    }

    static func legacyConfiguration() throws -> WebsitePublishingConfiguration? {
        guard let data = try read(query(account: testAccount ?? "server", synchronizable: false)) else { return nil }
        return try JSONDecoder().decode(WebsitePublishingConfiguration.self, from: data)
    }

    static func header(
        for blogID: UUID, in configuration: WebsitePublishingConfiguration
    ) throws -> WebsiteHeaderChange? {
        switch configuration.headerPreferences?[blogID] {
        case .none: return nil
        case .gradient: return .gradient
        case .photo(let id): return .photo(try Data(contentsOf: photoURL(id)))
        }
    }

    static func publishingKey(for url: URL, legacy: WebsitePublishingConfiguration?) throws -> String {
        if let data = try read(credentialQuery(for: url)),
           let key = String(data: data, encoding: .utf8) {
            return key
        }
        return legacy?.key(for: url) ?? ""
    }

    static func saveKey(_ publishingKey: String, for url: URL, replacing: Bool) throws {
        let key = publishingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = Data((key.isEmpty ? "" : try WebsitePublishingConfiguration.validatedKey(key)).utf8)
        let query = credentialQuery(for: url)
        let values = [kSecValueData as String: data] as CFDictionary
        var status = replacing
            ? SecItemUpdate(query as CFDictionary, values)
            : errSecItemNotFound
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = replacing ? SecItemUpdate(query as CFDictionary, values) : errSecSuccess
            }
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func photoURL(_ id: UUID) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "WebsiteHeaders", directoryHint: .isDirectory)
            .appending(path: id.uuidString + ".jpg")
    }

}

struct WebsitePublishingSettingsView: View {
    let blogID: UUID
    let blogTitle: String
    let store: WebsiteSettingsStore
    let refreshSharedHeader: () async throws -> Data?

    @Environment(\.dismiss) private var dismiss
    @State private var savedTitle: String?
    @State private var editedTitle: String?
    @State private var savedContactEmail: String?
    @State private var editedContactEmail: String?
    @State private var serverAddress = ""
    @State private var publishingKey = ""
    @State private var savedHeader: WebsiteHeaderChange?
    @State private var downloadedHeader: Data?
    @State private var pendingHeader: WebsiteHeaderChange?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var errorMessage: String?
    @State private var addressEdited = false
    @State private var keyEdited = false
    @State private var settingsLoaded = false
    @State private var isSaving = false

    private var title: String { editedTitle ?? savedTitle ?? blogTitle }

    private var headerImage: UIImage? {
        guard case .photo(let data) = pendingHeader ?? savedHeader ?? downloadedHeader.map(WebsiteHeaderChange.photo) else { return nil }
        return UIImage(data: data)
    }

    var body: some View {
        let image = headerImage
        Form {
            Section("Server") {
                TextField("Server address", text: Binding(
                    get: { serverAddress },
                    set: { changeAddress(to: $0) }
                ), prompt: Text("http://your-mac.local:8765"))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("Website server address")
                SecureField("Publishing key", text: Binding(
                    get: { publishingKey },
                    set: {
                        publishingKey = $0
                        keyEdited = true
                    }
                ))
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("Website publishing key")
            }
            Section("Web contact email") {
                TextField("Web contact email", text: Binding(
                    get: { editedContactEmail ?? savedContactEmail ?? "" },
                    set: { editedContactEmail = $0 }
                ), prompt: Text("One or more addresses, separated by commas"))
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("Web contact email")
            }
            Section("Blog header") {
                headerPreview(image)
                    .listRowInsets(EdgeInsets())
                LabeledContent("Blog title") {
                    TextField("Blog title", text: Binding(
                        get: { title },
                        set: { editedTitle = $0 }
                    ), prompt: Text(BootstrapDefaults.blogTitle))
                        .textInputAutocapitalization(.words)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("Website blog title")
                }
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("Replace header image", systemImage: "photo")
                }
                .disabled(selectedPhoto != nil)
                Button(role: .destructive) {
                    pendingHeader = .gradient
                } label: {
                    Label("Delete header image", systemImage: "trash")
                }
                .disabled(image == nil || selectedPhoto != nil)
            }
        }
        .disabled(!settingsLoaded || isSaving)
        .navigationTitle("Configure web server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!settingsLoaded || selectedPhoto != nil || isSaving)
            }
        }
        .task {
            do {
                for try await shared in store.changes(for: blogID) {
                    let draft = try store.resolve(shared, for: blogID)
                    savedTitle = draft.title
                    savedContactEmail = draft.contactEmail
                    if !addressEdited && !keyEdited {
                        serverAddress = draft.serverAddress
                        publishingKey = draft.publishingKey
                    }
                    savedHeader = draft.header
                    settingsLoaded = true
                }
            } catch is CancellationError {
                return
            } catch {
                report(error)
            }
        }
        .task(id: selectedPhoto) {
            if let selectedPhoto { await loadPhoto(selectedPhoto) }
        }
        .task(id: blogID) {
            do {
                downloadedHeader = try await refreshSharedHeader()
            } catch {
                guard !Task.isCancelled else { return }
                AppTelemetry.log("Shared header refresh failed", category: "publishing", level: .error, error: error)
            }
            do {
                let saved = try await store.load(for: blogID)
                if downloadedHeader == nil, saved.header == nil, !saved.serverAddress.isEmpty {
                    let url = try WebsitePublishingConfiguration.serverURL(for: saved.serverAddress)
                    downloadedHeader = try await WebsitePublishingService.publishedHeader(for: blogID, serverURL: url)
                }
                if let connection = try saved.connection() {
                    try await WebsitePublishingService(configuration: connection).refreshPublishedMetadata(for: blogID, store: store)
                }
            } catch {
                if !Task.isCancelled { report(error) }
            }
        }
        .alert("Web server settings", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func changeAddress(to value: String) {
        let previousURL = try? WebsitePublishingConfiguration.serverURL(for: serverAddress)
        let nextURL = try? WebsitePublishingConfiguration.serverURL(for: value)
        serverAddress = value
        addressEdited = true
        guard previousURL.map(WebsitePublishingConfiguration.origin(for:))
            != nextURL.map(WebsitePublishingConfiguration.origin(for:)) else { return }
        publishingKey = ""
        keyEdited = false
    }

    private func save() {
        isSaving = true
        let draft = WebsiteSettingsDraft(
            title: title, serverAddress: serverAddress, publishingKey: publishingKey,
            header: pendingHeader, contactEmail: editedContactEmail
        )
        Task {
            defer { isSaving = false }
            do {
                try await store.save(
                    draft, for: blogID, titleEdited: editedTitle != nil, addressEdited: addressEdited, keyEdited: keyEdited
                )
                if editedTitle != nil || pendingHeader != nil || editedContactEmail != nil {
                    let saved = try await store.load(for: blogID)
                    if let connection = try saved.connection() {
                        do {
                            try await WebsitePublishingService(configuration: connection).updateAppearance(
                                for: blogID, title: editedTitle != nil ? saved.title : nil,
                                fallbackTitle: saved.title, header: pendingHeader,
                                contactEmail: editedContactEmail == nil ? nil : saved.contactEmail
                            )
                        } catch {
                            throw WebsitePublishingError.message("Settings were saved to the journal. The website update failed. \(error.localizedDescription) Tap Save to retry.")
                        }
                    } else if !saved.serverAddress.isEmpty {
                        throw WebsitePublishingError.message("Settings were saved to the journal. Enter the publishing key and tap Save to update the website.")
                    }
                }
                dismiss()
            } catch {
                report(error)
            }
        }
    }

    private func headerPreview(_ image: UIImage?) -> some View {
        Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let image {
                    GeometryReader { geometry in
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .accessibilityLabel("Blog header image")
                    }
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 23 / 255, green: 71 / 255, blue: 90 / 255), location: 0),
                            .init(color: Color(red: 36 / 255, green: 52 / 255, blue: 90 / 255), location: 0.56),
                            .init(color: Color(red: 95 / 255, green: 49 / 255, blue: 93 / 255), location: 1),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .overlay {
                        Text(WebsiteSettingsDraft.displayTitle(title))
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding()
                            .accessibilityIdentifier("Website gradient title")
                    }
                }
            }
            .clipped()
            .overlay {
                if selectedPhoto != nil {
                    ProgressView()
                        .padding(12)
                        .background(.regularMaterial, in: .circle)
                        .accessibilityLabel("Loading header image")
                }
            }
    }

    private func loadPhoto(_ selection: PhotosPickerItem) async {
        do {
            guard let source = try await selection.loadTransferable(type: Data.self) else {
                throw WebsitePublishingError.message("This photo could not be opened.")
            }
            let data = try await JournalMutationRunner.run {
                guard let data = DayPostEmailGenerator.resizedOpaqueJPEGData(from: source, maxPixelSize: 1_600),
                      data.count <= 4 * 1_024 * 1_024 else {
                    throw WebsitePublishingError.message("This photo could not be prepared for the website.")
                }
                return data
            }
            guard !Task.isCancelled, selectedPhoto == selection else { return }
            pendingHeader = .photo(data)
        } catch {
            guard !Task.isCancelled, selectedPhoto == selection else { return }
            report(error)
        }
        selectedPhoto = nil
    }

    private func report(_ error: any Error) {
        AppTelemetry.log("Website configuration failed", category: "publishing", level: .error, error: error)
        errorMessage = error.localizedDescription
    }
}

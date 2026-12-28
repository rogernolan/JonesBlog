import Foundation
import Security
import SwiftUI

nonisolated struct WebsitePublishingConfiguration: Codable, Sendable {
    let serverURL: URL
    let publishingKey: String

    init(serverAddress: String, publishingKey: String) throws {
        let address = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65_535).contains($0) }) ?? true,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && Self.isLocalHost(host)) else {
            throw WebsitePublishingError.message("Enter the Mac’s server address, such as http://your-mac.local:8765. HTTP is limited to local addresses; other servers require HTTPS.")
        }
        let key = publishingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (16...256).contains(key.count), key.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else {
            throw WebsitePublishingError.message("Paste the publishing key from the server’s publishing-key.txt file.")
        }
        self.serverURL = url
        self.publishingKey = key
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
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "InstaBlog.WebsitePublishing",
         kSecAttrAccount as String: "server"]
    }

    static func load() throws -> WebsitePublishingConfiguration? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let saved = try JSONDecoder().decode(WebsitePublishingConfiguration.self, from: data)
        return try WebsitePublishingConfiguration(serverAddress: saved.serverURL.absoluteString, publishingKey: saved.publishingKey)
    }

    static func save(_ configuration: WebsitePublishingConfiguration) throws {
        let data = try JSONEncoder().encode(configuration)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

struct WebsitePublishingSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var serverAddress = ""
    @State private var publishingKey = ""
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $serverAddress, prompt: Text("http://your-mac.local:8765"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("Website server address")
                SecureField("Publishing key", text: $publishingKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("Website publishing key")
            } header: {
                Text("Local website")
            } footer: {
                Text("Use the address of the Mac running the server. Keep your phone and Mac on the same trusted network. The publishing key is stored securely on this device.")
            }
            Section {
                Text("Posting adds new entries and replaces changed entries. Entries already on the website are never automatically removed.")
            }
        }
        .navigationTitle("Website publishing")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    do {
                        let configuration = try WebsitePublishingConfiguration(serverAddress: serverAddress, publishingKey: publishingKey)
                        try WebsitePublishingConfigurationStore.save(configuration)
                        dismiss()
                    } catch {
                        report(error)
                    }
                }
            }
        }
        .task {
            do {
                if let configuration = try WebsitePublishingConfigurationStore.load() {
                    serverAddress = configuration.serverURL.absoluteString
                    publishingKey = configuration.publishingKey
                }
            } catch {
                report(error)
            }
        }
        .alert("Website settings could not be saved or loaded", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func report(_ error: any Error) {
        AppTelemetry.log("Website configuration failed", category: "publishing", level: .error, error: error)
        errorMessage = error.localizedDescription
    }
}

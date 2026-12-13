import SwiftUI
import WebKit

/// Per-game Steam Workshop browser. The ready-to-use section excludes
/// monetized in-game items; favorites are private to this Steam2ipa install.
struct SteamWorkshopBrowser: View {
    let appID: UInt32
    @AppStorage private var favoriteIDsJSON: String
    @State private var reloadToken = UUID()
    @State private var selectedItemID: String?
    @State private var isDownloading = false
    @State private var statusMessage: String?

    init(appID: UInt32) {
        self.appID = appID
        _favoriteIDsJSON = AppStorage(wrappedValue: "[]", "steam2ipa.workshop.favorites.\(appID)")
    }

    private var favoriteIDs: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: Data(favoriteIDsJSON.utf8))) ?? [])
    }

    private var workshopURL: URL {
        URL(string: "https://steamcommunity.com/workshop/browse/?appid=\(appID)&browsesort=trend&section=readytouseitems")!
    }

    private var selectedIsFavorite: Bool {
        guard let selectedItemID else { return false }
        return favoriteIDs.contains(selectedItemID)
    }

    private func toggleFavorite() {
        guard let selectedItemID else { return }
        var updated = favoriteIDs
        if !updated.insert(selectedItemID).inserted {
            updated.remove(selectedItemID)
        }
        favoriteIDsJSON = String(data: (try? JSONEncoder().encode(updated.sorted())) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        statusMessage = updated.contains(selectedItemID) ? "Added to Steam2ipa favorites." : "Removed from favorites."
    }

    private func downloadSelectedItem() {
        guard let selectedItemID, let numericID = UInt64(selectedItemID) else { return }
        guard !isDownloading else { return }
        isDownloading = true
        statusMessage = "Checking Workshop item…"
        Task {
            defer { isDownloading = false }
            do {
                let details = try await SteamWorkshopDownload.fetchDetails(itemID: numericID)
                guard details.consumerAppID == appID else {
                    throw SteamWorkshopDownloadError.wrongGame
                }
                guard !details.fileURL.isEmpty, let remoteURL = URL(string: details.fileURL),
                      remoteURL.scheme == "https" else {
                    throw SteamWorkshopDownloadError.multiFileItem
                }
                statusMessage = "Downloading \(details.title)…"
                let savedURL = try await SteamWorkshopDownload.download(
                    from: remoteURL, appID: appID, itemID: numericID,
                    suggestedName: details.filename
                )
                statusMessage = "Downloaded to Downloads/Workshop/\(appID)/\(numericID)/\(savedURL.lastPathComponent)"
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steam Workshop").font(.headline)
                    Text("Free, ready-to-use items for this game")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { reloadToken = UUID() } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 36, height: 36)
                        .background(.thinMaterial, in: Circle())
                }
                .accessibilityLabel("Reload Workshop")
            }

            if let selectedItemID {
                HStack(spacing: 10) {
                    Button(action: toggleFavorite) {
                        Label(selectedIsFavorite ? "Favorited" : "Favorite",
                              systemImage: selectedIsFavorite ? "heart.fill" : "heart")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button(action: downloadSelectedItem) {
                        if isDownloading {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Label("Download", systemImage: "arrow.down.circle")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isDownloading)
                }
                Text("Selected Workshop item · \(selectedItemID)")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            SteamWorkshopWebView(url: workshopURL, reloadToken: reloadToken) { itemID in
                selectedItemID = itemID
                statusMessage = nil
            }
            .frame(minHeight: 520)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text("Favorites are saved locally in Steam2ipa. Direct downloads are supported when Steam exposes a single-file download URL; multi-file Workshop items require Steam's native UGC client and are not downloaded by this version.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct SteamWorkshopWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: UUID
    let onItemChange: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onItemChange: onItemChange) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        context.coordinator.lastReloadToken = reloadToken
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastReloadToken != reloadToken else { return }
        context.coordinator.lastReloadToken = reloadToken
        view.load(URLRequest(url: url))
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastReloadToken: UUID?
        private let onItemChange: (String?) -> Void

        init(onItemChange: @escaping (String?) -> Void) {
            self.onItemChange = onItemChange
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let itemID = webView.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value }
            DispatchQueue.main.async { self.onItemChange(itemID) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else {
                decisionHandler(.cancel)
                return
            }
            let host = (url.host ?? "").lowercased()
            let isSteamHost = host == "steamcommunity.com" || host.hasSuffix(".steamcommunity.com")
                || host == "steampowered.com" || host.hasSuffix(".steampowered.com")
            if isSteamHost {
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .linkActivated {
                decisionHandler(.cancel)
                UIApplication.shared.open(url)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}

private enum SteamWorkshopDownloadError: LocalizedError {
    case unavailable
    case wrongGame
    case multiFileItem
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Steam did not provide a downloadable file for this item."
        case .wrongGame: return "This Workshop item belongs to a different game."
        case .multiFileItem: return "This item contains multiple files. Steam2ipa's direct downloader currently supports single-file Workshop items only."
        case .badResponse: return "Steam returned an invalid Workshop response."
        }
    }
}

private enum SteamWorkshopDownload {
    struct DetailsResponse: Decodable {
        let response: Payload
        struct Payload: Decodable {
            let publishedFileDetails: [Item]
            enum CodingKeys: String, CodingKey { case publishedFileDetails = "publishedfiledetails" }
        }
    }

    struct Item: Decodable {
        let result: Int
        let consumerAppID: UInt32
        let title: String
        let filename: String
        let fileURL: String
        enum CodingKeys: String, CodingKey {
            case result, title, filename
            case consumerAppID = "consumer_app_id"
            case fileURL = "file_url"
        }
    }

    static func fetchDetails(itemID: UInt64) async throws -> Item {
        var request = URLRequest(url: URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = "itemcount=1&publishedfileids%5B0%5D=\(itemID)".data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SteamWorkshopDownloadError.badResponse
        }
        let decoded = try JSONDecoder().decode(DetailsResponse.self, from: data)
        guard let item = decoded.response.publishedFileDetails.first, item.result == 1 else {
            throw SteamWorkshopDownloadError.unavailable
        }
        return item
    }

    static func download(from remoteURL: URL, appID: UInt32, itemID: UInt64,
                         suggestedName: String) async throws -> URL {
        let (temporaryURL, response) = try await URLSession.shared.download(from: remoteURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SteamWorkshopDownloadError.badResponse
        }
        let safeName = URL(fileURLWithPath: suggestedName).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
        let filename = safeName.isEmpty ? "workshop-item-\(itemID).bin" : safeName
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Downloads/Workshop/\(appID)/\(itemID)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }
}

import SwiftUI
import CryptoKit
import UIKit
import MarkdownUI

private let steamVaultSourceURL = URL(string: "https://raw.githubusercontent.com/infifunk/SteamVault/main/app-repo.json")!

private struct SteamVaultSource: Decodable {
    let apps: [SourceApp]
    struct SourceApp: Decodable {
        let bundleIdentifier: String
        let versions: [SteamVaultSourceVersion]
    }
}

struct SteamVaultSourceVersion: Codable, Identifiable {
    var id: String { "\(version)-\(buildVersion)" }
    let version: String
    let buildVersion: String
    let date: String
    let localizedDescription: String
    let downloadURL: URL
    let size: Int
    let minOSVersion: String?
    let sha256: String?
}

@MainActor
private final class SteamVaultUpdateModel: ObservableObject {
    @Published var latest: SteamVaultSourceVersion?
    @Published var isChecking = false
    @Published var checkedAt: Date?
    @Published var status: String?
    @Published var error: String?
    @Published var downloadedIPA: URL?
    @Published var isDownloading = false
    @Published var downloadProgress: Double?
    @Published var handoffMessage: String?

    var sideStoreAvailable: Bool {
        UIApplication.shared.canOpenURL(URL(string: "sidestore://")!)
    }

    var liveContainerAvailable: Bool {
        UIApplication.shared.canOpenURL(URL(string: "livecontainer://")!)
    }

    private let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    private let currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"

    init() {
        // A downloaded update is only a temporary install handoff. Clear leftovers
        // from a previous app session when SteamVault is launched again.
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let files = try? FileManager.default.contentsOfDirectory(
            at: documents,
            includingPropertiesForKeys: nil
        ) {
            for file in files where file.lastPathComponent.hasPrefix("SteamVault-")
                && file.pathExtension.lowercased() == "ipa" {
                try? FileManager.default.removeItem(at: file)
            }
        }

        if let cached = UserDefaults.standard.string(forKey: "steamvault.update.cachedRelease"),
           let data = cached.data(using: .utf8),
           let release = try? JSONDecoder().decode(SteamVaultSourceVersion.self, from: data) {
            latest = release
            status = "Previously discovered update"
        }
    }

    var hasUpdate: Bool {
        guard let latest else { return false }
        return isNewer(latest.version, than: currentVersion) ||
            (latest.version == currentVersion && ((Int(latest.buildVersion) ?? 0) > (Int(currentBuild) ?? 0)))
    }

    func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        error = nil
        status = nil
        defer { isChecking = false }
        do {
            var request = URLRequest(url: steamVaultSourceURL)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("SteamVault iOS updater", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await SteamVaultBoundedNetwork.data(for: request, limit: SteamVaultPerformanceBudget.networkResponseLimitBytes)
            guard data.count <= SteamVaultPerformanceBudget.networkResponseLimitBytes else {
                throw UpdateError.invalidFeed
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let source = try JSONDecoder().decode(SteamVaultSource.self, from: data)
            guard let app = source.apps.first(where: { $0.bundleIdentifier == "com.github.infifunk.steamvault" }),
                  let newest = app.versions.max(by: { isNewer($1.version, than: $0.version) }) else {
                throw UpdateError.invalidFeed
            }
            latest = newest
            checkedAt = Date()
            if let encoded = try? JSONEncoder().encode(newest),
               let string = String(data: encoded, encoding: .utf8) {
                UserDefaults.standard.set(string, forKey: "steamvault.update.cachedRelease")
            }
            status = hasUpdate ? "Update available" : "SteamVault is up to date"
            if !hasUpdate {
                UserDefaults.standard.removeObject(forKey: "steamvault.update.dismissedRelease")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func downloadUpdate() async {
        guard let latest, !isDownloading else { return }
        isDownloading = true
        downloadProgress = 0
        error = nil
        downloadedIPA = nil
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SteamVault-\(UUID().uuidString).ipa")
        defer {
            isDownloading = false
            downloadProgress = nil
            try? FileManager.default.removeItem(at: temporaryURL)
        }
        do {
            guard latest.downloadURL.scheme?.lowercased() == "https" else {
                throw UpdateError.invalidDownloadURL
            }
            var request = URLRequest(url: latest.downloadURL)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            guard latest.size > 0, latest.size <= UInt64(Int64.max) else { throw UpdateError.invalidFeed }
            if response.expectedContentLength > 0, response.expectedContentLength != Int64(latest.size) {
                throw UpdateError.sizeMismatch
            }
            FileManager.default.createFile(atPath: temporaryURL.path, contents: nil)
            let output = try FileHandle(forWritingTo: temporaryURL)
            defer { try? output.close() }

            let expectedLength = response.expectedContentLength > 0
                ? response.expectedContentLength : Int64(latest.size)
            var buffer = [UInt8]()
            let ioChunkSize = SteamVaultPerformanceBudget.ioBufferBytes
            buffer.reserveCapacity(ioChunkSize)
            var received: Int64 = 0
            for try await byte in bytes {
                guard received < Int64(latest.size) else { throw UpdateError.sizeMismatch }
                buffer.append(byte)
                if buffer.count >= ioChunkSize {
                    let chunk = Data(buffer)
                    try output.write(contentsOf: chunk)
                    received += Int64(chunk.count)
                    buffer.removeAll(keepingCapacity: true)
                    downloadProgress = min(1, Double(received) / Double(expectedLength))
                }
            }
            if !buffer.isEmpty {
                let chunk = Data(buffer)
                try output.write(contentsOf: chunk)
                received += Int64(chunk.count)
            }
            try output.synchronize()
            downloadProgress = 1

            guard received == Int64(latest.size) else { throw UpdateError.sizeMismatch }
            if let expected = latest.sha256?.lowercased() {
                let input = try FileHandle(forReadingFrom: temporaryURL)
                defer { try? input.close() }
                var hasher = SHA256()
                while let chunk = try input.read(upToCount: SteamVaultPerformanceBudget.ioBufferBytes), !chunk.isEmpty {
                    hasher.update(data: chunk)
                }
                let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard actual == expected else { throw UpdateError.checksumMismatch }
            }

            let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SteamVault-\(latest.version).ipa")
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            downloadedIPA = destination
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func isNewer(_ candidate: String, than installed: String) -> Bool {
        let lhs = candidate.split(separator: ".").compactMap { Int($0) }
        let rhs = installed.split(separator: ".").compactMap { Int($0) }
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    enum UpdateError: LocalizedError {
        case invalidFeed, invalidDownloadURL, sizeMismatch, checksumMismatch
        var errorDescription: String? {
            switch self {
            case .invalidFeed: return "The SteamVault source did not contain a valid app release."
            case .invalidDownloadURL: return "The release download URL must use HTTPS."
            case .sizeMismatch: return "The downloaded IPA size did not match the source listing."
            case .checksumMismatch: return "SHA-256 verification failed. The IPA was not kept."
            }
        }
    }
}


@MainActor
struct SteamVaultUpdatesScreen: View {
    @StateObject private var model = SteamVaultUpdateModel()


    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("SteamVault Updates", systemImage: "arrow.down.app.fill")
                        .font(.title2.weight(.bold))
                    Text("The latest published SteamVault release is checked when you open this page. You can also refresh manually.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
                Button {
                    Task { await model.checkForUpdates() }
                } label: {
                    HStack {
                        Label("Check Again", systemImage: "arrow.clockwise")
                        Spacer()
                        if model.isChecking { ProgressView() }
                    }
                }
                .disabled(model.isChecking)
                if let status = model.status {
                    Label(status, systemImage: model.hasUpdate ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(model.hasUpdate ? Color.accentColor : Color.green)
                }
                if let checkedAt = model.checkedAt {
                    Text("Last checked: \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.red)
                }
                if model.hasUpdate && model.downloadedIPA == nil {
                    Divider()
                    Button {
                        Task { await model.downloadUpdate() }
                    } label: {
                        HStack {
                            Label("Update", systemImage: "arrow.down.circle.fill")
                            Spacer()
                            if model.isDownloading {
                                if let progress = model.downloadProgress {
                                    ProgressView(value: progress).frame(width: 72)
                                    Text("\(Int(progress * 100))%").font(.caption.monospacedDigit())
                                } else {
                                    ProgressView()
                                }
                            }
                        }
                    }
                    .disabled(model.isDownloading)
                }
                if let release = model.latest, let ipa = model.downloadedIPA, model.hasUpdate {
                    Divider()
                    Label("Install Update", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                    if model.sideStoreAvailable {
                        Button {
                            var components = URLComponents()
                            components.scheme = "sidestore"
                            components.host = "install"
                            components.queryItems = [URLQueryItem(name: "url", value: release.downloadURL.absoluteString)]
                            guard let handoff = components.url else { return }
                            UIApplication.shared.open(handoff) { opened in
                                model.handoffMessage = opened
                                    ? "SideStore was opened with the SteamVault update."
                                    : "SideStore could not be opened. Try another install method."
                            }
                        } label: {
                            Label("Install with SideStore", systemImage: "arrow.up.forward.app")
                        }
                    }
                    if model.liveContainerAvailable {
                        Button {
                            var components = URLComponents()
                            components.scheme = "livecontainer"
                            components.host = "install"
                            components.queryItems = [URLQueryItem(name: "url", value: release.downloadURL.absoluteString)]
                            guard let handoff = components.url else { return }
                            UIApplication.shared.open(handoff) { opened in
                                model.handoffMessage = opened
                                    ? "LiveContainer was opened with the SteamVault update."
                                    : "LiveContainer could not be opened. Try another install method."
                            }
                        } label: {
                            Label("Install with LiveContainer", systemImage: "arrow.up.forward.app")
                        }
                    }
                    ShareLink(item: ipa) {
                        Label("Save / Share IPA", systemImage: "folder")
                    }
                    if let message = model.handoffMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("The IPA is downloaded and verified before these options appear. Direct installation opens the selected installer with the published IPA URL. Save / Share IPA exports the verified local copy.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let release = model.latest {
                Section("Latest Release") {
                    LabeledContent("Version", value: release.version)
                    LabeledContent("Build", value: release.buildVersion)
                    LabeledContent("Published", value: ISO8601DateFormatter().date(from: release.date)?.formatted(date: .abbreviated, time: .omitted) ?? release.date)
                    LabeledContent("IPA Size", value: ByteCountFormatter.string(fromByteCount: Int64(release.size), countStyle: .file))
                    if let minimum = release.minOSVersion {
                        LabeledContent("Minimum iOS", value: minimum)
                    }
                    Markdown(release.localizedDescription)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .markdownTheme(.gitHub)
                        .markdownBlockStyle(\.heading1) { configuration in
                            configuration.label
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .markdownTextStyle {
                                    FontSize(.em(1.65))
                                }
                        }
                        .markdownBlockStyle(\.heading2) { configuration in
                            configuration.label
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .markdownTextStyle {
                                    FontSize(.em(1.3))
                                }
                        }
                        .markdownBlockStyle(\.heading3) { configuration in
                            configuration.label
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .markdownBlockStyle(\.heading4) { configuration in
                            configuration.label
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .markdownBlockStyle(\.heading5) { configuration in
                            configuration.label
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .markdownBlockStyle(\.heading6) { configuration in
                            configuration.label
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .tint(.accentColor)
                        .textSelection(.enabled)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(SteamVaultBackdrop())
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.checkForUpdates()
        }
    }
}

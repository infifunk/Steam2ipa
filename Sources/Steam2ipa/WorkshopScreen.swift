import SwiftUI

struct WorkshopScreen: View {
    let app: SteamAppInfo
    @ObservedObject var library: SteamLibraryViewModel
    @StateObject private var downloader = WorkshopDownloader()
    @State private var itemID = ""

    private var percent: Int { Int((downloader.progress * 100).rounded()) }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Steam Workshop", systemImage: "hammer")
                        .font(.title2.bold())
                    Text("Download Workshop content for \(app.name) directly into Steam2ipa Storage.")
                        .font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("Steam App ID", value: String(app.appID))
                }
                .padding(.vertical, 5)
            }

            Section("Steam connection") {
                HStack {
                    Label(downloader.status, systemImage: downloader.status == "Connected to Steam" ? "checkmark.circle.fill" : "network")
                    Spacer()
                    if downloader.status != "Connected to Steam" {
                        Button("Connect") { Task { await downloader.connect() } }
                            .buttonStyle(.bordered)
                    }
                }
                if !downloader.lastError.isEmpty {
                    Text(downloader.lastError).font(.footnote).foregroundStyle(.orange).textSelection(.enabled)
                }
            }

            Section("Workshop item") {
                TextField("Paste Workshop item ID", text: $itemID)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                Text("Open the item's Steam Workshop page and copy the number after id= in its URL.")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    downloader.download(itemID: itemID, appID: app.appID)
                } label: {
                    Label("Download Workshop Item", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(downloader.isDownloading || downloader.status != "Connected to Steam" ||
                          library.activeDownloadAppID != nil || library.isArchiveVerifying)
                if library.activeDownloadAppID != nil {
                    Text("Pause the game download before starting a Workshop download.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }

            if downloader.isDownloading || downloader.completedFolder != nil {
                Section("Download progress") {
                    HStack {
                        Text(downloader.status)
                        Spacer()
                        Text("\(percent)%").monospacedDigit().fontWeight(.semibold)
                    }
                    ProgressView(value: downloader.progress)
                    if !downloader.currentFile.isEmpty {
                        Text(downloader.currentFile).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(3).textSelection(.enabled)
                    }
                    if downloader.totalBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: downloader.totalBytes, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if downloader.isDownloading {
                        Button("Cancel Download", role: .destructive) { downloader.cancel() }
                    }
                    if let folder = downloader.completedFolder {
                        ShareLink(item: folder) {
                            Label("Export Workshop Folder", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
        .navigationTitle("Workshop")
        .navigationBarTitleDisplayMode(.inline)
        .task { await downloader.connect() }
    }
}

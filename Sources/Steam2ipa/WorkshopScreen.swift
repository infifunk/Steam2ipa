import SwiftUI

struct WorkshopScreen: View {
    let app: SteamAppInfo
    @ObservedObject var library: SteamLibraryViewModel
    @StateObject private var downloader = WorkshopDownloader()
    @State private var searchText = ""
    @State private var quickInput = ""
    @State private var quickError = ""
    @State private var sort: WorkshopSort = .popular
    @State private var items: [SteamWorkshopItem] = []
    @State private var favoriteItems: [SteamWorkshopItem] = []
    @State private var selectedItem: SteamWorkshopItem?
    @State private var selectedTab = "Browse"
    @State private var isSearching = false
    @State private var updateIDs: Set<String> = []
    @State private var page = 1
    @State private var hasSearched = false
    @AppStorage("steam2ipa.workshop.autoUpdate") private var autoUpdate = false

    var body: some View {
        VStack(spacing: 0) {
            connectionBanner
            Picker("Workshop", selection: $selectedTab) {
                Text("Browse").tag("Browse")
                Text("Favorites").tag("Favorites")
                Text("Downloads").tag("Downloads")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if selectedTab == "Browse" {
                browseContent
            } else if selectedTab == "Favorites" {
                favoritesContent
            } else {
                downloadsContent
            }
        }
        .background(Steam2ipaBackdrop())
        .navigationTitle("Steam Workshop")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedItem) { item in
            WorkshopItemDetailSheet(item: item, isQueued: downloader.queue.contains(where: { $0.id == item.id }),
                                    isInstalled: downloader.installed.contains(where: { $0.id == item.id && $0.appID == app.appID }),
                                    isFavorite: downloader.isFavorite(item.id),
                                    toggleFavorite: { downloader.toggleFavorite(item.id) },
                                    download: { downloader.enqueue(item) })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .task {
            await downloader.connect()
            if !hasSearched { await search() }
            updateIDs = await downloader.checkForUpdates()
            if autoUpdate { downloader.updateAll() }
            await loadFavorites()
        }
        .task(id: searchText + sort.rawValue + selectedTab) {
            guard selectedTab == "Browse" else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await search()
        }
        .task(id: selectedTab) {
            if selectedTab == "Favorites" { await loadFavorites() }
        }
    }

    private var connectionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: downloader.isConnected ? "checkmark.circle.fill" : "network")
                .foregroundStyle(downloader.isConnected ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(downloader.isConnected ? "Connected to Steam" : downloader.status)
                    .font(.subheadline.weight(.semibold))
                if !downloader.lastError.isEmpty {
                    Text(downloader.lastError).font(.caption).foregroundStyle(.orange).lineLimit(2)
                } else {
                    Text(app.name).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !downloader.isConnected {
                Button("Connect") { Task { await downloader.connect() } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var browseContent: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("Paste Workshop URL or item ID", text: $quickInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") { Task { await addByLink() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(quickInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloader.isDownloading)
            }
            .padding(10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            if !quickError.isEmpty {
                Text(quickError).font(.caption).foregroundStyle(.orange).padding(.horizontal, 18)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Workshop for \(app.name)", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
            }
            .padding(11)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)

            HStack {
                Menu {
                    ForEach(WorkshopSort.allCases) { option in
                        Button(option.title) { sort = option }
                    }
                } label: {
                    Label(sort.title, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.medium))
                }
                Spacer()
                if isSearching { ProgressView().controlSize(.small) }
                Text("\(items.count) items").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)

            if items.isEmpty && !isSearching {
                ContentUnavailableView(
                    hasSearched ? "No Workshop items found" : "Search Steam Workshop",
                    systemImage: "hammer",
                    description: Text("Try another search term or change the sort order.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(items) { item in
                            WorkshopItemRow(item: item,
                                            isQueued: downloader.queue.contains(where: { $0.id == item.id }),
                                            isInstalled: downloader.installed.contains(where: { $0.id == item.id && $0.appID == app.appID }),
                                            isFavorite: downloader.isFavorite(item.id),
                                            hasUpdate: updateIDs.contains(item.id),
                                            open: { selectedItem = item },
                                            toggleFavorite: { downloader.toggleFavorite(item.id) },
                                            download: { downloader.enqueue(item) })
                        }
                        Button("Load More") {
                            page += 1
                            Task { await loadMore() }
                        }
                        .buttonStyle(.bordered)
                        .padding(.vertical, 12)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private var favoritesContent: some View {
        Group {
            if favoriteItems.isEmpty {
                ContentUnavailableView("No favorites yet", systemImage: "heart",
                                       description: Text("Tap the heart on a Workshop item to save it here."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(favoriteItems) { item in
                            WorkshopItemRow(item: item,
                                            isQueued: downloader.queue.contains(where: { $0.id == item.id }),
                                            isInstalled: downloader.installed.contains(where: { $0.id == item.id && $0.appID == app.appID }),
                                            isFavorite: true,
                                            hasUpdate: updateIDs.contains(item.id),
                                            open: { selectedItem = item },
                                            toggleFavorite: {
                                                downloader.toggleFavorite(item.id)
                                                favoriteItems.removeAll { $0.id == item.id }
                                            },
                                            download: { downloader.enqueue(item) })
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    private func loadFavorites() async {
        guard !downloader.favoriteIDs.isEmpty else {
            favoriteItems = []
            return
        }
        do {
            favoriteItems = normalize(try await SteamWorkshopAPI.details(ids: Array(downloader.favoriteIDs).sorted()))
        } catch {
            favoriteItems = []
        }
    }

    private var downloadsContent: some View {
        List {
            if downloader.isDownloading, let active = downloader.activeItem {
                Section("Downloading") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(active.title).font(.headline)
                        HStack {
                            Text(downloader.status).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(downloader.progress * 100))%").font(.caption.monospacedDigit())
                        }
                        ProgressView(value: downloader.progress)
                        if !downloader.currentFile.isEmpty {
                            Text(downloader.currentFile).font(.caption.monospaced()).lineLimit(2)
                        }
                        Button("Cancel Download", role: .destructive) { downloader.cancel() }
                    }
                }
            }
            if !downloader.queue.isEmpty {
                Section("Queue · \(downloader.queue.count)") {
                    ForEach(downloader.queue) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text("Workshop ID · \(item.id)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { downloader.removeQueued(item) } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Section("Preferences") {
                Toggle("Automatically queue updates when opened", isOn: $autoUpdate)
                Text("When enabled, Steam2ipa checks installed Workshop items and queues available updates each time this screen opens.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Check for Updates") {
                        Task { updateIDs = await downloader.checkForUpdates() }
                    }
                    Spacer()
                    Button("Update All") { downloader.updateAll() }
                        .disabled(updateIDs.isEmpty || downloader.isDownloading)
                }
                if !updateIDs.isEmpty {
                    Text("\(updateIDs.count) Workshop item(s) have updates available.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Section("Downloaded · \(downloader.installed.count)") {
                if downloader.installed.isEmpty {
                    ContentUnavailableView("No Workshop downloads", systemImage: "tray")
                } else {
                    ForEach(downloader.installed) { item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.subheadline.weight(.semibold))
                                    Text("ID \(item.id) · \(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if updateIDs.contains(item.id) {
                                    Button("Update") { downloader.updateInstalled(item) }
                                        .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                                        .disabled(downloader.isDownloading)
                                }
                            }
                            HStack {
                                if let url = downloader.reveal(item) {
                                    ShareLink(item: url) { Label("Export", systemImage: "square.and.arrow.up") }
                                } else {
                                    Text("Folder missing").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) { downloader.removeInstalled(item) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay(alignment: .bottom) {
            if downloader.completedFolder != nil {
                Text("Workshop download completed")
                    .font(.caption.weight(.medium))
                    .padding(10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
    }

    private func normalize(_ records: [SteamWorkshopItem]) -> [SteamWorkshopItem] {
        records.compactMap { record in
            guard record.appID == 0 || record.appID == app.appID else { return nil }
            var copy = record
            if copy.appID == 0 { copy.appID = app.appID }
            return copy
        }
    }

    private func addByLink() async {
        guard let id = SteamWorkshopAPI.workshopID(from: quickInput) else {
            quickError = "Paste a valid Steam Workshop URL or numeric item ID."
            return
        }
        quickError = ""
        do {
            guard var item = try await SteamWorkshopAPI.details(ids: [id]).first else {
                quickError = "Steam couldn't find that Workshop item. It may be private or removed."
                return
            }
            if item.appID == 0 { item.appID = app.appID }
            guard item.appID == app.appID else {
                quickError = "That Workshop item belongs to a different Steam game."
                return
            }
            downloader.enqueue(item)
            quickInput = ""
            selectedTab = "Downloads"
        } catch {
            quickError = error.localizedDescription
        }
    }

    private func search() async {
        isSearching = true
        page = 1
        do {
            items = normalize(try await SteamWorkshopAPI.search(appID: app.appID, term: searchText, page: 1, sort: sort))
            hasSearched = true
        } catch {
            downloaderError(error)
        }
        isSearching = false
    }

    private func loadMore() async {
        isSearching = true
        do {
            let more = normalize(try await SteamWorkshopAPI.search(appID: app.appID, term: searchText, page: page, sort: sort))
            let known = Set(items.map(\.id))
            items.append(contentsOf: more.filter { !known.contains($0.id) })
        } catch { downloaderError(error) }
        isSearching = false
    }

    private func downloaderError(_ error: Error) {
        // Keep current results visible when Steam's public Workshop endpoint is unavailable.
        if items.isEmpty { hasSearched = true }
    }
}

private struct WorkshopItemRow: View {
    let item: SteamWorkshopItem
    let isQueued: Bool
    let isInstalled: Bool
    let isFavorite: Bool
    let hasUpdate: Bool
    let open: () -> Void
    let toggleFavorite: () -> Void
    let download: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: URL(string: item.imageURL)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                        .overlay(Image(systemName: "hammer").foregroundStyle(.secondary))
                }
            }
            .frame(width: 104, height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Button(action: open) {
                    Text(item.title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                if !item.tags.isEmpty {
                    Text(item.tags.prefix(3).joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack {
                    Text(item.fileSize > 0 ? ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file) : "Workshop item")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    if hasUpdate {
                        Text("UPDATE").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
                    } else if isInstalled {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if isQueued {
                        Text("QUEUED").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }
                    Button(action: toggleFavorite) {
                        Image(systemName: isFavorite ? "heart.fill" : "heart")
                            .font(.subheadline).foregroundStyle(isFavorite ? .pink : .secondary)
                    }
                    .buttonStyle(.plain)
                    Button(action: download) {
                        Image(systemName: isQueued || isInstalled && !hasUpdate ? "checkmark" : "arrow.down.circle.fill")
                            .font(.title3)
                    }
                    .disabled(isQueued || (isInstalled && !hasUpdate))
                }
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }
}

private struct WorkshopItemDetailSheet: View {
    let item: SteamWorkshopItem
    let isQueued: Bool
    let isInstalled: Bool
    let isFavorite: Bool
    let toggleFavorite: () -> Void
    let download: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pageInfo = SteamWorkshopPageInfo.empty

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AsyncImage(url: URL(string: item.imageURL)) { phase in
                        if let image = phase.image { image.resizable().scaledToFit() }
                        else { RoundedRectangle(cornerRadius: 14).fill(.quaternary).frame(height: 190) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    Text(item.title).font(.title2.bold())
                    if !pageInfo.author.isEmpty || !pageInfo.gameName.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            if !pageInfo.author.isEmpty { Label("By \(pageInfo.author)", systemImage: "person") }
                            if !pageInfo.gameName.isEmpty { Label(pageInfo.gameName, systemImage: "gamecontroller") }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    if let rating = pageInfo.rating {
                        Label(String(format: "%.0f / 5", rating) + (pageInfo.ratingCount.map { " · \($0.formatted()) ratings" } ?? ""),
                              systemImage: "star.fill")
                            .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                    if !pageInfo.screenshots.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(pageInfo.screenshots, id: \.self) { url in
                                    AsyncImage(url: URL(string: url)) { phase in
                                        if let image = phase.image { image.resizable().scaledToFill() }
                                        else { RoundedRectangle(cornerRadius: 9).fill(.quaternary) }
                                    }
                                    .frame(width: 190, height: 110)
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                }
                            }
                        }
                    }
                    HStack {
                        Label("ID \(item.id)", systemImage: "number")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if !item.tags.isEmpty {
                        Text(item.tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.description.isEmpty ? "No description provided by the Workshop creator." : item.description)
                        .font(.body)
                        .textSelection(.enabled)
                    HStack {
                        Button(action: toggleFavorite) {
                            Image(systemName: isFavorite ? "heart.fill" : "heart")
                                .font(.title3).foregroundStyle(isFavorite ? .pink : .secondary)
                        }
                        .buttonStyle(.bordered)
                        Button(action: { download(); dismiss() }) {
                            Label(isQueued ? "In Download Queue" : (isInstalled ? "Download Again" : "Download"),
                                  systemImage: "arrow.down.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isQueued)
                        ShareLink(item: item.pageURL) { Image(systemName: "safari") }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(18)
            }
            .navigationTitle("Workshop Item")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: item.id) { pageInfo = await SteamWorkshopAPI.pageInfo(id: item.id) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

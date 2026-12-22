import Foundation
import Combine
import SteamEngine

struct WorkshopInstalledItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var appID: UInt32
    var updatedAt: Int
    var installedAt: Date
    var folderPath: String
    var previewURL: String
    var fileSize: Int64
}

@MainActor
final class WorkshopDownloader: ObservableObject {
    @Published private(set) var status = "Checking Steam session…"
    @Published private(set) var lastError = ""
    @Published private(set) var progress = 0.0
    @Published private(set) var currentFile = ""
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var isDownloading = false
    @Published private(set) var isConnected = false
    @Published private(set) var queue: [SteamWorkshopItem] = []
    @Published private(set) var installed: [WorkshopInstalledItem] = []
    @Published private(set) var availableUpdates: [String: SteamWorkshopItem] = [:]
    @Published private(set) var favoriteIDs: Set<String> = []
    @Published private(set) var completedFolder: URL?
    @Published private(set) var activeItem: SteamWorkshopItem?

    private let engine = SteamengineNewEngine()
    private var pollTask: Task<Void, Never>?
    private var activeFolder: URL?
    private var queueURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Steam2ipa/Workshop/queue.json")
    }
    private var storeURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Steam2ipa/Workshop/library.json")
    }

    init() { loadInstalled(); loadFavorites(); loadQueue() }

    func connect() async {
        guard let engine else {
            status = "Workshop engine unavailable"
            lastError = "The Steam Workshop framework was not loaded."
            return
        }
        guard let tokens = SteamTokenStore().loadTokens(),
              !tokens.accountName.isEmpty, !tokens.refreshToken.isEmpty else {
            status = "Steam sign-in required"
            lastError = "Sign in to Steam in Steam2ipa, then return here."
            return
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            status = "Storage unavailable"
            lastError = "Steam2ipa's private application storage is unavailable."
            return
        }
        let path = support.appendingPathComponent("Steam2ipa/WorkshopEngine", isDirectory: true).path
        status = "Connecting to Steam…"
        lastError = ""
        let account = tokens.accountName
        let token = tokens.refreshToken
        let result = await Task.detached(priority: .userInitiated) {
            engine.loginWithToken(account, token: token, cachePath: path)
        }.value
        if !result.isEmpty {
            status = "Connection failed"
            lastError = result
            isConnected = false
            return
        }
        status = engine.status()
        isConnected = engine.isAuthenticated()
        lastError = engine.lastError()
        if isConnected { startNext() }
    }

    func isFavorite(_ id: String) -> Bool { favoriteIDs.contains(id) }

    func toggleFavorite(_ id: String) {
        if !favoriteIDs.insert(id).inserted { favoriteIDs.remove(id) }
        saveFavorites()
    }

    private var favoritesURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Steam2ipa/Workshop/favorites.json")
    }

    private func loadFavorites() {
        guard let url = favoritesURL, let data = try? Data(contentsOf: url),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return }
        favoriteIDs = Set(ids)
    }

    private func saveFavorites() {
        guard let url = favoritesURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Array(favoriteIDs)).write(to: url, options: .atomic)
        } catch { lastError = "Couldn't save Workshop favorites: \(error.localizedDescription)" }
    }

    func enqueue(_ item: SteamWorkshopItem) {
        guard !queue.contains(where: { $0.id == item.id }),
              activeItem?.id != item.id else { return }
        queue.append(item)
        saveQueue()
        lastError = ""
        if isConnected && !isDownloading { startNext() }
    }

    func removeQueued(_ item: SteamWorkshopItem) {
        queue.removeAll { $0.id == item.id }
        saveQueue()
    }

    func startNext() {
        guard isConnected, !isDownloading, !queue.isEmpty else { return }
        let item = queue.removeFirst()
        saveQueue()
        start(item)
    }

    private func start(_ item: SteamWorkshopItem) {
        guard let engine else { lastError = "Workshop engine unavailable."; return }
        guard isConnected else { lastError = "Connect to Steam before downloading."; return }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            lastError = "Steam2ipa's Documents folder is unavailable."
            return
        }
        let folder = documents.appendingPathComponent("Workshop", isDirectory: true)
            .appendingPathComponent(String(item.appID), isDirectory: true)
            .appendingPathComponent(item.id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            lastError = error.localizedDescription
            startNext()
            return
        }
        let result = engine.downloadWorkshopItem(item.id, targetDir: folder.path)
        guard result.isEmpty else {
            lastError = result
            startNext()
            return
        }
        activeItem = item
        activeFolder = folder
        saveQueue()
        lastError = ""
        completedFolder = nil
        isDownloading = true
        WorkshopDownloadCoordinator.isActive = true
        SteamLog.event("[steam-workshop] download started id=\(item.id) app=\(item.appID)")
        DownloadBackgroundService.shared.start(name: item.title, appID: item.appID) { [weak self] in
            self?.cancel()
        }
        progress = 0
        totalBytes = item.fileSize
        currentFile = ""
        status = "Preparing Workshop download…"
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let state = engine.status()
                self.status = state
                self.lastError = engine.lastError()
                self.progress = min(1, max(0, engine.progress()))
                self.currentFile = engine.currentFile()
                self.totalBytes = max(self.totalBytes, engine.downloadBytes())
                let total = UInt64(max(1, self.totalBytes))
                let done = UInt64(max(0, Int64(Double(total) * self.progress)))
                DownloadBackgroundService.shared.update(doneBytes: done, totalBytes: total)
                if state == "Download complete" {
                    self.finishActive(success: true)
                    return
                }
                if state == "Download failed" || state == "Download cancelled" {
                    self.finishActive(success: false)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func finishActive(success: Bool) {
        DownloadBackgroundService.shared.finish(success: success, message: success ? nil : lastError)
        SteamLog.event(success ? "[steam-workshop] download completed" : "[steam-workshop] download stopped: \(lastError)")
        if success, let item = activeItem, let folder = activeFolder {
            let record = WorkshopInstalledItem(
                id: item.id, title: item.title, appID: item.appID,
                updatedAt: item.updatedAt, installedAt: Date(),
                folderPath: folder.path, previewURL: item.imageURL, fileSize: item.fileSize
            )
            installed.removeAll { $0.id == item.id && $0.appID == item.appID }
            installed.insert(record, at: 0)
            availableUpdates.removeValue(forKey: item.id)
            saveInstalled()
            completedFolder = folder
        }
        isDownloading = false
        WorkshopDownloadCoordinator.isActive = false
        activeItem = nil
        activeFolder = nil
        saveQueue()
        if !queue.isEmpty { startNext() }
    }

    func cancel() { engine?.cancelDownload() }

    func removeInstalled(_ item: WorkshopInstalledItem) {
        if FileManager.default.fileExists(atPath: item.folderPath) {
            try? FileManager.default.removeItem(atPath: item.folderPath)
        }
        installed.removeAll { $0.id == item.id && $0.appID == item.appID }
        saveInstalled()
    }

    func checkForUpdates() async -> Set<String> {
        guard !installed.isEmpty else { return [] }
        do {
            let latest = try await SteamWorkshopAPI.details(ids: installed.map(\.id))
            availableUpdates = [:]
            var changed = Set<String>()
            for record in installed {
                if let item = latest.first(where: { $0.id == record.id }),
                   item.updatedAt > record.updatedAt {
                    changed.insert(record.id)
                    availableUpdates[record.id] = item
                }
            }
            return changed
        } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    func updateInstalled(_ item: WorkshopInstalledItem) {
        guard let latest = availableUpdates[item.id] else { return }
        enqueue(latest)
    }

    func updateAll() {
        for item in installed {
            if let latest = availableUpdates[item.id] {
                enqueue(latest)
            }
        }
    }

    func reveal(_ item: WorkshopInstalledItem) -> URL? {
        guard FileManager.default.fileExists(atPath: item.folderPath) else { return nil }
        return URL(fileURLWithPath: item.folderPath, isDirectory: true)
    }

    private func loadQueue() {
        guard let url = queueURL, let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([SteamWorkshopItem].self, from: data) else { return }
        queue = records
    }

    private func saveQueue() {
        guard let url = queueURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let pending = (activeItem.map { [$0] } ?? []) + queue
            try JSONEncoder().encode(pending).write(to: url, options: .atomic)
        } catch {
            lastError = "Couldn't save Workshop queue: \(error.localizedDescription)"
        }
    }

    private func loadInstalled() {
        guard let url = storeURL, let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([WorkshopInstalledItem].self, from: data) else { return }
        installed = records.filter { FileManager.default.fileExists(atPath: $0.folderPath) }
    }

    private func saveInstalled() {
        guard let url = storeURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(installed)
            try data.write(to: url, options: .atomic)
        } catch {
            lastError = "Couldn't save Workshop library: \(error.localizedDescription)"
        }
    }
}

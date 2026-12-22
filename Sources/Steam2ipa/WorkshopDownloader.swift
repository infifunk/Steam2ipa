import Foundation
import Combine
import SteamEngine

@MainActor
enum WorkshopDownloadCoordinator {
    static var isActive = false
}

@MainActor
final class WorkshopDownloader: ObservableObject {
    @Published private(set) var status = "Checking Steam session…"
    @Published private(set) var lastError = ""
    @Published private(set) var progress = 0.0
    @Published private(set) var currentFile = ""
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var isDownloading = false
    @Published private(set) var completedFolder: URL?

    private let engine = SteamengineNewEngine()
    private var pollTask: Task<Void, Never>?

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
        let cache = support.appendingPathComponent("WorkshopEngine", isDirectory: true)
        let path = cache.path
        let account = tokens.accountName
        // Steam2ipa's saved refresh token is the CM token already used by its native session.
        let token = tokens.refreshToken
        status = "Connecting to Steam…"
        lastError = ""
        let result = await Task.detached(priority: .userInitiated) {
            engine.loginWithToken(account, token: token, cachePath: path)
        }.value
        if !result.isEmpty {
            status = "Connection failed"
            lastError = result
            return
        }
        status = engine.status()
        lastError = engine.lastError()
    }

    func download(itemID: String, appID: UInt32) {
        guard let engine else {
            lastError = "The Workshop engine is unavailable."
            return
        }
        guard !isDownloading else { return }
        let cleanID = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.allSatisfy(\.isNumber) else {
            lastError = "Enter a numeric Steam Workshop item ID."
            return
        }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            lastError = "Steam2ipa's Documents folder is unavailable."
            return
        }
        let folder = documents.appendingPathComponent("Workshop", isDirectory: true)
            .appendingPathComponent(String(appID), isDirectory: true)
            .appendingPathComponent(cleanID, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            lastError = error.localizedDescription
            return
        }
        let result = engine.downloadWorkshopItem(cleanID, targetDir: folder.path)
        guard result.isEmpty else {
            lastError = result
            status = "Download failed"
            return
        }
        isDownloading = true
        WorkshopDownloadCoordinator.isActive = true
        progress = 0
        totalBytes = 0
        currentFile = ""
        lastError = ""
        completedFolder = nil
        status = "Preparing Workshop download…"
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                self.status = engine.status()
                self.lastError = engine.lastError()
                self.progress = min(1, max(0, engine.progress()))
                self.currentFile = engine.currentFile()
                self.totalBytes = engine.downloadBytes()
                if self.status == "Download complete" {
                    self.completedFolder = folder
                    self.isDownloading = false
                    WorkshopDownloadCoordinator.isActive = false
                    return
                }
                if self.status == "Download failed" || self.status == "Download cancelled" {
                    self.isDownloading = false
                    WorkshopDownloadCoordinator.isActive = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func cancel() {
        engine?.cancelDownload()
    }

    deinit {
        pollTask?.cancel()
    }
}

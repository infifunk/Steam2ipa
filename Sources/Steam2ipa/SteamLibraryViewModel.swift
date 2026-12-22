import Foundation
import Combine

@MainActor
final class SteamLibraryViewModel: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var accountName: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var libraryApps: [SteamAppInfo] = []
    @Published private(set) var supportedApps: [UInt32: SteamAppInfo] = [:]
    @Published private(set) var ownedDLC: [SteamAppInfo] = []
    @Published private(set) var enabledDLCByGame: [UInt32: Set<UInt32>] = [:]
    @Published private(set) var downloadProgress: SteamDownloadProgress?
    @Published private(set) var downloadStatus: String?
    @Published private(set) var activeDownloadAppID: UInt32?
    @Published private(set) var lastDownloadAppID: UInt32?
    @Published private(set) var isDownloadPaused = false
    @Published private(set) var isDownloadCompleted = false
    @Published private(set) var verificationMessage: String?
    @Published private(set) var downloadFailureReport: String?

    private var session: SteamSession?
    private var fetcher: SteamLibraryFetcher?
    private var downloadTask: Task<Void, Never>?

    func refresh() async {
        guard SteamSignIn.isSignedIn else {
            accountName = nil
            libraryApps = []
            supportedApps = [:]
            ownedDLC = []
            enabledDLCByGame = [:]
            errorMessage = nil
            return
        }
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        SteamLog.event(code: "NET-000", message: "Refreshing Steam library")
        defer { isLoading = false }

        do {
            let libraryFetcher = try await connectedFetcher()
            let games = try await libraryFetcher.fetchOwnedApps()
            let ordered = games.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            libraryApps = ordered
            supportedApps = Dictionary(uniqueKeysWithValues: ordered.map { ($0.appID, $0) })
            ownedDLC = libraryFetcher.ownedDLC
            enabledDLCByGame = Dictionary(uniqueKeysWithValues: ordered.map { game in
                let owned = Set(ownedDLCIDs(for: game))
                return (game.appID, owned.subtracting(SteamDLC.offApps(Int(game.appID))))
            })
            accountName = SteamSignIn.accountName
        } catch {
            errorMessage = SteamSignIn.message(error)
            SteamLog.event(code: "NET-004", severity: .error, message: "Steam library refresh failed", details: "errorID=\(SteamSignIn.errorID(error)); reason=\(SteamSignIn.reason(error))")
        }
    }

    func dlc(for appID: UInt32) -> [SteamAppInfo] {
        guard let app = supportedApps[appID] else { return [] }
        let ids = Set(app.knownDLC)
        return ownedDLC.filter { ids.contains($0.appID) || $0.parentID == appID }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func ownedDLCIDs(for app: SteamAppInfo) -> [UInt32] {
        dlc(for: app.appID).map(\.appID)
    }

    func isDLCEnabled(_ dlcID: UInt32, for appID: UInt32) -> Bool {
        enabledDLCByGame[appID]?.contains(dlcID) ?? true
    }

    func setDLCEnabled(_ enabled: Bool, dlcID: UInt32, for appID: UInt32) {
        guard dlc(for: appID).contains(where: { $0.appID == dlcID }) else { return }
        SteamDLC.setOn(Int(dlcID), enabled, for: Int(appID))
        var selected = enabledDLCByGame[appID] ?? Set(dlc(for: appID).map(\.appID))
        if enabled { selected.insert(dlcID) } else { selected.remove(dlcID) }
        enabledDLCByGame[appID] = selected
    }

    func startDownload(appID: UInt32, verifying: Bool = false) {
        guard activeDownloadAppID == nil, !WorkshopDownloadCoordinator.isActive else { return }
        guard let app = supportedApps[appID] else {
            downloadStatus = "This app is not present in the current Steam library."
            return
        }
        guard app.installableOnWindows else {
            downloadStatus = "This title does not publish a supported Windows depot for the current installer."
            return
        }
        let selectedDLC = enabledDLCByGame[appID] ?? Set(ownedDLCIDs(for: app))
        if lastDownloadAppID != appID { downloadProgress = SteamDownloadProgress() }
        isDownloadCompleted = false
        verificationMessage = nil
        downloadFailureReport = nil
        activeDownloadAppID = appID
        lastDownloadAppID = appID
        isDownloadPaused = false
        downloadStatus = verifying ? "Preparing Steam depot verification…" : "Preparing Steam depots…"
        SteamLog.event(code: "DL-000", message: "Download started", details: "appID=\(appID); verification=\(verifying)")
        DownloadBackgroundService.shared.start(name: app.name, appID: appID) { [weak self] in
            self?.pauseDownload()
        }
        downloadTask = Task { await performDownload(appID: appID, selectedDLC: selectedDLC) }
    }

    func pauseDownload() {
        guard activeDownloadAppID != nil else { return }
        isDownloadPaused = true
        downloadStatus = "Pausing… completed chunks will be kept for resume."
        downloadTask?.cancel()
    }

    func cancelDownload() {
        pauseDownload()
    }

    func resumeDownload() {
        guard isDownloadPaused, activeDownloadAppID == nil,
              let appID = lastDownloadAppID else { return }
        startDownload(appID: appID)
    }

    private func performDownload(appID: UInt32, selectedDLC: Set<UInt32>) async {
        defer {
            activeDownloadAppID = nil
            downloadTask = nil
        }
        do {
            let libraryFetcher = try await connectedFetcher()
            guard var app = try await libraryFetcher.fetchInstallInfo(appID: appID) else {
                throw SteamError.depotNotFound(appID)
            }
            app.dlcOff = Set(ownedDLCIDs(for: app)).subtracting(selectedDLC)
            let ownedDepots = try await libraryFetcher.ownedDepotIDs()
            guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw SteamError.chunkDownloadFailed("The app's Documents folder is unavailable.")
            }
            let installName = SteamInstallFiles.safeFolderName(app.installDir.isEmpty ? app.name : app.installDir)
            let folderName = "\(installName) [\(appID)]"
            let gameRoot = documents.appendingPathComponent("Downloads", isDirectory: true)
                .appendingPathComponent(folderName, isDirectory: true)
            let steamApps = gameRoot.appendingPathComponent("steamapps", isDirectory: true)
            try FileManager.default.createDirectory(at: steamApps, withIntermediateDirectories: true)

            let engine = DepotDownloader(session: session!)
            let destination = try await engine.install(app, steamApps: steamApps,
                                                        ownedDepots: { ownedDepots },
                                                        selectedDLC: selectedDLC) { [weak self] progress in
                Task { @MainActor in
                    self?.downloadProgress = progress
                    Steam2ipaTelemetry.shared.recordDownloadProgress(cumulativeBytes: progress.doneBytes)
                    DownloadBackgroundService.shared.update(doneBytes: progress.doneBytes, totalBytes: progress.totalBytes)
                }
            }

            // Most DLC is represented by depots tagged to the parent game.
            // Some publishers instead put the DLC payload in the DLC app's
            // own product info. Download those as their own Steam app package
            // into the same library; its own installDir and appmanifest are
            // preserved exactly as Steam metadata describes them.
            let separateDLCApps = dlc(for: appID).filter { item in
                selectedDLC.contains(item.appID) &&
                !app.depots.contains(where: { $0.dlcAppID == item.appID }) &&
                !item.depots.isEmpty
            }
            var skippedDLC: [String] = []
            for ownedDLCApp in separateDLCApps {
                try Task.checkCancellation()
                guard let dlcApp = try await libraryFetcher.fetchInstallInfo(appID: ownedDLCApp.appID) else {
                    skippedDLC.append(ownedDLCApp.name)
                    continue
                }
                guard !dlcApp.installDepots().isEmpty else {
                    skippedDLC.append(ownedDLCApp.name)
                    continue
                }
                downloadStatus = "Downloading DLC package: \(dlcApp.name)"
                _ = try await engine.install(dlcApp, steamApps: steamApps,
                                             ownedDepots: { ownedDepots },
                                             selectedDLC: []) { [weak self] progress in
                    Task { @MainActor in
                        self?.downloadProgress = progress
                        Steam2ipaTelemetry.shared.recordDownloadProgress(cumulativeBytes: progress.doneBytes)
                        DownloadBackgroundService.shared.update(doneBytes: progress.doneBytes, totalBytes: progress.totalBytes)
                    }
                }
            }
            if skippedDLC.isEmpty {
                SteamLog.event(code: "DL-003", message: "Download completed", details: "appID=\(appID)")
                isDownloadPaused = false
                isDownloadCompleted = true
                downloadStatus = "Installed: \(destination.lastPathComponent)"
                DownloadBackgroundService.shared.finish(success: true, message: "\(app.name) is ready.")
                Steam2ipaTelemetry.shared.endDownload()
            } else {
                isDownloadCompleted = true
                isDownloadPaused = false
                downloadStatus = "Installed. DLC without a Windows depot was skipped: \(skippedDLC.joined(separator: ", "))"
                DownloadBackgroundService.shared.finish(success: true, message: "Game downloaded. Some DLC packages were skipped.")
            }
        } catch is CancellationError {
            isDownloadCompleted = false
            isDownloadPaused = true
            SteamLog.event(code: "DL-002", severity: .warning, message: "Download paused", details: "appID=\(appID)")
            downloadStatus = "Paused. Resume to continue from verified chunks."
            DownloadBackgroundService.shared.finish(success: false, message: "\(appID) download paused. Open Steam2ipa to resume.")
        } catch {
            isDownloadCompleted = false
            isDownloadPaused = false
            let reason = SteamSignIn.reason(error)
            let errorID = SteamSignIn.errorID(error)
            let progress = downloadProgress
            downloadFailureReport = """
            STEAM2IPA DOWNLOAD FAILURE
            App ID: \(appID)
            Error ID: \(errorID)
            Reason: \(reason)
            Progress: \(progress?.doneBytes ?? 0) / \(progress?.totalBytes ?? 0) bytes
            Timestamp: \(ISO8601DateFormatter().string(from: Date()))
            Resume: Completed chunks are retained; retrying will resume verified work.
            """
            downloadStatus = "Download failed: \(SteamSignIn.message(error))"
            SteamLog.event(code: "DL-001", severity: .error, message: "Download failed", details: downloadFailureReport ?? reason)
            DownloadBackgroundService.shared.finish(success: false, message: "Download failed: \(SteamSignIn.message(error))")
        }
    }

    /// Resolve by appmanifest first because current Steam metadata can change installDir.
    private func gameRootURL(appID: UInt32) -> URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let downloads = documents.appendingPathComponent("Downloads", isDirectory: true)
        let expected: URL?
        if let app = supportedApps[appID] {
            let installName = SteamInstallFiles.safeFolderName(app.installDir.isEmpty ? app.name : app.installDir)
            expected = downloads.appendingPathComponent("\(installName) [\(appID)]", isDirectory: true)
        } else {
            expected = nil
        }
        let manifestName = "appmanifest_\(appID).acf"
        if let expected, FileManager.default.fileExists(atPath: expected.appendingPathComponent("steamapps").appendingPathComponent(manifestName).path) {
            return expected
        }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: downloads, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        if let match = children.first(where: { child in
            FileManager.default.fileExists(atPath: child.appendingPathComponent("steamapps").appendingPathComponent(manifestName).path)
        }) {
            return match
        }
        if let expected, FileManager.default.fileExists(atPath: expected.path) { return expected }
        return nil
    }

    func isInstalled(_ appID: UInt32) -> Bool {
        guard let root = gameRootURL(appID: appID) else { return false }
        let steamApps = root.appendingPathComponent("steamapps", isDirectory: true)
        let manifest = steamApps.appendingPathComponent("appmanifest_\(appID).acf")
        let common = steamApps.appendingPathComponent("common", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: manifest.path),
              FileManager.default.fileExists(atPath: common.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: common, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return folders.contains { folder in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    @discardableResult
    func deleteGameFiles(appID: UInt32) -> Bool {
        guard activeDownloadAppID == nil, let root = gameRootURL(appID: appID) else {
            if activeDownloadAppID != nil { verificationMessage = "Pause or finish the active download before deleting its files." }
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
            if lastDownloadAppID == appID {
                lastDownloadAppID = nil
                downloadProgress = nil
                downloadStatus = nil
                isDownloadCompleted = false
                isDownloadPaused = false
            }
            verificationMessage = "Game files removed."
            return true
        } catch {
            verificationMessage = "Could not remove game files: \(error.localizedDescription)"
            SteamLog.event(code: "DL-001", severity: .error, message: "Game file deletion failed", details: "appID=\(appID); errorID=\(SteamSignIn.errorID(error)); reason=\(SteamSignIn.reason(error))")
            return false
        }
    }

    /// Runs the real depot verification path: fresh manifests are fetched,
    /// existing chunks are SHA-1 checked, and damaged/missing chunks are repaired.
    func verifyAndRepairGameFiles(appID: UInt32) {
        guard isInstalled(appID) else {
            verificationMessage = "The installation is incomplete. Use Reinstall to download it again."
            return
        }
        startDownload(appID: appID, verifying: true)
    }

    /// Delete synchronously, then start a fresh install only after deletion succeeds.
    func reinstallGame(appID: UInt32) {
        guard activeDownloadAppID == nil else {
            verificationMessage = "Pause or finish the active download before reinstalling."
            return
        }
        guard deleteGameFiles(appID: appID) else { return }
        startDownload(appID: appID)
    }

    func removeAllGameFiles() {
        guard activeDownloadAppID == nil,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let downloads = documents.appendingPathComponent("Downloads", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: downloads.path) {
                try FileManager.default.removeItem(at: downloads)
            }
            lastDownloadAppID = nil
            downloadProgress = nil
            downloadStatus = nil
            isDownloadPaused = false
            isDownloadCompleted = false
            verificationMessage = "All downloaded game files removed."
        } catch {
            verificationMessage = "Could not remove game files: \(error.localizedDescription)"
            SteamLog.event(code: "DL-001", severity: .error, message: "Bulk game file deletion failed", details: "errorID=\(SteamSignIn.errorID(error)); reason=\(SteamSignIn.reason(error))")
        }
    }

    func resetInMemoryState() {
        downloadTask?.cancel()
        downloadTask = nil
        session = nil
        fetcher = nil
        isLoading = false
        accountName = nil
        errorMessage = nil
        libraryApps = []
        supportedApps = [:]
        ownedDLC = []
        enabledDLCByGame = [:]
        downloadProgress = nil
        downloadStatus = nil
        activeDownloadAppID = nil
        lastDownloadAppID = nil
        isDownloadPaused = false
        isDownloadCompleted = false
        verificationMessage = nil
        downloadFailureReport = nil
    }

    func retryFailedDownload() {
        guard let appID = lastDownloadAppID, activeDownloadAppID == nil else { return }
        startDownload(appID: appID)
    }

    @Published private(set) var archiveVerificationReport: SteamArchiveVerificationReport?
    @Published private(set) var localArchiveVerificationReport: LocalArchiveVerificationReport?
    @Published private(set) var localArchiveVerificationError: String?
    @Published private(set) var archiveVerificationError: String?
    @Published private(set) var isArchiveVerifying = false
    @Published private(set) var archiveVerificationMode: String?
    @Published private(set) var archiveVerificationCurrentFile = ""
    @Published private(set) var archiveVerificationCompletedFiles = 0
    @Published private(set) var archiveVerificationTotalFiles = 0

    private func beginArchiveCheck(_ mode: String, url: URL) -> Bool {
        guard !isArchiveVerifying, activeDownloadAppID == nil, !WorkshopDownloadCoordinator.isActive else { return false }
        isArchiveVerifying = true
        archiveVerificationMode = mode
        archiveVerificationCurrentFile = "Reading ZIP directory…"
        archiveVerificationCompletedFiles = 0
        archiveVerificationTotalFiles = 0
        Steam2ipaCrashLog.beginValidation(archive: url)
        return true
    }

    private func updateArchiveProgress(_ file: String, _ completed: Int, _ total: Int) {
        archiveVerificationCurrentFile = file
        archiveVerificationCompletedFiles = completed
        archiveVerificationTotalFiles = total
        Steam2ipaCrashLog.updateValidation(stage: archiveVerificationMode == "local" ? "Comparing installed files" : "Verifying Steam depot chunks",
            currentFile: file, completedFiles: completed, totalFiles: total)
    }

    private func finishArchiveCheck(_ url: URL, accessed: Bool) {
        if accessed { url.stopAccessingSecurityScopedResource() }
        Steam2ipaCrashLog.finishValidation()
        isArchiveVerifying = false
        archiveVerificationMode = nil
    }

    private func archiveContext(_ url: URL) async throws -> ([SteamArchiveEntry], SteamAppInfo) {
        let entries = try await Task.detached(priority: .userInitiated) {
            try SteamArchiveReader.entries(in: url)
        }.value
        guard !entries.isEmpty else { throw SteamArchiveValidationError.malformed("archive contains no files") }
        let candidates = libraryApps.filter { app in
            let idSuffix = "[\(app.appID)]"
            let install = SteamInstallFiles.safeFolderName(app.installDir.isEmpty ? app.name : app.installDir)
            return entries.contains { entry in
                let first = entry.path.split(separator: "/").first.map(String.init) ?? ""
                return first.hasSuffix(idSuffix) || first.caseInsensitiveCompare(install) == .orderedSame
            }
        }
        guard candidates.count == 1, let detected = candidates.first else {
            if candidates.count > 1 {
                throw SteamArchiveValidationError.malformed("More than one Steam game matched this archive. Export one game per ZIP.")
            }
            throw SteamArchiveValidationError.malformed("Could not identify this ZIP as a game in your signed-in Steam library. Keep the game's folder name in the ZIP.")
        }
        return (entries, detected)
    }

    func clearLocalArchiveVerification() {
        localArchiveVerificationReport = nil
        localArchiveVerificationError = nil
    }

    func validateArchiveLocal(_ url: URL) async {
        guard beginArchiveCheck("local", url: url) else {
            localArchiveVerificationError = "Another verification or download is already running."
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { finishArchiveCheck(url, accessed: accessed) }
        localArchiveVerificationReport = nil
        localArchiveVerificationError = nil
        SteamLog.event(code: "ZIP-LOCAL", message: "Local-only ZIP comparison started", details: "archive=\(url.lastPathComponent)")
        do {
            let (entries, detected) = try await archiveContext(url)
            guard let root = gameRootURL(appID: detected.appID),
                  FileManager.default.fileExists(atPath: root.path) else {
                throw SteamArchiveValidationError.malformed("This game is not installed in Steam2ipa Storage. Download it before using local comparison.")
            }
            updateArchiveProgress("Preparing local file list…", 0, 0)
            let report = try await Task.detached(priority: .userInitiated) {
                try LocalArchiveValidator.verify(archive: url, entries: entries, installedRoot: root,
                    appID: detected.appID, gameName: detected.name) { file, done, total in
                        Task { @MainActor in self.updateArchiveProgress(file, done, total) }
                    }
            }.value
            localArchiveVerificationReport = report
            SteamLog.event(code: "ZIP-LOCAL", message: "Local-only ZIP comparison completed",
                details: "appID=\(report.appID); matched=\(report.matched); missing=\(report.missing); corrupted=\(report.corrupted); unexpected=\(report.unexpected)")
        } catch {
            let errorID = SteamSignIn.errorID(error)
            let description = error.localizedDescription
            localArchiveVerificationError = description.contains("[\(errorID)]") ? description : "[\(errorID)] \(description)"
            SteamLog.event(code: "ZIP-LOCAL", severity: .error, message: "Local-only ZIP comparison failed",
                details: "errorID=\(SteamSignIn.errorID(error)); reason=\(SteamSignIn.reason(error))")
        }
    }

    func validateArchiveSteam(_ url: URL) async {
        guard beginArchiveCheck("steam", url: url) else {
            archiveVerificationError = "Another verification or download is already running."
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { finishArchiveCheck(url, accessed: accessed) }
        archiveVerificationReport = nil
        archiveVerificationError = nil
        SteamLog.event(code: "ZIP-VERIFY", message: "Steam-only ZIP verification started", details: "archive=\(url.lastPathComponent)")
        do {
            let (entries, detected) = try await archiveContext(url)
            updateArchiveProgress("Fetching Steam depot manifests…", 0, 0)
            let fetcher = try await connectedFetcher()
            guard let app = try await fetcher.fetchInstallInfo(appID: detected.appID) else {
                throw SteamError.depotNotFound(detected.appID)
            }
            let owned = try await fetcher.ownedDepotIDs()
            let engine = DepotDownloader(session: session!)
            let report = try await engine.verifyArchive(app, archive: url, entries: entries, ownedDepots: owned) { file, done, total in
                Task { @MainActor in self.updateArchiveProgress(file, done, total) }
            }
            archiveVerificationReport = report
            SteamLog.event(code: "ZIP-VERIFY", message: "Steam-only ZIP verification completed",
                details: "appID=\(report.appID); matched=\(report.matched); missing=\(report.missing); corrupted=\(report.corrupted); unexpected=\(report.unexpected)")
        } catch {
            let errorID = SteamSignIn.errorID(error)
            archiveVerificationError = "[\(errorID)] \(error.localizedDescription)"
            SteamLog.event(code: "ZIP-VERIFY", severity: .error, message: "Steam-only ZIP verification failed",
                details: "errorID=\(errorID); reason=\(SteamSignIn.reason(error))")
        }
    }

    private func connectedFetcher() async throws -> SteamLibraryFetcher {
        let activeSession: SteamSession
        if let session {
            activeSession = session
        } else {
            activeSession = SteamSession()
            session = activeSession
        }
        try await activeSession.connectAndLogin()

        if let fetcher { return fetcher }
        let newFetcher = SteamLibraryFetcher(session: activeSession)
        fetcher = newFetcher
        return newFetcher
    }
}

import AVFoundation
import BackgroundTasks
import UIKit
import UserNotifications

/// Keeps a user-started Steam download running after Steam2ipa is backgrounded.
/// iOS 26+ uses Apple's continued-processing task. Older iOS versions use the
/// optional silent-audio compatibility path while a download is active.
@MainActor
final class DownloadBackgroundService {
    static let shared = DownloadBackgroundService()

    private let taskIdentifier = "com.infifunk.steam2ipa.download.queue"
    // Store as AnyObject so the iOS 26-only type is not exposed in an iOS 17 property declaration.
    private var continuedTask: AnyObject?
    private var registrationAttempted = false
    private var audioPlayer: AVAudioPlayer?
    private var expiration: (() -> Void)?
    private var downloadName = "Steam download"
    private var isActive = false
    private static let silentAudioPreferenceKey = "steamvault.debug.silentAudio.enabled"
    private var notificationPermissionRequested = false

    private init() {}

    func start(name: String, appID: UInt32, onExpiration: @escaping () -> Void) {
        guard !isActive else { return }
        isActive = true
        downloadName = name
        expiration = onExpiration
        requestNotificationPermission()
        startSilentAudioIfEnabled()

        if #available(iOS 26.0, *) {
            submitContinuedTask()
        }
    }

    func update(doneBytes: UInt64, totalBytes: UInt64) {
        let total = Int64(clamping: totalBytes)
        let completed = Int64(clamping: min(doneBytes, totalBytes))
        let fraction = total > 0 ? min(1, max(0, Double(completed) / Double(total))) : 0
        guard #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask else { return }
        let backgroundTotal = Int64(clamping: max(totalBytes, 1))
        if task.progress.totalUnitCount != backgroundTotal {
            task.progress.totalUnitCount = backgroundTotal
        }
        task.progress.completedUnitCount = Int64(clamping: min(doneBytes, totalBytes))
    }

    func finish(success: Bool, message: String? = nil) {
        guard isActive else { return }
        let wasBackgrounded = UIApplication.shared.applicationState != .active
        isActive = false
        expiration = nil
        stopSilentAudio()

        if #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
            continuedTask = nil
        }

        guard wasBackgrounded else { return }
        let title = success ? "Download complete" : "Download stopped"
        let body = message ?? (success ? "\(downloadName) is ready." : "\(downloadName) did not finish.")
        postNotification(title: title, body: body)
    }

    @available(iOS 26.0, *)
    private func submitContinuedTask() {
        guard !registrationAttempted else { return }
        registrationAttempted = true

        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: .main
        ) { [weak self] task in
            guard let continued = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated {
                self?.attach(continued)
            }
        }

        guard registered else {
            SteamLog.event("[bg-download] continued-processing registration failed; audio fallback remains user-controlled")
            startSilentAudioFallback()
            return
        }

        let request = BGContinuedProcessingTaskRequest(
            identifier: taskIdentifier,
            title: "Downloading \(downloadName)",
            subtitle: "Steam2ipa game download"
        )
        request.strategy = .fail

        do {
            try BGTaskScheduler.shared.submit(request)
            SteamLog.event("[bg-download] continued-processing request submitted")
        } catch {
            SteamLog.event("[bg-download] continued-processing request refused; using audio fallback: \(error.localizedDescription)")
            startSilentAudioFallback()
        }
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGContinuedProcessingTask) {
        guard isActive else {
            task.setTaskCompleted(success: false)
            return
        }
        continuedTask = task
        task.progress.totalUnitCount = 1
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
                    SteamLog.event("[bg-download] continued-processing task expired; pausing download")
                    (self.continuedTask as? BGContinuedProcessingTask)?.setTaskCompleted(success: false)
                    self.continuedTask = nil
                    self.stopSilentAudio()
                    self.isActive = false
                    let callback = self.expiration
                    self.expiration = nil
                    self.postNotification(title: "Download paused", body: "Open Steam2ipa to resume \(self.downloadName).")
                    callback?()
                }
            }
        }
        SteamLog.event("[bg-download] continued-processing task started")
    }

    /// The Debug preference is opt-in and may be changed while a download is active.
    func setSilentAudioEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.silentAudioPreferenceKey)
        guard isActive else { return }
        if enabled { startSilentAudioFallback() } else { stopSilentAudio() }
    }

    private func startSilentAudioIfEnabled() {
        guard UserDefaults.standard.bool(forKey: Self.silentAudioPreferenceKey) else { return }
        startSilentAudioFallback()
    }

    // Optional compatibility path. It runs only when explicitly enabled in
    // Settings › Debug and only while a user-started download is active.
    // iOS may still interrupt or terminate it; this is not a runtime guarantee.
    private func startSilentAudioFallback() {
        guard audioPlayer == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let sampleRate: UInt32 = 8_000
            let sampleCount: UInt32 = 8_000
            let dataSize = sampleCount * 2
            let chunkSize = 36 + dataSize
            let byteRate = sampleRate * 2
            var wav = Data()
            wav.append(contentsOf: "RIFF".utf8)
            withUnsafeBytes(of: chunkSize.littleEndian) { wav.append(contentsOf: $0) }
            wav.append(contentsOf: "WAVEfmt ".utf8)
            withUnsafeBytes(of: UInt32(16).littleEndian) { wav.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(1).littleEndian) { wav.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(1).littleEndian) { wav.append(contentsOf: $0) }
            withUnsafeBytes(of: sampleRate.littleEndian) { wav.append(contentsOf: $0) }
            withUnsafeBytes(of: byteRate.littleEndian) { wav.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(2).littleEndian) { wav.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(16).littleEndian) { wav.append(contentsOf: $0) }
            wav.append(contentsOf: "data".utf8)
            withUnsafeBytes(of: dataSize.littleEndian) { wav.append(contentsOf: $0) }
            wav.append(Data(repeating: 0, count: Int(dataSize)))

            let player = try AVAudioPlayer(data: wav)
            player.numberOfLoops = -1
            player.volume = 0
            player.prepareToPlay()
            guard player.play() else {
                throw NSError(domain: "Steam2ipa.BackgroundAudio", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Silent audio could not start."])
            }
            audioPlayer = player
            SteamLog.event("[bg-download] user-enabled silent-audio fallback started")
        } catch {
            SteamLog.event("[bg-download] user-enabled background audio unavailable: \(error.localizedDescription)")
        }
    }

    private func stopSilentAudio() {
        guard let player = audioPlayer else { return }
        player.stop()
        audioPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func requestNotificationPermission() {
        guard !notificationPermissionRequested else { return }
        notificationPermissionRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            SteamLog.event("[bg-download] notification permission granted=\(granted)")
        }
    }

    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "steamvault.download.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}

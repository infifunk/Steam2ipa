import SwiftUI
import Combine
import Darwin
import MachO

/// One source of truth for the Performance page and draggable debug overlay.
@MainActor
final class SteamVaultTelemetry: ObservableObject {
    static let shared = SteamVaultTelemetry()

    @Published private(set) var memoryBytes: UInt64 = 0
    @Published private(set) var cpuPercent: Double?
    @Published private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var downloadBytesPerSecond: Double = 0
    @Published private(set) var transferActive = false
    @Published private(set) var history: [Double] = []

    private var previousCPUSeconds: Double?
    private var previousSample = Date()
    private var previousTransferBytes: UInt64 = 0
    private var previousTransferSample = Date()
    private var sampler: Task<Void, Never>?

    private init() {
        sample()
        sampler = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                self?.sample()
            }
        }
    }

    /// Feed cumulative bytes from the real Steam depot progress callback.
    func recordDownloadProgress(cumulativeBytes: UInt64) {
        let now = Date()
        let elapsed = now.timeIntervalSince(previousTransferSample)
        if elapsed > 0 {
            let delta = cumulativeBytes >= previousTransferBytes ? cumulativeBytes - previousTransferBytes : cumulativeBytes
            downloadBytesPerSecond = Double(delta) / elapsed
            transferActive = downloadBytesPerSecond > 0
            history.append(downloadBytesPerSecond)
            if history.count > 60 { history.removeFirst(history.count - 60) }
        }
        previousTransferBytes = cumulativeBytes
        previousTransferSample = now
    }

    func endDownload() {
        transferActive = false
        downloadBytesPerSecond = 0
        previousTransferBytes = 0
        previousTransferSample = Date()
    }

    func formattedSpeed(_ speed: Double? = nil) -> String {
        let value = speed ?? downloadBytesPerSecond
        let mb = value / 1_000_000
        return String(format: "%.2f MB/s", mb)
    }

    var thermalLabel: String {
        switch thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    var thermalColor: Color {
        switch thermalState {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return .red
        @unknown default: return .secondary
        }
    }

    private func sample() {
        memoryBytes = Self.physicalFootprint()
        thermalState = ProcessInfo.processInfo.thermalState
        let now = Date()
        let cpu = Self.processCPUSeconds()
        let elapsed = now.timeIntervalSince(previousSample)
        if let previousCPUSeconds, elapsed > 0 {
            cpuPercent = max(0, min(100, (cpu - previousCPUSeconds) / elapsed * 100))
        }
        previousCPUSeconds = cpu
        previousSample = now
        if !transferActive { downloadBytesPerSecond = 0 }
    }

    private static func physicalFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }
}

import SwiftUI
import Foundation

/// Shared application memory-budget policy. Subsystems should consult this
/// value before growing buffers, caches, or concurrent work.
enum SteamVaultPerformanceBudget {
    static let preferenceKey = "steamvault.performance.memoryBudgetBytes"
    static let minimumBytes: UInt64 = 1_073_741_824

    static var physicalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    static var maximumBytes: UInt64 {
        physicalMemoryBytes / 2
    }

    static var supportsMinimumBudget: Bool {
        maximumBytes >= minimumBytes
    }

    static var recommendedBytes: UInt64 {
        guard supportsMinimumBudget else { return 0 }
        // Start conservatively at 25% of physical RAM, bounded by the
        // supported 1 GB minimum and 50% ceiling.
        return min(max(physicalMemoryBytes / 4, minimumBytes), maximumBytes)
    }

    /// Shared I/O working-buffer size, scaled conservatively with the selected budget.
    static var ioBufferBytes: Int {
        let fraction = Double(selectedBytes) / Double(max(maximumBytes, 1))
        return Int(64 * 1024 + 192 * 1024 * min(max(fraction, 0), 1))
    }

    /// Thermal pressure reduces parallel work even when the configured
    /// memory budget would otherwise allow more concurrency.
    private static var thermalConcurrencyFactor: Int {
        switch ProcessInfo.processInfo.thermalState {
        case .critical, .serious: return 1
        case .fair: return 2
        case .nominal: return 4
        @unknown default: return 1
        }
    }

    /// Concurrent chunk requests are bounded by both memory and thermal state.
    static var downloadConcurrency: Int {
        min(8, max(1, Int(selectedBytes / (512 * 1024 * 1024))), thermalConcurrencyFactor)
    }

    static var verificationConcurrency: Int {
        min(4, max(1, Int(selectedBytes / (768 * 1024 * 1024))), thermalConcurrencyFactor)
    }

    /// Maximum in-memory response size for control-plane network requests.
    /// Large game payloads use streaming-to-disk paths instead.
    static var networkResponseLimitBytes: Int {
        Int(min(16 * 1024 * 1024, max(1 * 1024 * 1024, selectedBytes / 64)))
    }

    /// Per-operation decompression output cap. Keeps hostile size fields from
    /// allocating a large output buffer in one operation.
    static var decompressionOutputLimitBytes: Int {
        Int(min(256 * 1024 * 1024, max(16 * 1024 * 1024, selectedBytes / 8)))
    }

    /// Input bound for local Steam KeyValues metadata parsing.
    static var metadataInputLimitBytes: Int {
        Int(min(4 * 1024 * 1024, max(1 * 1024 * 1024, selectedBytes / 256)))
    }

    /// Maximum compressed depot-manifest and content response held in memory.
    static var manifestPayloadLimitBytes: Int {
        Int(min(64 * 1024 * 1024, max(8 * 1024 * 1024, selectedBytes / 16)))
    }

    /// Export stops before using the entire configured working-memory budget.
    static var exportFootprintLimit: UInt64 {
        selectedBytes > 0 ? selectedBytes * 3 / 4 : minimumBytes / 2
    }

    static var selectedBytes: UInt64 {
        let stored = UserDefaults.standard.object(forKey: preferenceKey) as? NSNumber
        let requested = stored.map { max(0, $0.uint64Value) } ?? recommendedBytes
        guard supportsMinimumBudget else { return 0 }
        return min(max(requested, minimumBytes), maximumBytes)
    }

    static func setSelectedBytes(_ value: UInt64) {
        guard supportsMinimumBudget else { return }
        UserDefaults.standard.set(NSNumber(value: min(max(value, minimumBytes), maximumBytes)),
                                  forKey: preferenceKey)
        NotificationCenter.default.post(name: .steamVaultMemoryBudgetDidChange, object: nil)
    }

    static func formatted(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}

extension Notification.Name {
    static let steamVaultMemoryBudgetDidChange = Notification.Name("SteamVaultMemoryBudgetDidChange")
}

struct PerformanceScreen: View {
    @AppStorage(SteamVaultPerformanceBudget.preferenceKey) private var memoryBudgetBytes = 0.0
    @State private var thermalState = ProcessInfo.processInfo.thermalState

    private var physicalRAM: UInt64 { SteamVaultPerformanceBudget.physicalMemoryBytes }
    private var maximum: UInt64 { SteamVaultPerformanceBudget.maximumBytes }
    private var minimum: UInt64 { SteamVaultPerformanceBudget.minimumBytes }
    private var supported: Bool { SteamVaultPerformanceBudget.supportsMinimumBudget }
    private var selected: UInt64 {
        guard supported else { return 0 }
        let raw = memoryBudgetBytes > 0 ? UInt64(memoryBudgetBytes) : SteamVaultPerformanceBudget.recommendedBytes
        return min(max(raw, minimum), maximum)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Device Memory", systemImage: "memorychip")
                        .font(.headline)
                    HStack(alignment: .firstTextBaseline) {
                        Text(SteamVaultPerformanceBudget.formatted(physicalRAM))
                            .font(.largeTitle.bold()).monospacedDigit()
                        Spacer()
                        Text("Physical RAM").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("Maximum SteamVault budget", systemImage: "slider.horizontal.3")
                        Spacer()
                        Text(SteamVaultPerformanceBudget.formatted(maximum))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    Text("The maximum is 50% of detected physical RAM. The budget is an internal target for SteamVault's working memory, not an iOS memory entitlement or a guarantee that iOS will allow the full amount.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            Section("Memory Budget") {
                if supported {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(SteamVaultPerformanceBudget.formatted(selected))
                                .font(.title2.bold()).monospacedDigit()
                            Spacer()
                            Text("1 GB – 50% RAM")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(selected) },
                                set: { memoryBudgetBytes = $0; SteamVaultPerformanceBudget.setSelectedBytes(UInt64(max(0, $0))) }
                            ),
                            in: Double(minimum)...Double(maximum),
                            step: 268_435_456
                        )
                        HStack {
                            Text(SteamVaultPerformanceBudget.formatted(minimum))
                            Spacer()
                            Text(SteamVaultPerformanceBudget.formatted(maximum))
                        }
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Use Recommended Budget") {
                            let value = SteamVaultPerformanceBudget.recommendedBytes
                            memoryBudgetBytes = Double(value)
                            SteamVaultPerformanceBudget.setSelectedBytes(value)
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    Text("Lower budgets make SteamVault process work more conservatively by limiting the memory available to buffers, caches, and concurrent operations. This can reduce resource pressure but may make downloads, verification, and ZIP operations slower.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Label("This device does not meet SteamVault's 1 GB minimum memory-budget requirement.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("The detected device has less than 2 GB of physical RAM, so a 1 GB budget cannot fit within the 50% maximum. Full SteamVault workloads may not be supported.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("Active Resource Limits") {
                LabeledContent("Download operations", value: "\(SteamVaultPerformanceBudget.downloadConcurrency) concurrent")
                LabeledContent("Verification workers", value: "\(SteamVaultPerformanceBudget.verificationConcurrency)")
                LabeledContent("I/O working buffer", value: SteamVaultPerformanceBudget.formatted(UInt64(SteamVaultPerformanceBudget.ioBufferBytes)))
                LabeledContent("Network response limit", value: SteamVaultPerformanceBudget.formatted(UInt64(SteamVaultPerformanceBudget.networkResponseLimitBytes)))
                LabeledContent("Depot payload limit", value: SteamVaultPerformanceBudget.formatted(UInt64(SteamVaultPerformanceBudget.manifestPayloadLimitBytes)))
                LabeledContent("Metadata input limit", value: SteamVaultPerformanceBudget.formatted(UInt64(SteamVaultPerformanceBudget.metadataInputLimitBytes)))
                LabeledContent("Decompression output limit", value: SteamVaultPerformanceBudget.formatted(UInt64(SteamVaultPerformanceBudget.decompressionOutputLimitBytes)))
                LabeledContent("ZIP export footprint limit", value: SteamVaultPerformanceBudget.formatted(SteamVaultPerformanceBudget.exportFootprintLimit))
                Text("These limits are read by Steam networking, metadata parsing, depot downloads, decompression, hashing, ZIP export, and archive verification. They are conservative working limits; iOS still controls the app's actual memory allowance.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("System Status") {
                LabeledContent("Thermal state", value: thermalDescription)
                Text("iOS may still terminate an app that exceeds its actual process memory limit. SteamVault must respond to memory and thermal pressure independently of this configured budget.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Performance")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(SteamVaultBackdrop())
        .onAppear {
            if supported {
                let value = SteamVaultPerformanceBudget.selectedBytes
                memoryBudgetBytes = Double(value)
                SteamVaultPerformanceBudget.setSelectedBytes(value)
            }
            thermalState = ProcessInfo.processInfo.thermalState
        }
    }

    private var thermalDescription: String {
        switch thermalState {
        case .nominal: return "Normal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

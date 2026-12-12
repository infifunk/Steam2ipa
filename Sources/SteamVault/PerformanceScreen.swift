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
        let denominator = Swift.max(maximumBytes, UInt64(1))
        let fraction = Double(selectedBytes) / Double(denominator)
        let boundedFraction = Swift.min(Swift.max(fraction, 0.0), 1.0)
        let baseBufferBytes = 64 * 1024
        let scalableBufferBytes = Int(192 * 1024 * boundedFraction)
        return baseBufferBytes + scalableBufferBytes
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
        let scaledLimit = selectedBytes / 64
        let minimumLimit: UInt64 = 1 * 1024 * 1024
        let maximumLimit: UInt64 = 16 * 1024 * 1024
        let boundedLimit = Swift.min(maximumLimit, Swift.max(minimumLimit, scaledLimit))
        return Int(boundedLimit)
    }

    /// Per-operation decompression output cap. Keeps hostile size fields from
    /// allocating a large output buffer in one operation.
    static var decompressionOutputLimitBytes: Int {
        let scaledLimit = selectedBytes / 8
        let minimumLimit: UInt64 = 16 * 1024 * 1024
        let maximumLimit: UInt64 = 256 * 1024 * 1024
        let boundedLimit = Swift.min(maximumLimit, Swift.max(minimumLimit, scaledLimit))
        return Int(boundedLimit)
    }

    /// Input bound for local Steam KeyValues metadata parsing.
    static var metadataInputLimitBytes: Int {
        let scaledLimit = selectedBytes / 256
        let minimumLimit: UInt64 = 1 * 1024 * 1024
        let maximumLimit: UInt64 = 4 * 1024 * 1024
        let boundedLimit = Swift.min(maximumLimit, Swift.max(minimumLimit, scaledLimit))
        return Int(boundedLimit)
    }

    /// Maximum compressed depot-manifest and content response held in memory.
    static var manifestPayloadLimitBytes: Int {
        let scaledLimit = selectedBytes / 16
        let minimumLimit: UInt64 = 8 * 1024 * 1024
        let maximumLimit: UInt64 = 64 * 1024 * 1024
        let boundedLimit = Swift.min(maximumLimit, Swift.max(minimumLimit, scaledLimit))
        return Int(boundedLimit)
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
    @ObservedObject private var telemetry = SteamVaultTelemetry.shared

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
            Section("Live Device Monitor") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    liveMetric("MEMORY", value: ByteCountFormatter.string(fromByteCount: Int64(clamping: telemetry.memoryBytes), countStyle: .memory), detail: "App physical footprint", icon: "memorychip")
                    liveMetric("CPU", value: telemetry.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "Sampling…", detail: "App process usage", icon: "cpu")
                    liveMetric("HEAT", value: telemetry.thermalLabel, detail: "iOS thermal state", icon: "thermometer.medium", tint: telemetry.thermalColor)
                    liveMetric("DOWNLOAD", value: telemetry.formattedSpeed(), detail: telemetry.transferActive ? "Live depot throughput" : "No active transfer", icon: "arrow.down.circle")
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Download throughput · 60 seconds").font(.caption.weight(.semibold))
                        Spacer()
                        Text(telemetry.formattedSpeed()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(Array(telemetry.history.enumerated()), id: \.offset) { sample in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.accentColor.opacity(0.8))
                                .frame(maxWidth: .infinity)
                                .frame(height: max(3, min(42, CGFloat(sample.element / max(telemetry.history.max() ?? 1, 1)) * 42)))
                        }
                    }
                    .frame(height: 44, alignment: .bottom)
                    .accessibilityLabel("Download throughput history")
                }
                Text("CPU and memory report SteamVault's own process. Heat is the system thermal-pressure state exposed by iOS, not a measured temperature. Download speed is calculated from actual cumulative depot bytes received.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Device Memory", systemImage: "memorychip").font(.headline)
                    HStack(alignment: .firstTextBaseline) {
                        Text(SteamVaultPerformanceBudget.formatted(physicalRAM)).font(.largeTitle.bold()).monospacedDigit()
                        Spacer()
                        Text("Physical RAM").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("Maximum SteamVault budget", systemImage: "slider.horizontal.3")
                        Spacer()
                        Text(SteamVaultPerformanceBudget.formatted(maximum)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    Text("The maximum is 50% of detected physical RAM. This is an internal working-memory target, not an iOS memory entitlement or a guarantee that iOS will allow the full amount.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }

            Section("Memory Budget") {
                if supported {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(SteamVaultPerformanceBudget.formatted(selected)).font(.title2.bold()).monospacedDigit()
                            Spacer()
                            Text("1 GB – 50% RAM").font(.caption).foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { Double(selected) },
                            set: { memoryBudgetBytes = $0; SteamVaultPerformanceBudget.setSelectedBytes(UInt64(max(0, $0))) }
                        ), in: Double(minimum)...Double(maximum), step: 268_435_456)
                        HStack {
                            Text(SteamVaultPerformanceBudget.formatted(minimum))
                            Spacer()
                            Text(SteamVaultPerformanceBudget.formatted(maximum))
                        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Use Recommended Budget") {
                            let value = SteamVaultPerformanceBudget.recommendedBytes
                            memoryBudgetBytes = Double(value)
                            SteamVaultPerformanceBudget.setSelectedBytes(value)
                        }.font(.subheadline.weight(.semibold))
                    }
                    Text("Lower budgets constrain SteamVault's buffers, caches, and concurrent operations. This can reduce resource pressure but may make downloads, verification, and ZIP operations slower.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Label("This device does not meet SteamVault's 1 GB minimum memory-budget requirement.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("A 1 GB budget cannot fit within the 50% maximum on a device with less than 2 GB physical RAM.")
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
            }
        }
        .navigationTitle("Performance").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(SteamVaultBackdrop())
        .onAppear {
            if supported {
                let value = SteamVaultPerformanceBudget.selectedBytes
                memoryBudgetBytes = Double(value)
                SteamVaultPerformanceBudget.setSelectedBytes(value)
            }
        }
    }

    private func liveMetric(_ title: String, value: String, detail: String, icon: String, tint: Color = .accentColor) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit().foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.75)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .padding(11)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

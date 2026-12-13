import SwiftUI
import Foundation

/// Shared application memory-budget policy. Subsystems should consult this
/// value before growing buffers, caches, or concurrent work.
enum Steam2ipaPerformanceBudget {
    static let preferenceKey = "steam2ipa.performance.memoryBudgetBytes"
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
        NotificationCenter.default.post(name: .steam2ipaMemoryBudgetDidChange, object: nil)
    }

    static func formatted(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}

extension Notification.Name {
    static let steam2ipaMemoryBudgetDidChange = Notification.Name("Steam2ipaMemoryBudgetDidChange")
}

struct PerformanceScreen: View {
    @AppStorage(Steam2ipaPerformanceBudget.preferenceKey) private var memoryBudgetBytes = 0.0
    @ObservedObject private var telemetry = Steam2ipaTelemetry.shared

    private var physicalRAM: UInt64 { Steam2ipaPerformanceBudget.physicalMemoryBytes }
    private var maximum: UInt64 { Steam2ipaPerformanceBudget.maximumBytes }
    private var minimum: UInt64 { Steam2ipaPerformanceBudget.minimumBytes }
    private var supported: Bool { Steam2ipaPerformanceBudget.supportsMinimumBudget }
    private var selected: UInt64 {
        guard supported else { return 0 }
        let raw = memoryBudgetBytes > 0 ? UInt64(memoryBudgetBytes) : Steam2ipaPerformanceBudget.recommendedBytes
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
                Text("CPU and memory report Steam2ipa's own process. Heat is the system thermal-pressure state exposed by iOS, not a measured temperature. Download speed is calculated from actual cumulative depot bytes received.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Device Memory", systemImage: "memorychip").font(.headline)
                    HStack(alignment: .firstTextBaseline) {
                        Text(Steam2ipaPerformanceBudget.formatted(physicalRAM)).font(.largeTitle.bold()).monospacedDigit()
                        Spacer()
                        Text("Physical RAM").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("Maximum Steam2ipa budget", systemImage: "slider.horizontal.3")
                        Spacer()
                        Text(Steam2ipaPerformanceBudget.formatted(maximum)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    Text("The maximum is 50% of detected physical RAM. This is an internal working-memory target, not an iOS memory entitlement or a guarantee that iOS will allow the full amount.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }

            Section("Memory Budget") {
                if supported {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(Steam2ipaPerformanceBudget.formatted(selected)).font(.title2.bold()).monospacedDigit()
                            Spacer()
                            Text("1 GB – 50% RAM").font(.caption).foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { Double(selected) },
                            set: { memoryBudgetBytes = $0; Steam2ipaPerformanceBudget.setSelectedBytes(UInt64(max(0, $0))) }
                        ), in: Double(minimum)...Double(maximum), step: 268_435_456)
                        HStack {
                            Text(Steam2ipaPerformanceBudget.formatted(minimum))
                            Spacer()
                            Text(Steam2ipaPerformanceBudget.formatted(maximum))
                        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Use Recommended Budget") {
                            let value = Steam2ipaPerformanceBudget.recommendedBytes
                            memoryBudgetBytes = Double(value)
                            Steam2ipaPerformanceBudget.setSelectedBytes(value)
                        }.font(.subheadline.weight(.semibold))
                    }
                    Text("Lower budgets constrain Steam2ipa's buffers, caches, and concurrent operations. This can reduce resource pressure but may make downloads, verification, and ZIP operations slower.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Label("This device does not meet Steam2ipa's 1 GB minimum memory-budget requirement.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("A 1 GB budget cannot fit within the 50% maximum on a device with less than 2 GB physical RAM.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("Active Resource Limits") {
                LabeledContent("Download operations", value: "\(Steam2ipaPerformanceBudget.downloadConcurrency) concurrent")
                LabeledContent("Verification workers", value: "\(Steam2ipaPerformanceBudget.verificationConcurrency)")
                LabeledContent("I/O working buffer", value: Steam2ipaPerformanceBudget.formatted(UInt64(Steam2ipaPerformanceBudget.ioBufferBytes)))
                LabeledContent("Network response limit", value: Steam2ipaPerformanceBudget.formatted(UInt64(Steam2ipaPerformanceBudget.networkResponseLimitBytes)))
                LabeledContent("Depot payload limit", value: Steam2ipaPerformanceBudget.formatted(UInt64(Steam2ipaPerformanceBudget.manifestPayloadLimitBytes)))
                LabeledContent("Metadata input limit", value: Steam2ipaPerformanceBudget.formatted(UInt64(Steam2ipaPerformanceBudget.metadataInputLimitBytes)))
                LabeledContent("Decompression output limit", value: Steam2ipaPerformanceBudget.formatted(UInt64(Steam2ipaPerformanceBudget.decompressionOutputLimitBytes)))
                LabeledContent("ZIP export footprint limit", value: Steam2ipaPerformanceBudget.formatted(Steam2ipaPerformanceBudget.exportFootprintLimit))
            }
        }
        .navigationTitle("Performance").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Steam2ipaBackdrop())
        .onAppear {
            if supported {
                let value = Steam2ipaPerformanceBudget.selectedBytes
                memoryBudgetBytes = Double(value)
                Steam2ipaPerformanceBudget.setSelectedBytes(value)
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

import SwiftUI

/// Compact draggable overlay backed by the same live telemetry as PerformanceScreen.
struct DebugPerformanceOverlay: View {
    let accentColor: Color
    @ObservedObject private var telemetry = SteamVaultTelemetry.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(accentColor).frame(width: 7, height: 7)
                Text("STEAMVAULT DEBUG").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(1.1).foregroundStyle(accentColor)
            }
            metric("MEMORY", value: ByteCountFormatter.string(fromByteCount: Int64(clamping: telemetry.memoryBytes), countStyle: .memory))
            metric("APP CPU", value: telemetry.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "Sampling…")
            metric("HEAT", value: telemetry.thermalLabel, color: telemetry.thermalColor)
            metric("DOWNLOAD", value: telemetry.formattedSpeed())
        }
        .padding(.horizontal, 11).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.10)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("SteamVault live performance diagnostics")
    }

    private func metric(_ name: String, value: String, color: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).font(.system(size: 10, weight: .semibold, design: .monospaced)).monospacedDigit().foregroundStyle(color ?? accentColor)
        }
    }
}

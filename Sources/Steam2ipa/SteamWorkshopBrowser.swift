import SwiftUI
import WebKit

/// An embedded, per-game view of the official Steam Community Workshop.
/// Visibility is controlled by Steam's PICS common.workshop_visible metadata.
struct SteamWorkshopBrowser: View {
    let appID: UInt32
    @State private var reloadToken = UUID()

    private var workshopURL: URL {
        URL(string: "https://steamcommunity.com/workshop/browse/?appid=\(appID)&browsesort=trend&section=readytouseitems")!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steam Workshop").font(.headline)
                    Text("Browse community content for this game")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    reloadToken = UUID()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(.thinMaterial, in: Circle())
                }
                .accessibilityLabel("Reload Workshop")
            }

            SteamWorkshopWebView(url: workshopURL, reloadToken: reloadToken)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08))
                }

            Text("Workshop items are hosted and managed by Steam. Availability and item compatibility are determined by the game's publisher.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct SteamWorkshopWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: UUID

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        context.coordinator.lastReloadToken = reloadToken
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastReloadToken != reloadToken else { return }
        context.coordinator.lastReloadToken = reloadToken
        view.load(URLRequest(url: url))
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastReloadToken: UUID?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }

            guard scheme == "https" || scheme == "http" else {
                decisionHandler(.cancel)
                return
            }

            let host = (url.host ?? "").lowercased()
            let isSteamHost = host == "steamcommunity.com"
                || host.hasSuffix(".steamcommunity.com")
                || host == "steampowered.com"
                || host.hasSuffix(".steampowered.com")

            if isSteamHost {
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .linkActivated {
                decisionHandler(.cancel)
                UIApplication.shared.open(url)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Version Identifier
private let steam2ipaDisplayVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"

private enum VaultTab: Hashable { case library, downloads, zipValidator, storage, settings }
private enum VaultTheme: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: String { rawValue }
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private enum VaultVisualTheme: String, CaseIterable, Identifiable {
    case steam = "Steam"
    case xbox = "Xbox"
    case amethyst = "PlayStation 3 · Amethyst"
    var id: String { rawValue }

    func accent(for scheme: ColorScheme) -> Color {
        switch self {
        case .steam: return scheme == .dark ? Color(red: 0.40, green: 0.75, blue: 0.96) : Color(red: 0.10, green: 0.62, blue: 1.0)
        case .xbox: return scheme == .dark ? Color(red: 0.34, green: 0.86, blue: 0.36) : Color(red: 0.08, green: 0.48, blue: 0.16)
        case .amethyst: return scheme == .dark ? Color(red: 0.78, green: 0.58, blue: 1.0) : Color(red: 0.43, green: 0.22, blue: 0.72)
        }
    }
}

struct ContentView: View {
    @StateObject private var library = SteamLibraryViewModel()
    @AppStorage("steam2ipa.appearance") private var theme = VaultTheme.system.rawValue
    @AppStorage("steam2ipa.visualTheme") private var visualTheme = VaultVisualTheme.steam.rawValue
    @AppStorage("steam2ipa.navigationStyle") private var navigationStyle = "Tabs"
    @AppStorage("steam2ipa.onboarding.completed") private var onboardingCompleted = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var tab: VaultTab = .library
    @State private var search = ""
    @FocusState private var isSearchFocused: Bool
    @State private var showCrashNotice = Steam2ipaCrashLog.hasCrashLog
    @State private var showCrashExport = false
    @State private var isNavigationTrayOpen = false
    @State private var debugOverlayPosition = CGPoint(x: 112, y: 112)
    @State private var debugOverlayGrabOffset: CGPoint?
    @AppStorage("steam2ipa.update.cachedRelease") private var cachedUpdateJSON = ""
    @AppStorage("steam2ipa.update.dismissedRelease") private var dismissedUpdateID = ""

    private var cachedUpdateRelease: Steam2ipaSourceVersion? {
        guard let data = cachedUpdateJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Steam2ipaSourceVersion.self, from: data)
    }

    private func isCachedUpdateAvailable(_ release: Steam2ipaSourceVersion) -> Bool {
        let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let lhs = release.version.split(separator: ".").compactMap { Int($0) }
        let rhs = installed.split(separator: ".").compactMap { Int($0) }
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    @AppStorage("steam2ipa.debug.overlay.enabled") private var debugOverlayEnabled = false

    private var scheme: ColorScheme? { VaultTheme(rawValue: theme)?.scheme }
    private var accentColor: Color {
        let activeScheme = VaultTheme(rawValue: theme)?.scheme ?? colorScheme
        return (VaultVisualTheme(rawValue: visualTheme) ?? .steam).accent(for: activeScheme)
    }
    private var apps: [SteamAppInfo] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return library.libraryApps }
        return library.libraryApps.filter { $0.name.localizedCaseInsensitiveContains(q) || String($0.appID).contains(q) }
    }

    var body: some View {
        Group {
            if !onboardingCompleted {
                Steam2ipaOnboardingView(
                    appearance: $theme,
                    visualTheme: $visualTheme,
                    loggingEnabled: Binding(
                        get: { SteamLog.isEnabled },
                        set: { SteamLog.setEnabled($0) }
                    ),
                    onFinish: { onboardingCompleted = true }
                )
            } else if navigationStyle == "Menu" {
                NavigationStack {
                    ZStack(alignment: .topLeading) {
                        menuPage
                        if isNavigationTrayOpen {
                            VStack(alignment: .leading, spacing: 4) {
                                trayButton("Library", icon: "square.grid.2x2.fill", tab: .library)
                                trayButton("Downloads", icon: "arrow.down.circle", tab: .downloads)
                                trayButton("ZIP Validator", icon: "checkmark.seal", tab: .zipValidator)
                                trayButton("Storage", icon: "internaldrive", tab: .storage)
                                trayButton("Settings", icon: "gearshape", tab: .settings)
                            }
                            .padding(10)
                            .frame(maxWidth: 250, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                            .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                            .padding(.leading, 12)
                            .padding(.top, 6)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .zIndex(2)
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { isNavigationTrayOpen.toggle() }
                            } label: {
                                Image(systemName: isNavigationTrayOpen ? "xmark" : "line.3.horizontal")
                                    .font(.title2.weight(.semibold))
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(isNavigationTrayOpen ? "Close navigation menu" : "Open navigation menu")
                        }
                        if tab == .library {
                            ToolbarItem(placement: .topBarTrailing) {
                                NavigationLink { AccountScreen(library: library) } label: { SteamProfileAvatar(size: 30) }
                                    .accessibilityLabel("Steam account")
                            }
                        }
                    }
                }
            } else {
                TabView(selection: $tab) {
                    NavigationStack {
                        libraryScreen
                            .navigationTitle("Discover")
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    NavigationLink { AccountScreen(library: library) } label: {
                                        SteamProfileAvatar(size: 30)
                                    }
                                    .accessibilityLabel("Steam account")
                                }
                            }
                    }
                    .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
                    .tag(VaultTab.library)

                    NavigationStack { DownloadsScreen(library: library).navigationTitle("Downloads") }
                        .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
                        .tag(VaultTab.downloads)

                    NavigationStack { ZIPValidatorScreen(library: library).navigationTitle("ZIP Validator") }
                        .tabItem { Label("ZIP Validator", systemImage: "checkmark.seal") }
                        .tag(VaultTab.zipValidator)

                    NavigationStack { InternalStorageScreen(library: library).navigationTitle("Storage") }
                        .tabItem { Label("Storage", systemImage: "internaldrive") }
                        .tag(VaultTab.storage)

                    NavigationStack { SettingsScreen(library: library, theme: $theme, visualTheme: $visualTheme, navigationStyle: $navigationStyle).navigationTitle("Settings") }
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                        .tag(VaultTab.settings)
                }
            }
        }
        .overlay {
            if onboardingCompleted && debugOverlayEnabled {
                GeometryReader { geometry in
                    DebugPerformanceOverlay(accentColor: accentColor)
                        .frame(width: 196, height: 112)
                        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    let bounds = geometry.frame(in: .global)
                                    let halfWidth: CGFloat = 98
                                    let halfHeight: CGFloat = 56

                                    // Preserve the exact point where the finger grabbed the panel.
                                    if debugOverlayGrabOffset == nil {
                                        let panelOriginX = bounds.minX + debugOverlayPosition.x - halfWidth
                                        let panelOriginY = bounds.minY + debugOverlayPosition.y - halfHeight
                                        debugOverlayGrabOffset = CGPoint(
                                            x: value.startLocation.x - panelOriginX,
                                            y: value.startLocation.y - panelOriginY
                                        )
                                    }

                                    let grab = debugOverlayGrabOffset ?? .zero
                                    let maxX = max(halfWidth, bounds.width - halfWidth)
                                    let maxY = max(halfHeight, bounds.height - halfHeight)
                                    debugOverlayPosition = CGPoint(
                                        x: min(max(value.location.x - bounds.minX - grab.x + halfWidth, halfWidth), maxX),
                                        y: min(max(value.location.y - bounds.minY - grab.y + halfHeight, halfHeight), maxY)
                                    )
                                }
                                .onEnded { _ in debugOverlayGrabOffset = nil }
                        )
                        .offset(
                            x: debugOverlayPosition.x - 98,
                            y: debugOverlayPosition.y - 46
                        )
                        .zIndex(10)
                }
            }
        }
        .overlay(alignment: .top) {
            if onboardingCompleted, let cached = cachedUpdateBanner {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.circle.fill").foregroundStyle(.white)
                    Button { tab = .settings } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Steam2ipa update available").font(.subheadline.weight(.semibold))
                            Text("Version \(cached.version) is ready to view in Settings → Updates.")
                                .font(.caption).opacity(0.9)
                        }
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 4)
                    Button { dismissedUpdateID = cached.id } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold)).padding(8)
                    }.accessibilityLabel("Dismiss update notice")
                }
                .foregroundStyle(.white)
                .padding(12)
                .background(accentColor, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .tint(accentColor)
        .preferredColorScheme(scheme)
        .task { await library.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: SteamSignIn.didChange)) { _ in
            Task { await library.refresh() }
        }
        .alert("Previous session ended unexpectedly", isPresented: $showCrashNotice) {
            Button("Export Crash Log") { showCrashExport = true }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Steam2ipa saved an SVcrash-log.txt report. Export it to share the diagnostic details. To resume an interrupted ZIP, select the same game folder in Storage and choose Export again; Steam2ipa will continue from the last verified file.")
        }
        .sheet(isPresented: $showCrashExport) {
            NavigationStack {
                VStack(spacing: 18) {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 42)).foregroundStyle(.orange)
                    Text("SVcrash-log.txt").font(.headline)
                    Text("This report is kept in Steam2ipa until another unexpected termination replaces it.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    ShareLink(item: Steam2ipaCrashLog.logURL) {
                        Label("Export Crash Log", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }.buttonStyle(.borderedProminent)
                    Spacer()
                }.padding(24).navigationTitle("Crash Report").navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private var cachedUpdateBanner: Steam2ipaSourceVersion? {
        guard !cachedUpdateJSON.isEmpty,
              let data = cachedUpdateJSON.data(using: .utf8),
              let update = try? JSONDecoder().decode(Steam2ipaSourceVersion.self, from: data),
              isCachedUpdateAvailable(update),
              dismissedUpdateID != update.id else { return nil }
        return update
    }

    private func trayButton(_ title: String, icon: String, tab destination: VaultTab) -> some View {
        Button {
            tab = destination
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { isNavigationTrayOpen = false }
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(tab == destination ? .semibold : .medium))
                .foregroundStyle(tab == destination ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(tab == destination ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var menuPage: some View {
        switch tab {
        case .library:
            libraryScreen.navigationTitle("Discover")
        case .downloads:
            DownloadsScreen(library: library).navigationTitle("Downloads")
        case .zipValidator:
            ZIPValidatorScreen(library: library).navigationTitle("ZIP Validator")
        case .storage:
            InternalStorageScreen(library: library).navigationTitle("Storage")
        case .settings:
            SettingsScreen(library: library, theme: $theme, visualTheme: $visualTheme, navigationStyle: $navigationStyle)
                .navigationTitle("Settings")
        }
    }

    private var libraryScreen: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 26) {
                if let featured = library.libraryApps.first {
                    FeaturedShelf(app: featured, library: library)
                } else {
                    WelcomeShelf(isConnected: library.accountName != nil)
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Your Games").font(.title2.bold())
                        Spacer()
                        Text("\(library.libraryApps.count) titles").font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search games or App IDs", text: $search)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($isSearchFocused)
                        if isSearchFocused {
                            Button {
                                isSearchFocused = false
                            } label: {
                                Text("Done")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Close keyboard")
                        }
                    }
                    .padding(.horizontal, 15).padding(.vertical, 12)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 16))

                    if library.activeDownloadAppID != nil || library.isDownloadPaused {
                        NavigationLink {
                            DownloadsScreen(library: library).navigationTitle("Downloads")
                        } label: {
                            ActiveDownloadBanner(library: library)
                        }
                        .buttonStyle(.plain)
                    }

                    if library.isLoading && library.libraryApps.isEmpty {
                        ProgressView("Loading your Steam library…").frame(maxWidth: .infinity).padding(32)
                    } else if let error = library.errorMessage, library.libraryApps.isEmpty {
                        ContentUnavailableView("Unable to load library", systemImage: "wifi.exclamationmark", description: Text(error))
                    } else if apps.isEmpty {
                        ContentUnavailableView(search.isEmpty ? "No games yet" : "No results", systemImage: "gamecontroller", description: Text(search.isEmpty ? "Connect your Steam account to see your games." : "Try a different title or App ID."))
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 20) {
                            ForEach(apps, id: \.appID) { app in
                                NavigationLink { GameScreen(app: app, library: library) } label: {
                                    GameTile(app: app)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if let error = library.errorMessage, !library.libraryApps.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
             .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .background(Steam2ipaBackdrop())
        .refreshable { await library.refresh() }
    }
}


private struct Steam2ipaOnboardingView: View {
    @Binding var appearance: String
    @Binding var visualTheme: String
    @Binding var loggingEnabled: Bool
    let onFinish: () -> Void

    @State private var page = 0
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        let scheme = VaultTheme(rawValue: appearance)?.scheme ?? colorScheme
        return (VaultVisualTheme(rawValue: visualTheme) ?? .steam).accent(for: scheme)
    }

    var body: some View {
        ZStack {
            Steam2ipaBackdrop()
            VStack(spacing: 0) {
                HStack {
                    Text("STEAM2IPA")
                        .font(.caption.weight(.bold))
                        .tracking(2.2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(" \(page + 1) OF 3")
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 26)
                .padding(.top, 22)

                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule()
                            .fill(index <= page ? accent : Color.primary.opacity(0.12))
                            .frame(height: 4)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 18)

                Spacer(minLength: 24)

                Group {
                    if page == 0 { welcomePage }
                    else if page == 1 { overviewPage }
                    else { preferencesPage }
                }
                .padding(.horizontal, 26)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)

                Spacer(minLength: 24)

                HStack(spacing: 12) {
                    if page > 0 {
                        Button("Back") { withAnimation(.easeInOut(duration: 0.2)) { page -= 1 } }
                            .buttonStyle(.bordered)
                    }
                    Button {
                        if page < 2 {
                            withAnimation(.easeInOut(duration: 0.25)) { page += 1 }
                        } else {
                            onFinish()
                        }
                    } label: {
                        HStack {
                            Text(page == 2 ? "Get Started" : "Next")
                            Image(systemName: page == 2 ? "checkmark" : "arrow.right")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 26)
                .frame(maxWidth: 520)
            }
        }
        .tint(accent)
        .preferredColorScheme(VaultTheme(rawValue: appearance)?.scheme)
    }

    private var welcomePage: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .frame(width: 132, height: 132)
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 62, weight: .medium))
                    .foregroundStyle(accent)
            }
            Text("Welcome to Steam2ipa")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            Text("Your Steam library, downloads, and game files — organized in one place.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var overviewPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("A quick tour")
                .font(.largeTitle.bold())
            Text("Everything you need to manage your Steam game downloads.")
                .font(.body)
                .foregroundStyle(.secondary)
            onboardingFeature("Library & Downloads", detail: "Connect Steam, browse your games and DLC, then download selected titles.", icon: "square.grid.2x2.fill")
            onboardingFeature("ZIP Validator", detail: "Compare exported ZIP files with your installed files and Steam depot records.", icon: "checkmark.seal.fill")
            onboardingFeature("Storage", detail: "Browse, manage, and export the game files stored on your device.", icon: "internaldrive.fill")
            onboardingFeature("Diagnostics", detail: "Optional local logs can help troubleshoot sign-in, downloads, and verification.", icon: "doc.text.magnifyingglass")
        }
    }

    private var preferencesPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Make it yours")
                .font(.largeTitle.bold())
            Text("Choose how Steam2ipa looks and whether it should keep diagnostic logs.")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                Label("Visual theme", systemImage: "paintpalette.fill")
                    .font(.headline)
                Picker("Visual theme", selection: $visualTheme) {
                    ForEach(VaultVisualTheme.allCases) { option in
                        Text(option.rawValue).tag(option.rawValue)
                    }
                }
                .pickerStyle(.menu)
                Picker("Appearance", selection: $appearance) {
                    ForEach(VaultTheme.allCases) { option in
                        Text(option.rawValue).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))

            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $loggingEnabled) {
                    Label("Diagnostic logging", systemImage: "doc.text.magnifyingglass")
                        .font(.headline)
                }
                Text("When enabled, Steam2ipa saves local troubleshooting logs for sign-in, downloads, exports, and app events. Passwords and authentication tokens are not logged. You can change this later in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func onboardingFeature(_ title: String, detail: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(accent)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}


struct Steam2ipaBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("steam2ipa.visualTheme") private var visualTheme = VaultVisualTheme.steam.rawValue

    private var selectedTheme: VaultVisualTheme { VaultVisualTheme(rawValue: visualTheme) ?? .steam }
    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                switch selectedTheme {
                case .steam: steamBackground(geometry: geometry)
                case .xbox: xboxBackground(geometry: geometry)
                case .amethyst: amethystBackground(geometry: geometry)
                }
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.35), value: colorScheme)
            .animation(.easeInOut(duration: 0.35), value: visualTheme)
        }
    }

    @ViewBuilder private func steamBackground(geometry: GeometryProxy) -> some View {
        ZStack {
            LinearGradient(colors: isDark
                ? [Color(red: 0.055, green: 0.063, blue: 0.082), Color(red: 0.105, green: 0.157, blue: 0.220), Color(red: 0.165, green: 0.278, blue: 0.365)]
                : [Color(red: 0.965, green: 0.976, blue: 0.988), Color(red: 0.885, green: 0.925, blue: 0.957), Color(red: 0.945, green: 0.965, blue: 0.980)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 0.40, green: 0.75, blue: 0.96).opacity(isDark ? 0.14 : 0.18))
                .frame(width: geometry.size.width * 0.95).blur(radius: isDark ? 105 : 115)
                .offset(x: geometry.size.width * 0.40, y: -geometry.size.height * 0.34)
            Circle().fill(Color(red: 0.10, green: 0.62, blue: 1.0).opacity(isDark ? 0.10 : 0.12))
                .frame(width: geometry.size.width * 0.85).blur(radius: isDark ? 110 : 120)
                .offset(x: -geometry.size.width * 0.42, y: geometry.size.height * 0.20)
        }
    }

    @ViewBuilder private func xboxBackground(geometry: GeometryProxy) -> some View {
        ZStack {
            LinearGradient(colors: isDark
                ? [Color(red: 0.015, green: 0.055, blue: 0.025), Color(red: 0.025, green: 0.13, blue: 0.055), Color(red: 0.01, green: 0.045, blue: 0.025)]
                : [Color(red: 0.94, green: 0.99, blue: 0.93), Color(red: 0.84, green: 0.96, blue: 0.84), Color(red: 0.96, green: 0.99, blue: 0.94)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.green.opacity(isDark ? 0.22 : 0.18))
                .frame(width: geometry.size.width * 0.95).blur(radius: 100)
                .offset(x: geometry.size.width * 0.42, y: -geometry.size.height * 0.30)
            Circle().fill(Color(red: 0.25, green: 0.75, blue: 0.30).opacity(isDark ? 0.13 : 0.16))
                .frame(width: geometry.size.width * 0.8).blur(radius: 105)
                .offset(x: -geometry.size.width * 0.4, y: geometry.size.height * 0.25)
        }
    }

    @ViewBuilder private func amethystBackground(geometry: GeometryProxy) -> some View {
        ZStack {
            LinearGradient(colors: isDark
                ? [Color(red: 0.035, green: 0.018, blue: 0.085), Color(red: 0.12, green: 0.045, blue: 0.23), Color(red: 0.025, green: 0.018, blue: 0.075)]
                : [Color(red: 0.96, green: 0.93, blue: 1), Color(red: 0.87, green: 0.81, blue: 0.98), Color(red: 0.95, green: 0.92, blue: 1)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.purple.opacity(isDark ? 0.25 : 0.19))
                .frame(width: geometry.size.width * 1.1).blur(radius: 105)
                .offset(x: geometry.size.width * 0.35, y: -geometry.size.height * 0.3)
            PS3WaveField(isDark: isDark)
                .frame(height: geometry.size.height * 0.48)
                .offset(y: geometry.size.height * 0.02)
                .allowsHitTesting(false)
        }
    }
}

private struct PS3WaveField: View {
    let isDark: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let width = Double(size.width)
                let height = Double(size.height)
                let bands: [(Double, Double, Double, Double)] = [
                    (0.20, 0.20, 0.18, 0.0), (0.34, 0.16, 0.13, 1.7),
                    (0.47, 0.12, 0.10, 3.2), (0.59, 0.09, 0.08, 4.4)
                ]
                for (index, band) in bands.enumerated() {
                    let baseline = height * band.0
                    let amplitude = height * band.1
                    let phase = time * (index.isMultiple(of: 2) ? 0.42 : -0.31) + band.3
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: CGFloat(baseline + sin(phase) * amplitude)))
                    for step in 1...80 {
                        let x = width * Double(step) / 80
                        let progress = x / max(width, 1)
                        let y = baseline + sin(progress * .pi * 2 * band.2 * 5 + phase) * amplitude
                            + sin(progress * .pi * 2 * 1.15 - phase * 0.55) * amplitude * 0.35
                        path.addLine(to: CGPoint(x: CGFloat(x), y: CGFloat(y)))
                    }
                    for step in stride(from: 80, through: 0, by: -1) {
                        let x = width * Double(step) / 80
                        let progress = x / max(width, 1)
                        let y = baseline + height * 0.19
                            + sin(progress * .pi * 2 * band.2 * 5 + phase - 0.65) * amplitude
                            + sin(progress * .pi * 2 * 1.15 - phase * 0.55) * amplitude * 0.35
                        path.addLine(to: CGPoint(x: CGFloat(x), y: CGFloat(y)))
                    }
                    path.closeSubpath()
                    let colors: [Color] = isDark
                        ? [Color(red: 0.76, green: 0.50, blue: 1).opacity(0.30), Color(red: 0.36, green: 0.18, blue: 0.72).opacity(0.04)]
                        : [Color(red: 0.52, green: 0.30, blue: 0.82).opacity(0.24), Color(red: 0.72, green: 0.58, blue: 0.92).opacity(0.025)]
                    context.fill(path, with: .linearGradient(Gradient(colors: colors),
                        startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: CGFloat(width), y: CGFloat(height))))
                }
            }
        }
    }
}
private struct WelcomeShelf: View {
    let isConnected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "gamecontroller.fill").font(.system(size: 34)).foregroundStyle(.blue)
            Text("Your library, beautifully organized.")
                .font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
            Text(isConnected ? "Your Steam library is ready to refresh." : "Connect your Steam account to see your games, artwork, and downloadable content.")
                .foregroundStyle(.secondary)
            NavigationLink { AccountScreen(library: nil) } label: {
                Label("Connect Steam", systemImage: "person.crop.circle.badge.plus")
                    .font(.headline).padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .glassCard()
    }
}

private struct FeaturedShelf: View {
    let app: SteamAppInfo
    let library: SteamLibraryViewModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("FEATURED FROM YOUR LIBRARY").font(.caption.weight(.bold)).tracking(1.1).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "sparkles").foregroundStyle(.blue)
            }
            NavigationLink { GameScreen(app: app, library: library) } label: {
                ZStack(alignment: .bottomLeading) {
                    SteamArtwork(appID: app.appID, kind: .hero).frame(height: 218)
                    LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(app.name).font(.title.bold()).lineLimit(2)
                        Text("Explore game details and available DLC")
                            .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    }
                    .foregroundStyle(.white).padding(18)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .buttonStyle(.plain)
            .glassCard()
        }
    }
}

private struct GameTile: View {
    let app: SteamAppInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SteamArtwork(appID: app.appID, kind: .portrait)
                .aspectRatio(0.72, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            Text(app.name.isEmpty ? "Steam App \(app.appID)" : app.name)
                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
            HStack(spacing: 5) {
                Circle().fill(app.installableOnWindows ? Color.green : Color.secondary).frame(width: 6, height: 6)
                Text(app.installableOnWindows ? "Available to download" : "No Windows depot")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GameScreen: View {
    let app: SteamAppInfo
    @ObservedObject var library: SteamLibraryViewModel
    @State private var section = "Overview"

    private var dlc: [SteamAppInfo] { library.dlc(for: app.appID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SteamArtwork(appID: app.appID, kind: .hero)
                    .frame(height: 235).clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 23))
                        Text(app.name).font(.largeTitle.bold()).foregroundStyle(.white).padding(18)
                    }
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.title2.bold())
                        Text("Steam App ID · \(app.appID)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Owned", systemImage: "checkmark.seal.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
                }
                if library.activeDownloadAppID == app.appID || (library.isDownloadPaused && library.lastDownloadAppID == app.appID) {
                    DownloadProgressCard(library: library, title: app.name)
                } else if library.isInstalled(app.appID) {
                    HStack(spacing: 10) {
                        Button(role: .destructive) { library.deleteGameFiles(appID: app.appID) } label: {
                            Label("Delete", systemImage: "trash").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(library.activeDownloadAppID != nil)
                        Button { library.verifyAndRepairGameFiles(appID: app.appID) } label: {
                            Label("Verify", systemImage: "checkmark.shield").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(library.activeDownloadAppID != nil)
                        Button { library.reinstallGame(appID: app.appID) } label: {
                            Label("Reinstall", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(library.activeDownloadAppID != nil)
                    }
                    if let message = library.verificationMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Button { library.startDownload(appID: app.appID) } label: {
                        Label("Download Game", systemImage: "arrow.down.circle.fill")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!app.installableOnWindows || library.activeDownloadAppID != nil)
                }
                NavigationLink {
                    WorkshopScreen(app: app, library: library)
                } label: {
                    Label("Steam Workshop", systemImage: "hammer")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.bordered)
                .disabled(library.activeDownloadAppID != nil || library.isArchiveVerifying)

                Picker("Details", selection: $section) {
                    Text("Overview").tag("Overview")
                    Text("DLC").tag("DLC")
                    Text("Details").tag("Details")
                }
                .pickerStyle(.segmented)
                if section == "DLC" {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Your Downloadable Content").font(.title3.bold())
                        if dlc.isEmpty {
                            ContentUnavailableView("No owned DLC found", systemImage: "shippingbox")
                        } else {
                            ForEach(dlc, id: \.appID) { item in
                                let parentDepot = app.depots.contains { $0.dlcAppID == item.appID }
                                let separate = !item.depots.isEmpty
                                HStack(spacing: 12) {
                                    SteamArtwork(appID: item.appID, kind: .capsule).frame(width: 86, height: 49)
                                        .clipShape(RoundedRectangle(cornerRadius: 9))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name.isEmpty ? "DLC \(item.appID)" : item.name).font(.subheadline.weight(.medium))
                                        Text(parentDepot ? "Included with game" : (separate ? "Separate DLC package" : "Unlock-only content"))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if parentDepot || separate {
                                        Toggle("Include", isOn: Binding(
                                            get: { library.isDLCEnabled(item.appID, for: app.appID) },
                                            set: { library.setDLCEnabled($0, dlcID: item.appID, for: app.appID) }
                                        )).labelsHidden()
                                    } else {
                                        Text("NO FILES").font(.caption2).foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).glassCard()
                            }
                        }
                    }
                } else if section == "Details" {
                    LabeledContent("Platform", value: "Windows")
                    LabeledContent("App ID", value: String(app.appID))
                    LabeledContent("Install folder", value: app.installDir.isEmpty ? "Not provided" : app.installDir)
                } else {
                    Text("About").font(.title3.bold())
                    Text("Steam2ipa downloads Windows game content that your Steam account is licensed to access. Files are saved locally on your iPhone.")
                        .foregroundStyle(.secondary)
                }
                if library.lastDownloadAppID == app.appID,
                   library.activeDownloadAppID != app.appID,
                   !library.isDownloadPaused,
                   let status = library.downloadStatus {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(18)
        }
        .background(Steam2ipaBackdrop())
        .navigationTitle(app.name).navigationBarTitleDisplayMode(.inline)
    }
}

private struct ActiveDownloadBanner: View {
    @ObservedObject var library: SteamLibraryViewModel

    private var appID: UInt32? { library.activeDownloadAppID ?? library.lastDownloadAppID }
    private var appTitle: String {
        guard let appID else { return "Game download" }
        return library.libraryApps.first(where: { $0.appID == appID })?.name ?? "App \(appID)"
    }
    private var progress: SteamDownloadProgress { library.downloadProgress ?? SteamDownloadProgress() }
    private var percent: Int { Int((progress.fraction * 100).rounded()) }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11).fill(Color.accentColor.opacity(0.14))
                    .frame(width: 42, height: 42)
                Image(systemName: library.isDownloadPaused ? "pause.fill" : "arrow.down.circle.fill")
                    .font(.title3.weight(.semibold)).foregroundStyle(library.isDownloadPaused ? .orange : Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(appTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(library.isDownloadPaused ? "PAUSED" : "\(percent)%")
                        .font(.caption2.weight(.bold)).foregroundStyle(library.isDownloadPaused ? .orange : .secondary)
                        .monospacedDigit()
                }
                ProgressView(value: progress.fraction)
                    .tint(library.isDownloadPaused ? .orange : Color.accentColor)
                Text(library.isDownloadPaused ? "Tap to resume or review download" : "Download in progress · Tap for details")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.accentColor.opacity(0.16), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(appTitle), \(library.isDownloadPaused ? "paused" : "downloading"), \(percent) percent. Open Downloads.")
    }
}

private struct DownloadsScreen: View {
    @ObservedObject var library: SteamLibraryViewModel

    private var visibleAppID: UInt32? {
        library.activeDownloadAppID ?? (library.isDownloadPaused ? library.lastDownloadAppID : nil)
    }
    private var installedApps: [SteamAppInfo] {
        library.libraryApps.filter { library.isInstalled($0.appID) }
    }

    var body: some View {
        List {
            if let id = visibleAppID,
               let app = library.libraryApps.first(where: { $0.appID == id }) {
                Section("Downloading") {
                    DownloadProgressCard(library: library, title: app.name)
                }
            }

            Section("Installed") {
                if installedApps.isEmpty {
                    if visibleAppID == nil {
                        ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle",
                            description: Text("Games you download from your Steam library will appear here."))
                    } else {
                        Text("Your installed games will appear here when the download finishes.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(installedApps, id: \.appID) { app in
                        InstalledDownloadRow(app: app, library: library)
                    }
                }
            }

            Section {
                Label("Files are saved in On My iPhone › Steam2ipa › Downloads.", systemImage: "folder")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
    }
}

private struct InstalledDownloadRow: View {
    let app: SteamAppInfo
    @ObservedObject var library: SteamLibraryViewModel
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 13) {
            SteamArtwork(appID: app.appID, kind: .capsule)
                .frame(width: 104, height: 59)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text(app.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.green)
            }

            Spacer(minLength: 4)

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Image(systemName: "trash")
                    .font(.body.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(library.activeDownloadAppID != nil)
            .accessibilityLabel("Delete \(app.name) game files")
        }
        .padding(.vertical, 5)
        .confirmationDialog("Delete \(app.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Game Files", role: .destructive) {
                _ = library.deleteGameFiles(appID: app.appID)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the downloaded game files from Steam2ipa. It does not affect your Steam account.")
        }
    }
}

private struct DownloadProgressCard: View {
    @ObservedObject var library: SteamLibraryViewModel
    let title: String

    private var progress: SteamDownloadProgress { library.downloadProgress ?? SteamDownloadProgress() }
    private var percent: Int { Int((progress.fraction * 100).rounded()) }
    private var phaseText: String {
        switch progress.phase {
        case .preparing: return "Preparing download"
        case .checking: return "Checking existing files"
        case .downloading: return "Downloading"
        case .finishing: return "Finishing installation"
        }
    }
    private func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if library.isDownloadCompleted {
                    Label("Completed", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
                } else if library.isDownloadPaused {
                    Text("Paused").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                } else if library.activeDownloadAppID != nil {
                    ProgressView().controlSize(.small)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("\(percent)%").font(.title2.bold()).monospacedDigit()
                Spacer()
                Text("\(size(progress.doneBytes)) of \(size(progress.totalBytes))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            ProgressView(value: progress.fraction)
                .tint(.blue)
            if !progress.currentFile.isEmpty && !library.isDownloadPaused && !library.isDownloadCompleted {
                Text("Current file: \(progress.currentFile)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                Text(library.isDownloadCompleted ? "Completed" : (library.isDownloadPaused ? "Paused · ready to resume" : phaseText))
                Spacer()
                if progress.bytesPerSecond > 0 && !library.isDownloadPaused {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(size(UInt64(progress.bytesPerSecond)))/s").monospacedDigit()
                        let remaining = progress.totalBytes > progress.doneBytes ? progress.totalBytes - progress.doneBytes : 0
                        let seconds = Double(remaining) / progress.bytesPerSecond
                        if seconds.isFinite && seconds > 0 {
                            Text("~\(Int(seconds).formatted()) sec left").monospacedDigit()
                        }
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let status = library.downloadStatus {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            if let failure = library.downloadFailureReport {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Download failure report", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Text(failure).font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled).lineLimit(7)
                    HStack {
                        ShareLink(item: failure) { Label("Share report", systemImage: "square.and.arrow.up") }
                        Spacer()
                        Button { library.retryFailedDownload() } label: {
                            Label("Retry failed download", systemImage: "arrow.clockwise")
                        }.disabled(library.activeDownloadAppID != nil)
                    }.font(.caption)
                }
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack(spacing: 12) {
                if library.isDownloadPaused {
                    Button { library.resumeDownload() } label: {
                        Label("Resume", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(library.activeDownloadAppID != nil)
                } else if library.activeDownloadAppID != nil {
                    Button { library.pauseDownload() } label: {
                        Label("Pause", systemImage: "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 8)
    }
}

private struct SteamProfileAvatar: View {
    let size: CGFloat
    @State private var avatarURL: URL?

    var body: some View {
        Group {
            if let avatarURL {
                AsyncImage(url: avatarURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.primary.opacity(0.10), lineWidth: 1))
        .task(id: SteamSignIn.steamID) { await loadAvatar() }
        .accessibilityLabel("Steam profile avatar")
    }

    private var fallback: some View {
        Image(systemName: "person.crop.circle.fill")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.secondary)
            .padding(size * 0.08)
            .background(.regularMaterial, in: Circle())
    }

    @MainActor
    private func loadAvatar() async {
        avatarURL = nil
        guard let steamID = SteamSignIn.steamID, steamID > 0,
              let url = URL(string: "https://steamcommunity.com/profiles/\(steamID)/") else { return }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8),
                  let imageURL = Self.profileImageURL(in: html) else {
                SteamLog.event(code: "AUTH-009", severity: .warning, message: "Steam profile avatar was not found", details: "stage=profile-html; steamIDPresent=true")
                return
            }
            avatarURL = imageURL
        } catch {
            SteamLog.event(code: "AUTH-009", severity: .warning, message: "Steam profile avatar request failed", details: "reason=\(SteamSignIn.reason(error))")
        }
    }

    /// Steam's legacy XML profile endpoint is no longer reliable. Read the
    /// public profile's Open Graph image, then fall back to its avatar img tag.
    private static func profileImageURL(in html: String) -> URL? {
        let patterns = [
            #"<meta\b[^>]*property=["']og:image["'][^>]*content=["']([^"']+)["'][^>]*>"#,
            #"<meta\b[^>]*content=["']([^"']+)["'][^>]*property=["']og:image["'][^>]*>"#,
            #"<img\b[^>]*class=["'][^"']*playerAvatar[^"']*["'][^>]*src=["']([^"']+)["'][^>]*>"#,
            #"<img\b[^>]*src=["']([^"']+)["'][^>]*class=["'][^"']*playerAvatar[^"']*["'][^>]*>"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { continue }
            let raw = String(html[range])
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#x3D;", with: "=")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), url.scheme == "https",
                  let host = url.host, host.hasSuffix("steamstatic.com") else { continue }
            return url
        }
        return nil
    }
}

private struct AccountScreen: View {
    @ObservedObject var library: SteamLibraryViewModel
    @State private var showingSignIn = false

    init(library: SteamLibraryViewModel?) {
        _library = ObservedObject(wrappedValue: library ?? SteamLibraryViewModel())
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    SteamProfileAvatar(size: 58)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(library.accountName ?? SteamSignIn.accountName ?? "Not connected").font(.headline)
                        Text(library.accountName == nil ? "Connect your Steam account" : "Steam account connected")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 7)
            }
            Section("Steam") {
                if library.accountName == nil && SteamSignIn.accountName == nil {
                    Button { showingSignIn = true } label: { Label("Sign in to Steam", systemImage: "person.crop.circle.badge.checkmark") }
                } else {
                    Button { Task { await library.refresh() } } label: { Label("Refresh library", systemImage: "arrow.clockwise") }
                    Button("Sign out", role: .destructive) { SteamSignIn.signOut(); Task { await library.refresh() } }
                }
                if library.isLoading { ProgressView("Connecting to Steam…") }
                if let error = library.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            Section {
                Text("Steam authentication is handled directly by Steam. Credentials are not stored by Steam2ipa.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
        .navigationTitle("Steam Account").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingSignIn) { SteamSignInSheet() }
    }
}

private struct SettingsScreen: View {
    @ObservedObject var library: SteamLibraryViewModel
    @Binding var theme: String
    @Binding var visualTheme: String
    @Binding var navigationStyle: String
    @AppStorage("steam2ipa.debug.overlay.enabled") private var debugOverlayEnabled = false
    @AppStorage("steam2ipa.debug.silentAudio.enabled") private var silentAudioEnabled = false
    private func softReset() {
        SteamSignIn.signOut()
        library.resetInMemoryState()
        SteamLog.setEnabled(false)
        debugOverlayEnabled = false
        silentAudioEnabled = false
        DownloadBackgroundService.shared.setSilentAudioEnabled(false)
        theme = VaultTheme.system.rawValue
        visualTheme = VaultVisualTheme.steam.rawValue
        navigationStyle = "Tabs"
        UserDefaults.standard.set(false, forKey: "steam2ipa.onboarding.completed")
    }

    var body: some View {
        List {
            Section("Account") {
                HStack(spacing: 14) {
                    SteamProfileAvatar(size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(library.accountName ?? SteamSignIn.accountName ?? "Not connected")
                            .font(.headline)
                        Text(library.accountName == nil && SteamSignIn.accountName == nil ? "Connect your Steam account" : "Steam account connected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)

                if library.accountName == nil && SteamSignIn.accountName == nil {
                    Text("No Steam account connected. Please login from the login page.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button(role: .destructive) {
                        SteamSignIn.signOut()
                        library.resetInMemoryState()
                        Task { await library.refresh() }
                    } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
                if library.isLoading { ProgressView("Connecting to Steam…") }
                if let error = library.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            Section("Appearance & Themes") {
                Picker("UI Preference", selection: $navigationStyle) {
                    Text("Old UI").tag("Tabs")
                    Text("New UI").tag("Menu")
                }
                .pickerStyle(.menu)
                Text("Choose the familiar bottom tab bar or a compact three-line menu in the top-left corner to switch between pages.")
                    .font(.footnote).foregroundStyle(.secondary)

                Picker("Appearance", selection: $theme) {
                    ForEach(VaultTheme.allCases) { option in Text(option.rawValue).tag(option.rawValue) }
                }
                .pickerStyle(.segmented)
                Text("Choose Light, Dark, or follow your iPhone's system appearance.")
                    .font(.footnote).foregroundStyle(.secondary)

                Picker("Visual Theme", selection: $visualTheme) {
                    ForEach(VaultVisualTheme.allCases) { option in Text(option.rawValue).tag(option.rawValue) }
                }
                .pickerStyle(.menu)
                Text("Choose Steam, Xbox, or the animated PlayStation 3 Amethyst style. Each theme adapts to Light, Dark, or System appearance.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Performance") {
                NavigationLink {
                    PerformanceScreen()
                } label: {
                    Label("Performance", systemImage: "gauge.with.dots.needle.67percent")
                }
                Text("Configure Steam2ipa's shared internal memory budget and review device resource information.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Debug") {
                Toggle("Enable Debug Overlay", isOn: $debugOverlayEnabled)
                Text("Shows live Steam2ipa process CPU load, physical memory footprint, and device thermal state across every screen. Updates approximately once per second.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Enable Diagnostics Log", isOn: Binding(get: { SteamLog.isEnabled }, set: { SteamLog.setEnabled($0) }))
                Text("Off by default. Records Steam login, network, download and verification events locally. Credentials and tokens are never logged.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Use Silent Audio During Downloads", isOn: Binding(
                    get: { silentAudioEnabled },
                    set: {
                        silentAudioEnabled = $0
                        DownloadBackgroundService.shared.setSilentAudioEnabled($0)
                    }
                ))
                Text("Optional compatibility mode that may help an active download continue when Steam2ipa is backgrounded. It is off by default, runs only during a download, and iOS can still interrupt it.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(role: .destructive) { softReset() } label: {
                    Label("Soft App Reset", systemImage: "arrow.counterclockwise")
                }
                Text("Signs out of Steam, turns diagnostic logging off, restores default appearance and preferences, and shows the startup onboarding again. Downloaded game files, exports, caches, and existing diagnostic logs are not deleted.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Credits") {
                LabeledContent("Steam2ipa", value: "Created by infifunk")
                Link(destination: URL(string: "https://github.com/infifunk")!) {
                    Label("github.com/infifunk", systemImage: "link")
                }
                Link(destination: URL(string: "https://github.com/infifunk/Steam2ipa")!) {
                    Label("Steam2ipa Repository", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
            Section {
                NavigationLink {
                    Steam2ipaUpdatesScreen()
                } label: {
                    LabeledContent("Version", value: steam2ipaDisplayVersion)
                }
                Text("Steam2ipa is independent and is not affiliated with Valve.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
    }
}


private struct InternalStorageScreen: View {
    @ObservedObject var library: SteamLibraryViewModel
    @State private var usedBytes: Int64 = 0
    @State private var gameBytes: Int64 = 0
    @State private var workshopBytes: Int64 = 0
    @State private var cacheBytes: Int64 = 0
    @State private var showingRemoveGames = false
    @State private var showingReset = false
    @State private var message: String?

    private var documentsURL: URL? { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first }
    private var cacheURL: URL? { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Internal Storage").font(.title2.bold())
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file))
                            .font(.headline.monospacedDigit())
                    }
                    ProgressView(value: Double(usedBytes), total: Double(max(usedBytes, 1))).tint(.blue)
                    Text("Space currently occupied by Steam2ipa's local files and caches.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }
            Section("Storage Breakdown") {
                NavigationLink {
                    GameFilesBrowserScreen(rootURL: documentsURL?.appendingPathComponent("Downloads", isDirectory: true))
                } label: {
                    HStack {
                        Label("Game Files", systemImage: "folder")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: gameBytes, countStyle: .file))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                NavigationLink {
                    GameFilesBrowserScreen(rootURL: documentsURL?.appendingPathComponent("Workshop", isDirectory: true))
                } label: {
                    HStack {
                        Label("Workshop Downloads", systemImage: "hammer")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: workshopBytes, countStyle: .file))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                LabeledContent("Cache Data", value: ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                LabeledContent("Other App Data", value: ByteCountFormatter.string(fromByteCount: max(0, usedBytes - gameBytes - cacheBytes), countStyle: .file))
            }
            Section("Logs") {
                NavigationLink { DiagnosticsLogScreen() } label: {
                    Label("View Diagnostic Logs", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(!SteamLog.isEnabled)
                Text(SteamLog.isEnabled
                     ? "Review and export separate Steam login, download, export, and app logs."
                     : "Enable diagnostic logging in Settings to view and export logs.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Cleanup") {
                Button(role: .destructive) { showingRemoveGames = true } label: {
                    Label("Remove Only Game Files", systemImage: "trash")
                }
                Text("Removes downloaded Steam game folders while keeping your Steam login, preferences, and app data.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(role: .destructive) { showingReset = true } label: {
                    Label("Reset App State", systemImage: "exclamationmark.triangle.fill")
                }
                Text("Deletes game files, caches, saved Steam credentials, and app preferences. Steam2ipa itself stays installed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refreshStorage)
        .refreshable { refreshStorage() }
        .confirmationDialog("Remove all downloaded game files?", isPresented: $showingRemoveGames, titleVisibility: .visible) {
            Button("Remove Game Files", role: .destructive) {
                library.removeAllGameFiles()
                message = "Downloaded game files removed. Your account and settings were kept."
                refreshStorage()
            }
        } message: {
            Text("This does not sign you out or reset Steam2ipa preferences.")
        }
        .confirmationDialog("Reset Steam2ipa to its initial state?", isPresented: $showingReset, titleVisibility: .visible) {
            Button("Reset App State", role: .destructive) { resetAppState() }
        } message: {
            Text("This permanently deletes downloaded files, caches, Steam login credentials, and all app preferences. The app will remain installed.")
        }
    }

    private func refreshStorage() {
        let documents = documentsURL
        let cache = cacheURL
        Task.detached(priority: .utility) {
            let games = Self.directorySize(documents?.appendingPathComponent("Downloads"))
            let workshops = Self.directorySize(documents?.appendingPathComponent("Workshop"))
            let caches = Self.directorySize(cache)
            let total = Self.directorySize(documents) + caches
            await MainActor.run {
                gameBytes = games
                workshopBytes = workshops
                cacheBytes = caches
                usedBytes = total
            }
        }
    }

    nonisolated private static func directorySize(_ url: URL?) -> Int64 {
        guard let url, let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func resetAppState() {
        guard library.activeDownloadAppID == nil else {
            message = "Pause or finish the active download before resetting app data."
            return
        }
        SteamSignIn.signOut()
        library.resetInMemoryState()
        let fm = FileManager.default
        if let documentsURL, let items = try? fm.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent != "SVcrash-log.txt" && item.lastPathComponent != "SV-session-active.marker" { try? fm.removeItem(at: item) }
        }
        if let cacheURL, let items = try? fm.contentsOfDirectory(at: cacheURL, includingPropertiesForKeys: nil) {
            for item in items { try? fm.removeItem(at: item) }
        }
        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        UserDefaults.standard.set("System", forKey: "steam2ipa.appearance")
        UserDefaults.standard.set(VaultVisualTheme.steam.rawValue, forKey: "steam2ipa.visualTheme")
        UserDefaults.standard.set("Tabs", forKey: "steam2ipa.navigationStyle")
        message = "Steam2ipa has been reset. The app remains installed."
        refreshStorage()
    }
}

private struct SteamArtwork: View {
    enum Kind { case hero, portrait, capsule }
    let appID: UInt32
    let kind: Kind

    private var url: URL? {
        let file: String
        switch kind {
        case .hero: file = "library_hero.jpg"
        case .portrait: file = "library_600x900.jpg"
        case .capsule: file = "header.jpg"
        }
        return URL(string: "https://cdn.akamai.steamstatic.com/steam/apps/\(appID)/\(file)")
    }
    private var fallback: URL? { URL(string: "https://cdn.akamai.steamstatic.com/steam/apps/\(appID)/header.jpg") }

    var body: some View {
        GeometryReader { geometry in
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .failure:
                    if kind == .capsule {
                        placeholder
                    } else {
                        AsyncImage(url: fallback) { fallbackPhase in
                            switch fallbackPhase {
                            case .success(let image): image.resizable().scaledToFill()
                            case .empty: ZStack { placeholder; ProgressView() }
                            case .failure: placeholder
                            @unknown default: placeholder
                            }
                        }
                    }
                case .empty:
                    ZStack { placeholder; ProgressView() }
                @unknown default:
                    placeholder
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [.blue.opacity(0.65), .purple.opacity(0.5), .black.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "gamecontroller.fill").font(.system(size: 32)).foregroundStyle(.white.opacity(0.8))
        }
    }
}

private struct GlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        } else {
            content.overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.2), lineWidth: 1))
        }
    }
}
private extension View { func glassCard() -> some View { modifier(GlassCardModifier()) } }

#Preview { ContentView() }


private struct GameFilesBrowserScreen: View {
    let rootURL: URL?
    @State private var refreshID = UUID()
    @State private var entries: [URL] = []
    @State private var folderSizes: [String: Int64] = [:]
    @State private var totalFileCount = 0
    @State private var totalStorageBytes: Int64 = 0
    @State private var isSelecting = false
    @State private var selectedFolder: URL?
    @State private var isExporting = false
    @State private var showingPicker = false
    @State private var archiveURL: URL?
    @State private var verificationReportURL: URL?
    @State private var sortByType = false
    @State private var exportError: String?
    @State private var exportPhase = "Preparing…"
    @State private var exportFraction = 0.0
    @State private var exportCompletedFiles = 0
    @State private var exportTotalFiles = 0
    @State private var exportCurrentFile = ""
    @State private var searchText = ""
    @State private var sortBySize = false
    @State private var showingExportHistory = false
    @State private var exportHistory: [Steam2ipaExportRecord] = []

    private var visibleEntries: [URL] {
        let filtered = entries.filter { searchText.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(searchText) }
        return filtered.sorted {
            if sortBySize {
                let a = (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? folderSizes[$0.path].map(Int.init) ?? 0
                let b = (try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? folderSizes[$1.path].map(Int.init) ?? 0
                return a > b
            }
            if sortByType {
                let a = $0.pathExtension.lowercased(), b = $1.pathExtension.lowercased()
                if a != b { return a < b }
            }
            let a = (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let b = (try? $1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if a != b { return a && !b }
            return $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    var body: some View {
        Group {
            if let rootURL {
                List {
                    Section {
                        LabeledContent("Total files", value: totalFileCount.formatted())
                        LabeledContent("Total storage", value: ByteCountFormatter.string(fromByteCount: totalStorageBytes, countStyle: .file))
                    }
                    if entries.isEmpty {
                        ContentUnavailableView("No game folders", systemImage: "folder",
                                               description: Text("Downloaded game folders will appear here."))
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(visibleEntries, id: \.standardizedFileURL.path) { entry in
                            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                            if isDirectory {
                                if isSelecting {
                                    Button {
                                        selectedFolder = entry
                                    } label: {
                                        HStack {
                                            FileBrowserEntryRow(url: entry, isDirectory: true, size: folderSizes[entry.path] ?? 0)
                                            Spacer()
                                            Image(systemName: selectedFolder == entry ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(selectedFolder == entry ? Color.accentColor : Color.secondary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    NavigationLink {
                                        FileBrowserDirectoryView(directoryURL: entry, title: entry.lastPathComponent, refreshID: refreshID)
                                    } label: {
                                        FileBrowserEntryRow(url: entry, isDirectory: true, size: folderSizes[entry.path] ?? 0)
                                    }
                                }
                            } else if !isSelecting {
                                NavigationLink {
                                    FileBrowserFileDetailScreen(fileURL: entry)
                                } label: {
                                    FileBrowserEntryRow(url: entry, isDirectory: false,
                                                        size: Int64((try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Steam2ipaBackdrop())
                .searchable(text: $searchText, prompt: "Search files and folders")
                .onAppear(perform: loadEntries)
                .onChange(of: refreshID) { _, _ in loadEntries() }
            } else {
                ContentUnavailableView("Storage unavailable", systemImage: "folder.badge.questionmark")
            }
        }
        .background(Steam2ipaBackdrop())
        .navigationTitle("Game Files")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(isSelecting ? "Cancel" : "Select") {
                    isSelecting.toggle()
                    selectedFolder = nil
                }
                .disabled(entries.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                if isSelecting {
                    Button("Export") { exportSelectedFolder() }
                        .disabled(selectedFolder == nil || isExporting)
                } else {
                    Menu {
                        Button(sortBySize ? "Sort by name" : "Sort by size") { sortBySize.toggle(); sortByType = false }
                        Button(sortByType ? "Sort by name" : "Sort by file type") { sortByType.toggle(); sortBySize = false }
                        Button("Export history") {
                            exportHistory = Steam2ipaExportHistory.load()
                            showingExportHistory = true
                        }
                        Button { refreshID = UUID() } label: { Label("Refresh files", systemImage: "arrow.clockwise") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .overlay {
            if isExporting {
                VStack(spacing: 12) {
                    Text(exportPhase).font(.headline)
                    if exportPhase == "Scanning files" {
                        ProgressView().frame(width: 230)
                    } else {
                        ProgressView(value: exportFraction)
                            .progressViewStyle(.linear).frame(width: 230)
                    }
                    Text("\(Int(exportFraction * 100))%  ·  \(exportCompletedFiles.formatted()) / \(exportTotalFiles.formatted()) files")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if !exportCurrentFile.isEmpty {
                        Text(exportCurrentFile)
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .sheet(isPresented: $showingExportHistory) {
            NavigationStack {
                List(exportHistory.reversed()) { record in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.folderName).font(.headline)
                        Text("\(record.fileCount.formatted()) files · \(ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(record.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                        Label("SHA-256 checked · CRC32 checked", systemImage: "checkmark.shield.fill")
                            .font(.caption2).foregroundStyle(.green)
                    }
                }
                .navigationTitle("Export History")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showingExportHistory = false } } }
            }
        }
        .sheet(isPresented: $showingPicker, onDismiss: {
            SteamLog.event(code: "EXPORT-003", message: "Game export document picker dismissed")
            if let archiveURL { try? FileManager.default.removeItem(at: archiveURL) }
            if let verificationReportURL { try? FileManager.default.removeItem(at: verificationReportURL) }
            archiveURL = nil
            verificationReportURL = nil
        }) {
            if let archiveURL {
                ZipExportDocumentPicker(urls: [archiveURL] + (verificationReportURL.map { [$0] } ?? []))
                    .ignoresSafeArea()
            }
        }
        .alert("Export failed", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "The selected game folder couldn't be exported.")
        }
    }

    private func loadEntries() {
        guard let rootURL else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let loaded = ((try? FileManager.default.contentsOfDirectory(at: rootURL,
                                                                  includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? [])
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let rhs = (try? $1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if lhs != rhs { return lhs && !rhs }
                return $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
            }
        entries = loaded
        Task.detached(priority: .utility) {
            var sizes: [String: Int64] = [:]
            for entry in loaded where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                sizes[entry.path] = Self.directorySizeOnDisk(entry)
            }
            var fileCount = 0
            var totalBytes: Int64 = 0
            if let enumerator = FileManager.default.enumerator(at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
                for case let fileURL as URL in enumerator {
                    let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    if values?.isDirectory != true {
                        fileCount += 1
                        totalBytes += Int64(values?.fileSize ?? 0)
                    }
                }
            }
            await MainActor.run {
                folderSizes = sizes
                totalFileCount = fileCount
                totalStorageBytes = totalBytes
            }
        }
    }

    private static func directorySizeOnDisk(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            total += Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private func directorySize(_ url: URL) -> Int64 {
        // This is used only by the background sizing task below.
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            total += Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private func countFiles(_ url: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(at: url,
            includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return 0 }
        var count = 0
        while let item = enumerator.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
                count += 1
            }
        }
        return count
    }

    private func exportSelectedFolder() {
        guard let selectedFolder else { return }
        SteamLog.event(code: "EXPORT-001", message: "Game folder export requested")
        isExporting = true
        exportPhase = "Scanning files…"
        exportFraction = 0
        exportCompletedFiles = 0
        exportTotalFiles = 0
        exportCurrentFile = ""
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(selectedFolder.lastPathComponent + ".zip")
        Steam2ipaCrashLog.beginExport(folder: selectedFolder, destination: destination,
            totalBytes: directorySize(selectedFolder), totalFiles: countFiles(selectedFolder))
        SteamLog.flush()
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Steam2ipaZip.create(from: selectedFolder, to: destination) { update in
                        Task { @MainActor in
                            exportPhase = update.phase
                            exportFraction = update.fraction
                            exportCompletedFiles = update.completedFiles
                            exportTotalFiles = update.totalFiles
                            exportCurrentFile = update.currentFile
                        }
                    }
                }.value
                Steam2ipaCrashLog.finishExport()
                let reportURL = destination.deletingPathExtension().appendingPathExtension("verification.txt")
                let reportText = (try? String(contentsOf: reportURL, encoding: .utf8)) ?? ""
                let reportLines = reportText.split(separator: "\n")
                let verifiedCount = reportLines.first(where: { $0.hasPrefix("Verified files:") })
                    .flatMap { Int($0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "") } ?? exportTotalFiles
                let sourceBytes = reportLines.first(where: { $0.hasPrefix("Source bytes:") })
                    .flatMap { Int64($0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "") } ?? 0
                Steam2ipaExportHistory.append(Steam2ipaExportRecord(folderName: selectedFolder.lastPathComponent,
                    fileCount: verifiedCount, totalBytes: sourceBytes, date: Date()))
                SteamLog.event(code: "EXPORT-002", message: "Verified ZIP ready; presenting iOS export picker")
                archiveURL = destination
                verificationReportURL = destination.deletingPathExtension().appendingPathExtension("verification.txt")
                isSelecting = false
                self.selectedFolder = nil
                showingPicker = true
            } catch {
                Steam2ipaCrashLog.finishExport()
                SteamLog.event(code: "EXPORT-099", severity: .error, message: "Game folder export failed", details: error.localizedDescription)
                exportError = error.localizedDescription
            }
            isExporting = false
        }
    }
}

private struct ZipImportDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.zip], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void
        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick; self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { onCancel(); return }
            onPick(url)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onCancel() }
    }
}

private struct ZipExportDocumentPicker: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

private struct FileBrowserDirectoryView: View {
    let directoryURL: URL
    let title: String
    let refreshID: UUID

    @State private var entries: [URL] = []
    @State private var folderSizes: [String: Int64] = [:]
    @State private var searchText = ""
    @State private var sortBySize = false
    @State private var sortByType = false

    private var visibleEntries: [URL] {
        entries.filter { searchText.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(searchText) }
            .sorted {
                if sortBySize {
                    let a = (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? folderSizes[$0.path].map(Int.init) ?? 0
                    let b = (try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? folderSizes[$1.path].map(Int.init) ?? 0
                    return a > b
                }
                if sortByType {
                    let a = $0.pathExtension.lowercased(), b = $1.pathExtension.lowercased()
                    if a != b { return a < b }
                }
                let a = (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let b = (try? $1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if a != b { return a && !b }
                return $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
            }
    }

    var body: some View {
        List {
            if visibleEntries.isEmpty {
                ContentUnavailableView("No files here", systemImage: "folder", description: Text("Downloaded game files will appear here."))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(visibleEntries, id: \.standardizedFileURL.path) { entry in
                    let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    let isDirectory = values?.isDirectory == true
                    if isDirectory {
                        NavigationLink {
                            FileBrowserDirectoryView(directoryURL: entry, title: entry.lastPathComponent, refreshID: refreshID)
                        } label: {
                            FileBrowserEntryRow(url: entry, isDirectory: true, size: folderSizes[entry.path] ?? 0)
                        }
                    } else {
                        NavigationLink {
                            FileBrowserFileDetailScreen(fileURL: entry)
                        } label: {
                            FileBrowserEntryRow(url: entry, isDirectory: false, size: Int64(values?.fileSize ?? 0))
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search this folder")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Sort by name") { sortBySize = false; sortByType = false }
                    Button("Sort by size") { sortBySize = true; sortByType = false }
                    Button("Sort by file type") { sortByType = true; sortBySize = false }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
        }
        .onAppear(perform: loadEntries)
        .onChange(of: refreshID) { _, _ in loadEntries() }
    }

    private func loadEntries() {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let loaded = ((try? FileManager.default.contentsOfDirectory(at: directoryURL,
                                                                  includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? [])
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let rhs = (try? $1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if lhs != rhs { return lhs && !rhs }
                return $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
            }
        entries = loaded
        Task.detached(priority: .utility) {
            var sizes: [String: Int64] = [:]
            for entry in loaded where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                sizes[entry.path] = Self.directorySizeOnDisk(entry)
            }
            await MainActor.run { folderSizes = sizes }
        }
    }

    private static func directorySizeOnDisk(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            total += Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}

private struct FileBrowserEntryRow: View {
    let url: URL
    let isDirectory: Bool
    let size: Int64

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isDirectory ? "folder.fill" : fileSymbol)
                .font(.title3).foregroundStyle(isDirectory ? Color.blue : Color.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(url.lastPathComponent).font(.body).lineLimit(2)
                HStack(spacing: 6) {
                    Text(isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    if !isDirectory && size >= 1_073_741_824 {
                        Text("LARGE").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.orange.opacity(0.16), in: Capsule()).foregroundStyle(.orange)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isDirectory { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.vertical, 3)
    }

    private var fileSymbol: String {
        switch url.pathExtension.lowercased() {
        case "acf", "vdf", "json", "txt", "xml", "ini", "cfg", "manifest": return "doc.text"
        case "dll", "exe", "so", "dylib": return "gearshape.2"
        case "jpg", "jpeg", "png", "webp", "bmp": return "photo"
        case "mp3", "wav", "ogg", "mp4", "mkv": return "play.rectangle"
        case "zip", "7z", "rar", "pak", "vpk": return "archivebox"
        default: return "doc"
        }
    }
}

private struct FileBrowserFileDetailScreen: View {
    let fileURL: URL
    @State private var textPreview: String?
    @State private var previewError: String?

    private var fileSize: Int64 {
        Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    var body: some View {
        List {
            Section("File") {
                LabeledContent("Name", value: fileURL.lastPathComponent)
                LabeledContent("Type", value: fileURL.pathExtension.isEmpty ? "Unknown" : fileURL.pathExtension.uppercased())
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
                LabeledContent("Location", value: fileURL.deletingLastPathComponent().lastPathComponent)
                if fileSize >= 1_073_741_824 {
                    Label("Large file · may take longer to share", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                ShareLink(item: fileURL) {
                    Label("Export This File", systemImage: "square.and.arrow.up")
                }
            }
            Section("Preview") {
                if let textPreview {
                    Text(textPreview).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                } else if let previewError {
                    Text(previewError).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Preview isn't available for this file type.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
        .navigationTitle(fileURL.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task { loadTextPreview() }
    }

    private func loadTextPreview() {
        let textExtensions: Set<String> = ["txt", "json", "xml", "acf", "vdf", "ini", "cfg", "manifest", "log", "md"]
        guard textExtensions.contains(fileURL.pathExtension.lowercased()) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= 512_000 else {
                previewError = "This file is too large to preview here."
                return
            }
            textPreview = String(data: data, encoding: .utf8) ?? "This file isn't valid UTF-8 text."
        } catch {
            previewError = "Couldn't read this file: \(error.localizedDescription)"
        }
    }
}



private struct ZIPValidatorScreen: View {
    @ObservedObject var library: SteamLibraryViewModel
    @State private var isImporting = false
    @State private var archiveName: String?
    @State private var archiveURL: URL?

    private var isBusy: Bool { library.isArchiveVerifying }
    private var percent: Int {
        guard library.archiveVerificationTotalFiles > 0 else { return 0 }
        return min(100, Int(Double(library.archiveVerificationCompletedFiles) /
            Double(library.archiveVerificationTotalFiles) * 100))
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "checkmark.seal").font(.system(size: 38)).foregroundStyle(.blue)
                    Text("Independent ZIP Verification").font(.title2.bold())
                    Text("Run either comparison independently. Local comparison checks the ZIP against files installed in Steam2ipa Storage. Steam verification checks it against official Steam depot manifests and chunks.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button { isImporting = true } label: {
                        Label("Choose Game ZIP", systemImage: "doc.badge.plus")
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || library.libraryApps.isEmpty)
                    if let archiveName {
                        Label(archiveName, systemImage: "doc.zipper")
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if library.libraryApps.isEmpty {
                        Text("Sign in to Steam and refresh your library to identify the game.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }.padding(.vertical, 8)
            }

            Section("Run a comparison") {
                Button {
                    guard let archiveURL else { return }
                    Task { await library.validateArchiveLocal(archiveURL) }
                } label: {
                    Label("Compare ZIP to Local Files", systemImage: "internaldrive")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(archiveURL == nil || isBusy)
                .foregroundStyle(isBusy ? .secondary : .primary)

                Button {
                    guard let archiveURL else { return }
                    Task { await library.validateArchiveSteam(archiveURL) }
                } label: {
                    Label("Verify ZIP Against Steam", systemImage: "checkmark.seal")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(archiveURL == nil || isBusy)
                .foregroundStyle(isBusy ? .secondary : .primary)

                if isBusy {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(library.archiveVerificationMode == "local" ? "Local comparison running" : "Steam depot verification running")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(percent)%").font(.subheadline.monospacedDigit().weight(.bold))
                        }
                        ProgressView(value: Double(percent), total: 100)
                            .tint(.accentColor)
                        if library.archiveVerificationTotalFiles > 0 {
                            Text("Files checked: \(library.archiveVerificationCompletedFiles) / \(library.archiveVerificationTotalFiles)")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Preparing verification…").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Currently checking")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(library.archiveVerificationCurrentFile.isEmpty ? "Preparing…" : library.archiveVerificationCurrentFile)
                            .font(.caption.monospaced()).textSelection(.enabled).lineLimit(3)
                    }
                    .padding(.vertical, 6)
                }
                if isBusy {
                    Text("The other verification is locked until this check finishes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if let error = library.localArchiveVerificationError {
                Section("Local Comparison Incomplete") {
                    Label("Local comparison could not complete", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let report = library.localArchiveVerificationReport {
                Section("Local File Comparison") {
                    Label(report.passed ? "PASS · Matches installed game" : "FAIL · Differences found",
                          systemImage: report.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                        .foregroundStyle(report.passed ? .green : .red)
                    LabeledContent("Game", value: report.gameName)
                    LabeledContent("Expected files", value: String(report.matched + report.missing + report.corrupted))
                    LabeledContent("Expected files", value: String(report.matched + report.missing + report.corrupted))
                    LabeledContent("Matched files", value: String(report.matched))
                    LabeledContent("Missing files", value: String(report.missing))
                    LabeledContent("Corrupted files", value: String(report.corrupted))
                    LabeledContent("Unexpected files", value: String(report.unexpected))
                }
                if !report.missingFiles.isEmpty {
                    Section("Missing From ZIP") { ForEach(report.missingFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) } }
                }
                if !report.corruptedFiles.isEmpty {
                    Section("Different From Installed") { ForEach(report.corruptedFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) } }
                }
                if !report.unexpectedFiles.isEmpty {
                    Section("Not In Installed Game") { ForEach(report.unexpectedFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) } }
                }
            }

            if let error = library.archiveVerificationError {
                Section("Steam Verification Incomplete") {
                    Label("Steam verification could not complete", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let report = library.archiveVerificationReport {
                Section("Steam Depot Comparison") {
                    Label(report.passed ? "PASS · Matches Steam records" : "FAIL · Differences found",
                          systemImage: report.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                        .foregroundStyle(report.passed ? .green : .red)
                    LabeledContent("Game", value: report.gameName)
                    LabeledContent("Steam App ID", value: String(report.appID))
                    LabeledContent("Matched files", value: String(report.matched))
                    LabeledContent("Missing files", value: String(report.missing))
                    LabeledContent("Corrupted files", value: String(report.corrupted))
                    LabeledContent("Unexpected files", value: String(report.unexpected))
                    LabeledContent("Depot manifests", value: String(report.depotRecords.count))
                }
                if !report.missingFiles.isEmpty {
                    Section("Missing From Steam") { ForEach(report.missingFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) } }
                }
                if !report.corruptedFiles.isEmpty {
                    Section("Different From Steam") { ForEach(report.corruptedFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) } }
                }
                if !report.unexpectedFiles.isEmpty {
                    Section("Not In Steam Records") { ForEach(report.unexpectedFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) } }
                }
                Section("Manifest Records") { ForEach(report.depotRecords, id: \.self) { Text($0).font(.caption.monospaced()) } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Steam2ipaBackdrop())
        .sheet(isPresented: $isImporting) {
            ZipImportDocumentPicker { url in
                isImporting = false
                archiveName = url.lastPathComponent
                archiveURL = url
                library.clearLocalArchiveVerification()
            } onCancel: {
                isImporting = false
            }
            .ignoresSafeArea()
        }
    }
}

private struct DiagnosticsLogScreen: View {
    @State private var contents = SteamLog.readLogs()
    @State private var showingClearConfirmation = false

    var body: some View {
        List {
            Section {
                Text("Diagnostics records sign-in, connectivity, downloads, and app events while logging is enabled. Passwords and authentication tokens are not written to these logs.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button { contents = SteamLog.readLogs() } label: {
                    Label("Refresh App Log", systemImage: "arrow.clockwise")
                }
            }
            Section("Export Logs") {
                exportRow("Steam Login", fileName: "SteamLogin-log.txt", icon: "person.badge.key")
                exportRow("Game Downloads", fileName: "GameDownload-log.txt", icon: "arrow.down.circle")
                exportRow("Game Exports", fileName: "GameExport-log.txt", icon: "archivebox")
                exportRow("Steam2ipa App", fileName: "Steam2ipa-log.txt", icon: "app")
            }
            Section("Steam2ipa App Log") {
                ScrollView(.vertical) {
                    Text(contents.isEmpty ? "No diagnostic entries yet." : contents)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(height: 620)
                .background(Color(uiColor: .secondarySystemBackground).opacity(0.82),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }
            Section {
                Button("Delete All Diagnostic Logs", role: .destructive) {
                    showingClearConfirmation = true
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .scrollContentBackground(.hidden).background(Steam2ipaBackdrop())
        .navigationTitle("Diagnostics").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete all diagnostic logs?", isPresented: $showingClearConfirmation, titleVisibility: .visible) {
            Button("Delete Logs", role: .destructive) {
                SteamLog.clear()
                Steam2ipaCrashLog.clearAll()
                contents = SteamLog.readLogs()
            }
        }
        .onAppear { contents = SteamLog.readLogs() }
    }

    @ViewBuilder
    private func exportRow(_ title: String, fileName: String, icon: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if let url = SteamLog.exportURL(for: fileName) {
                ShareLink(item: url) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
            } else {
                Text("Enable logging").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

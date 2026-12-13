import Foundation

/// Boundary between the SwiftUI app and a future SteamKit-backed adapter.
/// The demo implementation deliberately does not claim to authenticate or
/// retrieve ownership from Steam.
protocol SteamLibraryService {
    func loadLibrary() async throws -> [Game]
}

struct DemoSteamLibraryService: SteamLibraryService {
    func loadLibrary() async throws -> [Game] {
        Game.demoLibrary
    }
}

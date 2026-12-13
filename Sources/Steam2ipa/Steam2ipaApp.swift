import SwiftUI

@main
struct Steam2ipaApp: App {
    init() {
        Steam2ipaCrashLog.beginSession()
        SteamLog.beginAppSession()
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

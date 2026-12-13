import SwiftUI

@main
struct Steam2ipaApp: App {
    init() {
        SVCrashLog.beginSession()
        SteamLog.beginAppSession()
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

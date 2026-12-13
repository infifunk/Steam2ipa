import Foundation

struct Game: Identifiable, Hashable {
    let appID: Int
    let title: String
    let subtitle: String
    let system: String

    var id: Int { appID }

    static let demoLibrary: [Game] = [
        Game(appID: 22300, title: "Fallout 3", subtitle: "Game of the Year Edition", system: "Windows"),
        Game(appID: 377160, title: "Fallout 4", subtitle: "Standard Edition", system: "Windows")
    ]
}

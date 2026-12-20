import SwiftUI

/// Muskey on Apple TV: it plays the song that an iPhone or iPad hands over, from the Mac that has it, and the iPhone
/// stays its remote (TVHandoff).
@main
struct MuskeyTVApp: App {
    @State private var player: TVPlayer
    private let server: TVServer

    init() {
        let player = TVPlayer()
        _player = State(initialValue: player)
        server = TVServer(player: player)
        server.start()
        // The Play/Pause button on an item of the home screen's Top Shelf.
        TVShelfLinks.onPlay = { [player] link in TVShelfPlay.play(link, on: player) }
        TVShelfMock.setUp()
    }

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(player)
                .onOpenURL { TVShelfLinks.handle(url: $0) }
        }
    }
}

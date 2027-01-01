import SwiftUI

/// Muskey on Apple TV: it plays the albums of the Mac that an iPhone or iPad shared with it, and the song that an
/// iPhone or iPad hands over, from the Mac that has it, while the iPhone stays its remote (TVHandoff).
@main
struct MuskeyTVApp: App {
    @State private var player: TVPlayer
    @State private var library: TVLibrary
    @State private var macs: TVMacs
    private let server: TVServer

    init() {
        let macs = TVMacs()
        let player = TVPlayer(macs: macs)
        let library = TVLibrary(macs: macs)
        player.library = library
        _macs = State(initialValue: macs)
        _player = State(initialValue: player)
        _library = State(initialValue: library)
        server = TVServer(player: player)
        server.start()
        // The items of the home screen's Top Shelf.
        TVLibraryLinks.connect(library: library, player: player)
        TVShelfMock.setUp()
    }

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(player)
                .environment(library)
                .environment(macs)
                .environment(\.covers, library)
                .onOpenURL { TVShelfLinks.handle(url: $0) }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in player.leftScreen() }
        }
    }
}

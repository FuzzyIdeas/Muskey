import SwiftUI

/// A scratch on the record, on the vinyl cabinet or on the grid plays a random album or playlist (Scratch to shuffle in
/// Settings). The views that take one mark their place with `scratchZone()`, so rubbing the waveform, the key ring or a
/// slider never starts another album.
extension View {
    func scratchZone() -> some View { background { ScratchZone() } }
}

private struct ScratchZone: UIViewRepresentable {
    @Environment(AppModel.self) private var model
    @Environment(\.pageCovered) private var covered

    func makeUIView(context: Context) -> ScratchZoneView {
        let view = ScratchZoneView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ScratchZoneView, context: Context) {
        // The tour shows its own songs, which a scratch would replace.
        view.active = !covered && model === AppModel.shared
    }
}

final class ScratchZoneView: UIView {
    var active = false

    private static let zones = NSHashTable<ScratchZoneView>.weakObjects()
    private static let recognizers = NSMapTable<UIWindow, ScratchRecognizer>.weakToWeakObjects()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return Self.zones.remove(self) }
        Self.zones.add(self)
        guard Self.recognizers.object(forKey: window) == nil else { return }
        let scratch = ScratchRecognizer(stroke: 36)
        scratch.accepts = { [weak window] point in window.map { Self.takes(point, in: $0) } ?? false }
        scratch.onStroke = { Haptics.tick() }
        scratch.onScratch = { AppModel.shared?.playRandomAlbum() }
        window.addGestureRecognizer(scratch)
        Self.recognizers.setObject(scratch, forKey: window)
    }

    private static func takes(_ point: CGPoint, in window: UIWindow) -> Bool {
        guard let model = AppModel.shared, model.settings.scratchToShuffle,
              window.rootViewController?.presentedViewController == nil else { return false }
        return zones.allObjects.contains { $0.active && $0.window === window && $0.convert($0.bounds, to: nil).contains(point) }
    }
}

/// The song that a scratch picked.
struct RandomPick {
    let id: Int
    let song: Song
    let context: PlaybackContext
    /// The player face plays the song, once the record that showed flew off.
    let flies: Bool
}

extension AppModel {
    /// Plays a random album or playlist from its start, on the output that songs play on now. Hidden albums, recordings
    /// and albums whose songs all wait for a Mac that doesn't answer are left out, and so is the album that plays.
    /// Nothing happens while the microphone records.
    func playRandomAlbum() {
        guard studio?.state != .recording, studio?.state != .preRoll else { return }
        let current = player.song.map(library.albumID(of:))
        var random = SystemRandomNumberGenerator()
        guard let (album, first) = Self.randomAlbum(of: library.artists.flatMap(\.albums), besides: current, playable: canPlay, using: &random) else {
            return Haptics.warning()
        }
        Haptics.flip()
        // The record that shows flies off as for Next, and the player face plays the song once it is gone.
        let flies = face == .player && player.song != nil && discFace == .record
        // The two columns of an upright iPad window show the player beside the songs already.
        if SongsState.kept?.padColumns != true { face = .player }
        discFace = .record
        randomPick = RandomPick(id: (randomPick?.id ?? 0) + 1, song: first, context: .album(id: album.id), flies: flies)
        if !flies { Task { @MainActor in await player.play(first, context: .album(id: album.id)) } }
    }

    /// A random album with a song that can play, and the first such song of it.
    static func randomAlbum(of albums: [Album], besides current: String?, playable: (Song) -> Bool,
                            using random: inout some RandomNumberGenerator) -> (album: Album, first: Song)? {
        for album in albums.shuffled(using: &random) where album.id != current && !album.session {
            if let first = album.songs.first(where: playable) { return (album, first) }
        }
        return nil
    }
}

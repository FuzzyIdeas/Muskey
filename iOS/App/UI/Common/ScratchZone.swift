import SwiftUI

/// A scratch on the backdrop of Now Playing, on the vinyl cabinet or on the grid plays a random album or playlist (Scratch
/// to shuffle in Settings). The views that take one mark their place with `scratchZone()`, so rubbing the waveform or a
/// slider never starts another album.
extension View {
    func scratchZone() -> some View { background { ScratchZone() } }

    /// The backdrop around the views inside that mark themselves with `scratchHole()`. A rub that isn't quite a scratch does
    /// nothing there, where on the record it would skip a song.
    func scratchBackdrop(enabled: Bool) -> some View {
        backgroundPreferenceValue(ScratchHoles.self) { holes in
            GeometryReader { space in
                ScratchZone(enabled: enabled, holes: holes.map { hole in
                    let rect = space[hole.bounds]
                    return ScratchZoneView.Hole(rect: rect.insetBy(dx: rect.width * (1 - hole.width) / 2, dy: 0), round: hole.round)
                })
            }
        }
    }

    /// Keeps its touches on a backdrop that takes scratches: in the circle of it when `round`, or in the middle `width` of it.
    func scratchHole(round: Bool = false, width: CGFloat = 1) -> some View {
        transformAnchorPreference(key: ScratchHoles.self, value: .bounds) { $0.append(ScratchHole(bounds: $1, round: round, width: width)) }
    }
}

private struct ScratchHole {
    let bounds: Anchor<CGRect>
    let round: Bool
    let width: CGFloat
}

private struct ScratchHoles: PreferenceKey {
    static let defaultValue: [ScratchHole] = []
    static func reduce(value: inout [ScratchHole], nextValue: () -> [ScratchHole]) { value += nextValue() }
}

private struct ScratchZone: UIViewRepresentable {
    var enabled = true
    var holes: [ScratchZoneView.Hole] = []
    @Environment(AppModel.self) private var model
    @Environment(\.pageCovered) private var covered

    func makeUIView(context: Context) -> ScratchZoneView {
        let view = ScratchZoneView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ScratchZoneView, context: Context) {
        // The tour shows its own songs, which a scratch would replace.
        view.active = enabled && !covered && model === AppModel.shared
        view.holes = holes
    }
}

final class ScratchZoneView: UIView {
    /// A view on the backdrop that keeps its touches.
    struct Hole {
        let rect: CGRect
        let round: Bool

        func contains(_ point: CGPoint) -> Bool {
            guard round else { return rect.contains(point) }
            return hypot(point.x - rect.midX, point.y - rect.midY) <= rect.width / 2
        }
    }

    var active = false
    var holes: [Hole] = []

    func takes(_ point: CGPoint) -> Bool { active && bounds.contains(point) && !holes.contains { $0.contains(point) } }

    private static let zones = NSHashTable<ScratchZoneView>.weakObjects()
    private static let recognizers = NSMapTable<UIWindow, ScratchRecognizer>.weakToWeakObjects()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return Self.zones.remove(self) }
        Self.zones.add(self)
        guard Self.recognizers.object(forKey: window) == nil else { return }
        let scratch = ScratchRecognizer(ScratchCounter(stroke: 35))
        // The first stroke of a scratch also riffles the sleeves, so the preset is the one in front when the finger lands.
        var preset: String?
        scratch.accepts = { [weak window] point in
            guard let window, Self.takes(point, in: window) else { return false }
            preset = AppModel.shared.flatMap { $0.face == .songs ? $0.frontPreset : nil }
            return true
        }
        scratch.onStroke = { Haptics.tick() }
        scratch.onScratch = { AppModel.shared?.playRandomAlbum(over: preset) }
        window.addGestureRecognizer(scratch)
        Self.recognizers.setObject(scratch, forKey: window)
    }

    private static func takes(_ point: CGPoint, in window: UIWindow) -> Bool {
        guard let model = AppModel.shared, model.settings.scratchToShuffle,
              window.rootViewController?.presentedViewController == nil else { return false }
        return zones.allObjects.contains { $0.window === window && $0.takes($0.convert(point, from: nil)) }
    }
}

/// The song that a scratch picked.
struct RandomPick {
    let id: Int
    let song: Song
    let context: PlaybackContext
    /// The new queue of the preset that the scratch plays.
    var queue: [Song]?
    /// The player face plays the song, once the record that showed flew off.
    let flies: Bool
}

extension AppModel {
    /// Plays a new queue of `preset`, the one in front in the vinyl cabinet, or of the preset that plays. Without one, it plays a
    /// random album or playlist from its start, on the output that songs play on now. Hidden albums, recordings
    /// and albums whose songs all wait for a Mac that doesn't answer are left out, and so is the album that plays.
    /// Nothing happens while the microphone records.
    func playRandomAlbum(over preset: String? = nil) {
        guard studio?.state != .recording, studio?.state != .preRoll else { return }
        if let id = preset ?? playingPreset, let preset = presets[id], preset.removed != true {
            let songs = newQueue(of: preset)
            if let first = songs.first { return play(first, .preset(id: id), queue: songs) }
        }
        let current = player.song.map(library.albumID(of:))
        var random = SystemRandomNumberGenerator()
        guard let (album, first) = Self.randomAlbum(of: library.artists.flatMap(\.albums), besides: current, playable: canPlay, using: &random) else {
            return Haptics.warning()
        }
        play(first, .album(id: album.id))
    }

    /// The preset whose queue plays.
    var playingPreset: String? {
        if case let .preset(id) = player.context, player.song != nil { return id }
        return nil
    }

    private func play(_ song: Song, _ context: PlaybackContext, queue: [Song]? = nil) {
        Haptics.flip()
        // The record that shows flies off as for Next, and the player face plays the song once it is gone.
        let flies = face == .player && player.song != nil && discFace == .record
        face = .player
        discFace = .record
        let pick = RandomPick(id: (randomPick?.id ?? 0) + 1, song: song, context: context, queue: queue, flies: flies)
        randomPick = pick
        if !flies { Task { @MainActor in await play(pick) } }
    }

    func play(_ pick: RandomPick) async {
        if let queue = pick.queue { player.nextPreset(queue) }
        await player.play(pick.song, context: pick.context)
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

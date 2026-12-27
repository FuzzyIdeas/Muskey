import SwiftUI

/// A scratch on the Siri Remote's touch surface plays a random album or playlist, from the vinyl cabinet, from the grid
/// and from the record of Now Playing, as a scratch on the iPhone does. It plays a new queue of the preset in front in the
/// cabinet, or of the one that plays, instead. On the waveform and on a value of the key, the
/// tempo or the instruments, a finger that moves back and forth only changes the value.
struct TVScratch: UIViewRepresentable {
    @Environment(TVPlayer.self) private var player
    @Environment(TVLibrary.self) private var library

    func makeUIView(context: Context) -> TVScratchView {
        let view = TVScratchView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: TVScratchView, context: Context) {
        view.preset = { [library] in TVScreenShown.library ? library.frontPreset : nil }
        view.scratched = { [player, library] preset in player.playRandomAlbum(of: library, preset: preset) }
    }
}

/// Whether a finger rubs back and forth on the touch surface, from its second stroke until a moment after it lifts. The
/// focus and the front cover stay where they are meanwhile, since each stroke is also a swipe.
@MainActor @Observable
final class TVRub {
    static let shared = TVRub()
    private(set) var rubbing = false
    @ObservationIgnored private var end: Task<Void, Never>?

    func began() {
        end?.cancel()
        end = nil
        if !rubbing { rubbing = true }
    }

    /// The thumb often goes on for a few strokes once the scratch is recognized.
    func ended(after seconds: TimeInterval) {
        guard rubbing, end == nil else { return }
        end = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.rubbing = false
            self?.end = nil
        }
    }
}

final class TVScratchView: UIView {
    var scratched: (SongPreset?) -> Void = { _ in }
    /// The preset in front in the vinyl cabinet.
    var preset: () -> SongPreset? = { nil }
    /// The one that was there when the finger landed, as the first stroke of a scratch also riffles the sleeves.
    private var touched: SongPreset?
    private var scratch: ScratchRecognizer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let scratch { scratch.view?.removeGestureRecognizer(scratch) }
        scratch = nil
        guard let window else { return }
        // The touch surface is as wide and as tall as the screen in points, but the real one is a circle, so a point up
        // or down is a longer way for the thumb. A stroke is about an eighth of it, on a diagonal or straight up and
        // down, as a thumb moves on the narrow remote.
        let scratch = ScratchRecognizer(ScratchCounter(stroke: 240, slopes: 15 ... 90, rise: 16 / 9))
        scratch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        scratch.accepts = { [weak window, weak self] _ in
            guard window?.rootViewController?.presentedViewController == nil else { return false }
            self?.touched = self?.preset()
            return TVScreenShown.library || TVRemoteGestureView.onRecord
        }
        scratch.onStroke = { TVRub.shared.began() }
        scratch.onScratch = { [weak self] in
            TVRub.shared.ended(after: 1)
            self?.scratched(self?.touched)
        }
        scratch.onEnd = { TVRub.shared.ended(after: 0.3) }
        window.addGestureRecognizer(scratch)
        self.scratch = scratch
    }
}

extension TVPlayer {
    /// Plays a new queue of `preset`, or of the preset that plays. Without one, it plays a random album or playlist of the
    /// library from its start. Hidden albums, recordings and the album that plays are left out.
    func playRandomAlbum(of library: TVLibrary, preset: SongPreset?) {
        if let preset = preset ?? queuePresetID.flatMap({ library.presets.list[$0] }), preset.removed != true, play(preset) { return }
        let current = queueAlbumID ?? song.flatMap { library.album(of: $0.entry)?.id }
        let albums = Array(library.shelfAlbums) + Array(library.orderedAlbums)
        guard let album = albums.filter({ $0.id != current && !$0.session && !$0.songs.isEmpty }).randomElement() else { return }
        play(album)
    }
}

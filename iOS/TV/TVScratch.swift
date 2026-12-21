import SwiftUI

/// A scratch on the Siri Remote's touch surface plays a random album or playlist, from the vinyl cabinet, from the grid
/// and from the record of Now Playing, as a scratch on the iPhone does. On the waveform and on a value of the key, the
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
        view.scratched = { [player, library] in player.playRandomAlbum(of: library) }
    }
}

final class TVScratchView: UIView {
    var scratched: () -> Void = {}
    private var scratch: ScratchRecognizer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let scratch { scratch.view?.removeGestureRecognizer(scratch) }
        scratch = nil
        guard let window else { return }
        // The touch surface is about as wide as the screen, so a stroke is about an eighth of it.
        let scratch = ScratchRecognizer(stroke: 240)
        scratch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        scratch.accepts = { [weak window] _ in
            guard window?.rootViewController?.presentedViewController == nil else { return false }
            return TVScreenShown.library || TVRemoteGestureView.onRecord
        }
        scratch.onScratch = { [weak self] in self?.scratched() }
        window.addGestureRecognizer(scratch)
        self.scratch = scratch
    }
}

extension TVPlayer {
    /// Plays a random album or playlist of the library from its start. Hidden albums, recordings and the album that plays
    /// are left out.
    func playRandomAlbum(of library: TVLibrary) {
        let current = queueAlbumID ?? song.flatMap { library.album(of: $0.entry)?.id }
        let albums = Array(library.shelfAlbums) + Array(library.orderedAlbums)
        guard let album = albums.filter({ $0.id != current && !$0.session && !$0.songs.isEmpty }).randomElement() else { return }
        play(album)
    }
}

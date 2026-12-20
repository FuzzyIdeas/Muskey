import SwiftUI

/// The lyrics over the whole room of the disc, after a pinch out on the lyrics face: lines floating over the
/// background like the lyrics on the disc, with as many of them as fit and nothing else under them. They open on the
/// line that the disc showed, as a zoom into it (LyricsZoom). A tap on a line plays the song from a second before that
/// line, and a tap anywhere else plays or pauses. A pinch in, or the ✕ that takes the place of Songs in the top row,
/// zooms back out to the disc.
struct FullLyrics: View {
    @Environment(AppModel.self) private var model
    @Environment(\.lyricsPinch) private var pinch
    let ui: PlayerUI

    var body: some View {
        GeometryReader { space in
            let size = space.size
            let zoom = LyricsLayout.zoomPoint(in: CGRect(origin: .zero, size: size), full: true)
            LyricsContent(ui: ui, width: size.width, height: size.height, full: true)
                .contentShape(Rectangle())
                .onTapGesture { playPause(model.player) }
                // A pinch in shrinks the lyrics while the fingers move, around the line that the zoom back to the disc
                // keeps in place. The pinch itself is caught outside, where the lyrics keep their size.
                .scaleEffect(pinch, anchor: UnitPoint(x: zoom.x / max(1, size.width), y: zoom.y / max(1, size.height)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyricsFull")
        .accessibilityAction(named: "Close full screen") { ui.setLyricsFull(false) }
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onChanged { ui.pinchChanged($0.magnification) }
                .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) }
        )
    }
}

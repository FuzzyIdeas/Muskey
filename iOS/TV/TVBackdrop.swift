import MetalKit
import SwiftUI

/// The colours that move behind the record on the TV, in one of nine looks drawn by TVBackdrop.metal.
///
/// Each song gets its look from its tempo and key (TVBackdropLook), and its colours from its cover. The music moves it
/// through `TVPlayer.levels`, which the renderer reads on every frame, so the levels never redraw a SwiftUI view.
struct TVBackdrop: View {
    @Environment(TVPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The record's frame in this view's space, or nil while no record shows.
    var record: CGRect?
    /// Frosted behind the enlarged lyrics.
    var frosted = false

    var body: some View {
        let song = player.song
        let effect = Self.forced
            ?? song.map { TVBackdropLook.effect(bpm: $0.bpm, pitch: $0.key?.tonic, minor: $0.key?.minor ?? false, title: $0.title) }
            ?? TVBackdropLook.waiting
        GeometryReader { box in
            TVBackdropMetal(
                effect: effect,
                pace: TVBackdropLook.pace(bpm: song?.bpm.map { $0 * player.speed }),
                record: Self.shaderSpace(record, in: box.size),
                cover: player.cover,
                still: reduceMotion,
                frosted: frosted,
                player: player
            )
            // One view for every song: the renderer fades a new look in over the one before. A new view for each look
            // started from black with the fallback colours and no light, and the screen dimmed for a moment.
        }
    }

    /// `--mock-backdrop=<number>` shows that look whatever the song (1 to 10 without a 7), for screenshots of
    /// each one.
    static let forced: Int? = ProcessInfo.processInfo.arguments
        .first { $0.hasPrefix("--mock-backdrop=") }
        .flatMap { Int($0.dropFirst("--mock-backdrop=".count)) }

    /// The record's centre and radius in the shader's space: height 1, centred on the screen, y going up.
    static func shaderSpace(_ record: CGRect?, in size: CGSize) -> SIMD3<Float> {
        guard size.height > 0 else { return SIMD3(0, 0.06, 0.25) }
        let frame = record ?? CGRect(x: size.width / 2 - size.height * 0.23, y: size.height * 0.2, width: size.height * 0.46, height: size.height * 0.46)
        return SIMD3(
            Float((frame.midX - size.width / 2) / size.height),
            Float((size.height / 2 - frame.midY) / size.height),
            Float(min(frame.width, frame.height) / 2 / size.height)
        )
    }
}

/// Where Now Playing puts the record, for the backdrop to flow out of it and around it.
struct TVRecordFrame: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct TVBackdropMetal: UIViewRepresentable {
    let effect: Int
    let pace: Float
    let record: SIMD3<Float>
    let cover: UIImage?
    let still: Bool
    let frosted: Bool
    let player: TVPlayer

    final class Coordinator {
        var renderer: TVBackdropRenderer?
        var cover: UIImage?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        // tvOS can hand an opaque layer that fills the screen straight to the display instead of drawing it with the rest of
        // the screen. The display scales and colours it in another way, so the whole screen flickered, dimmer and coarser,
        // each time tvOS changed between the two. The view draws every pixel of the screen, says what its colours are, and
        // isn't opaque, so tvOS always draws it with the rest.
        view.autoResizeDrawable = true
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.isOpaque = false
        view.layer.isOpaque = false
        view.backgroundColor = .black
        view.preferredFramesPerSecond = 60
        if let device = view.device, let renderer = TVBackdropRenderer(device: device) {
            renderer.effect = effect
            renderer.setCover(cover)
            context.coordinator.renderer = renderer
            context.coordinator.cover = cover
            view.delegate = renderer
        }
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        renderer.effect = effect
        renderer.still = still
        renderer.frosted = frosted
        renderer.pace = pace
        renderer.record = record
        if context.coordinator.cover !== cover {
            context.coordinator.cover = cover
            renderer.setCover(cover)
        }
        let player = player
        renderer.source = {
            let l = player.levels
            return TVBackdropRenderer.Frame(levels: SIMD4(l.bass, l.mid, l.high, l.loudness), playing: player.playing)
        }
        // With Reduce Motion on, the backdrop is drawn when something changes and stays still in between.
        view.isPaused = still
        view.enableSetNeedsDisplay = still
        if still { view.setNeedsDisplay() }
    }
}

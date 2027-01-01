import MetalKit
import UIKit

/// Draws the backdrop from TVBackdrop.metal small, and scales it up to every pixel of the screen.
///
/// The levels are read once a frame from `source` rather than pushed through SwiftUI, so the music moving the
/// backdrop never invalidates a view. One renderer draws every song: a new look fades in over the one before, the
/// colours move to the new cover's, and every pixel eases toward its new colour (`backdropSmoothFragment`), so a
/// song change never starts from black and no look can flash.
@MainActor
final class TVBackdropRenderer: NSObject, MTKViewDelegate {
    /// What the renderer reads on every frame.
    struct Frame {
        var levels: SIMD4<Float>   // bass, mids, highs, loudness, 0...1
        var playing: Bool
    }

    /// The look to draw. Another look fades in over the one before for `fadeLength` seconds.
    var effect = 1 {
        didSet {
            // The first look shows at once.
            if drawn == 0 { (shown, previous) = (effect, effect) } else { fadeLook() }
        }
    }
    /// The look that shows, or that fades in.
    private var shown = 1

    /// Starts the fade to `effect`. A fade that runs ends first, since a look taken away in the middle of one would jump.
    private func fadeLook() {
        guard effect != shown, fade >= 1 else { return }
        previous = shown
        shown = effect
        fade = 0
    }
    /// With Reduce Motion on, the backdrop is drawn only when something changes, so each frame shows its colours at once.
    var still = false
    var gain: Float = 1
    /// Record centre x, y and radius in the shader's space (height 1, centred). The light moves to a new place over about
    /// a second, since the looks are drawn around it and all of them would jump with it.
    var record = SIMD3<Float>(0, 0.06, 0.25)
    private var centre: SIMD3<Float>?
    var source: () -> Frame = { Frame(levels: .zero, playing: false) }
    /// How fast the looks move: a song's tempo over 100, kept between 0.75 and 1.3.
    var pace: Float = 1
    /// Frosted behind the enlarged lyrics. The frost comes in and goes away over `frostLength` seconds, or at once with
    /// Reduce Motion.
    var frosted = false
    private var frost: Float = 0
    private static let frostLength: Float = 0.5

    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    /// Scales the eased picture up to the screen.
    private let screenPipeline: MTLRenderPipelineState
    /// Every look is blurry, so it is drawn small. The size is the one that the dots and the thin strings need, since one
    /// renderer draws every look.
    static let pictureSize = CGSize(width: 768, height: 432)
    private let device: MTLDevice
    /// The main colours of the cover that shows, which move to the new cover's as the palette does.
    private var swatches = [SIMD4<Float>](repeating: .zero, count: 6)
    private var targetSwatches = [SIMD4<Float>](repeating: .zero, count: 6)
    /// The light's colours over the cover, from its main ones.
    private var coverLight = [SIMD4<Float>](repeating: SIMD4(repeating: 1), count: 4)
    private var targetLight = [SIMD4<Float>](repeating: SIMD4(repeating: 1), count: 4)

    /// The blurred cover under the light (TVCoverBase), and the one before it, which fades out over `coverLength`
    /// seconds after a song change. A song without a cover fades to the dark base.
    private let coverStyle = TVCoverBase.shown
    private var coverNow: MTLTexture?
    private var coverBefore: MTLTexture?
    private var coverFade: Float = 1
    private var coverRequest = 0
    private static let coverLength: Float = 1.2
    /// The cover that fades in once the fade that runs ends.
    private var waiting: (picture: TVCoverBase.Picture?, ())?
    /// The cover of the song before stays this long for a song whose cover is still on its way, and fades to the dark base
    /// after it. A screen that turned dark for a second between two covers would look like a flash.
    private static let coverWait: Duration = .seconds(4)
    private let blank: MTLTexture

    private static let history = 256
    /// The seconds between two entries of the history. The shader slides the history by the share of this step that
    /// has passed, so the looks that read it at fixed places don't jump 20 times a second.
    private static let historyStep = 0.05
    private var wave = [UInt8](repeating: 0, count: history * 4)
    /// The levels for the history, which follow the music closely: the looks that draw the history spread it across
    /// the screen, so a quick change shows as a shape instead of a flash.
    private var smoothed = SIMD4<Float>(repeating: 0)
    /// The levels that the looks read for their light, slowed down to the phrases of the music.
    private var light = TVBackdropLevels()
    private var historyClock: Double = 0
    private var time: Float = 0
    private var speed: Float = 1
    private var last = CACurrentMediaTime()
    private var palette = TVBackdropPalette.fallback
    private var targetPalette = TVBackdropPalette.fallback
    private var coloured = false
    private var previous = 1
    private var fade: Float = 1
    private static let fadeLength: Float = 1.6
    /// The time constant of each of the two stages that every pixel eases through.
    private static let ease: Float = 0.12
    /// The two stages of every pixel, from the frame before and for this one: they swap after each frame.
    private var stages: [(near: MTLTexture, far: MTLTexture)] = []
    private var drawn = 0

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "backdropVertex"),
              let fragment = library.makeFunction(name: "backdropSmoothFragment"),
              let screenFragment = library.makeFunction(name: "backdropScreenFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = Self.stageFormat
        descriptor.colorAttachments[1].pixelFormat = Self.stageFormat
        let screen = MTLRenderPipelineDescriptor()
        screen.vertexFunction = vertex
        screen.fragmentFunction = screenFragment
        screen.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let screenPipeline = try? device.makeRenderPipelineState(descriptor: screen) else { return nil }
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        one.textureType = .type2DArray
        one.usage = .shaderRead
        guard let blank = device.makeTexture(descriptor: one) else { return nil }
        self.queue = queue
        self.pipeline = pipeline
        self.screenPipeline = screenPipeline
        self.device = device
        self.blank = blank
    }

    /// The colours move to the new cover's over about a second, the way the record's label changes. The first cover's
    /// colours show at once.
    func setCover(_ image: UIImage?) {
        coverRequest += 1
        guard image == nil, coloured else { return take(image) }
        let request = coverRequest
        Task { [weak self] in
            try? await Task.sleep(for: Self.coverWait)
            guard let self, request == coverRequest else { return }
            take(nil)
        }
    }

    private func take(_ image: UIImage?) {
        targetPalette = image?.cgImage.flatMap(TVBackdropPalette.init(cover:)) ?? .fallback
        let first = !coloured
        if !coloured, image != nil {
            palette = targetPalette
            coloured = true
        }
        guard coverStyle != nil else { return }
        let request = coverRequest, device = device
        guard let cover = image?.cgImage else {
            show(nil, at: once(first))
            return
        }
        Task.detached(priority: .userInitiated) {
            let picture = TVCoverBase.picture(of: cover, device: device)
            await MainActor.run { [weak self] in
                guard let self, request == self.coverRequest else { return }
                self.show(picture, at: self.once(first))
            }
        }
    }

    private func once(_ first: Bool) -> Bool { first || drawn == 0 }

    /// The new blurred cover fades in over the one that shows, or shows at once on the first song.
    private func show(_ picture: TVCoverBase.Picture?, at once: Bool) {
        if !once, !still, coverFade < 1 {
            waiting = (picture, ())
            return
        }
        waiting = nil
        let texture = picture?.texture
        if let picture {
            targetSwatches = picture.swatches
            targetLight = TVBackdropPalette.light(of: picture.swatches)
        }
        if once || still || coverNow == nil {
            swatches = targetSwatches
            coverLight = targetLight
        }
        if once || still {
            coverBefore = texture
            coverNow = texture
            coverFade = 1
            return
        }
        coverBefore = coverNow
        coverNow = texture
        coverFade = 0
    }

    private static let stageFormat = MTLPixelFormat.rgba16Float

    /// The textures of the two stages, made before the first frame.
    private func stageTextures(device: MTLDevice, size: CGSize) -> Bool {
        let width = Int(size.width), height = Int(size.height)
        if let first = stages.first, first.near.width == width, first.near.height == height { return true }
        guard width > 0, height > 0 else { return false }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.stageFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        var made: [(near: MTLTexture, far: MTLTexture)] = []
        for _ in 0 ..< 2 {
            guard let near = device.makeTexture(descriptor: descriptor), let far = device.makeTexture(descriptor: descriptor) else { return false }
            made.append((near, far))
        }
        stages = made
        drawn = 0
        return true
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(0.1, now - last))
        last = now
        let frame = source()
        advance(dt: dt, frame: frame)
        // Paused, the backdrop keeps drifting at a slower pace and at half the frame rate. Set only when it changes, since
        // the view starts its display link again each time.
        let rate = frame.playing ? 60 : 30
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }

        let size = Self.pictureSize
        guard let device = view.device, stageTextures(device: device, size: size),
              let screenPass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        let before = stages[drawn % 2], after = stages[(drawn + 1) % 2]
        let pass = MTLRenderPassDescriptor()
        for (index, texture) in [(0, after.near), (1, after.far)] {
            pass.colorAttachments[index].texture = texture
            pass.colorAttachments[index].loadAction = .dontCare
            pass.colorAttachments[index].storeAction = .store
        }
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        // The first frame and every frame with Reduce Motion show the colours as they are.
        let follow = drawn == 0 || still ? 1 : 1 - exp(-dt / Self.ease)
        // Over a cover, the light has the cover's colours. The shader draws the dark base with the palette's, and fades from
        // one to the other when only one of two songs has a cover.
        let lights = coverLight, base = palette.colours
        let look = coverStyle ?? TVCoverBase()
        var u = Uniforms(
            res: SIMD2(Float(size.width), Float(size.height)), time: time, gain: gain,
            levels: light.value,
            c0: lights[0], c1: lights[1], c2: lights[2], c3: lights[3],
            bg: palette.base, rec: SIMD4(centre ?? record, 0), effect: Int32(shown),
            phase: Float(historyClock / Self.historyStep),
            previous: Int32(previous), fade: fade, follow: follow, frost: frost,
            coverFade: coverFade, coverHas: SIMD2(coverBefore == nil ? 0 : 1, coverNow == nil ? 0 : 1),
            coverLook: SIMD4(look.blur, look.light, look.movement, look.brightness), coverTone: SIMD4(look.colour, 0, 0, 0),
            s0: swatches[0], s1: swatches[1], s2: swatches[2], s3: swatches[3], s4: swatches[4], s5: swatches[5],
            b0: base[0], b1: base[1], b2: base[2], b3: base[3]
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        // The history is copied into this frame's commands, so the next frame's update never changes it while the GPU
        // still draws this one, as it could in a texture that both share.
        encoder.setFragmentBytes(wave, length: wave.count, index: 1)
        encoder.setFragmentTexture(before.near, index: 0)
        encoder.setFragmentTexture(before.far, index: 1)
        encoder.setFragmentTexture(coverBefore ?? blank, index: 2)
        encoder.setFragmentTexture(coverNow ?? blank, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        screenPass.colorAttachments[0].loadAction = .dontCare
        guard let screen = buffer.makeRenderCommandEncoder(descriptor: screenPass) else { return }
        screen.setRenderPipelineState(screenPipeline)
        screen.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        screen.setFragmentTexture(after.far, index: 0)
        screen.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        screen.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        drawn += 1
    }

    /// Smooths the levels twice: slowly for the light of the looks (TVBackdropLevels), and with a quick rise of 0.05
    /// seconds and a fall of 0.25 for the last 12.8 seconds of them, which the looks that draw the waveform keep.
    private func advance(dt: Float, frame: Frame) {
        let blend = 1 - exp(-dt / 0.4)
        centre = still ? record : centre.map { $0 + (record - $0) * blend } ?? record
        let frostTarget: Float = frosted ? 1 : 0
        let frostStep = dt / Self.frostLength
        frost = still ? frostTarget : frost + max(-frostStep, min(frostStep, frostTarget - frost))
        fade = min(1, fade + dt / Self.fadeLength)
        fadeLook()
        coverFade = still ? 1 : min(1, coverFade + dt / Self.coverLength)
        if coverFade >= 1, let waiting { show(waiting.picture, at: false) }
        for k in 0 ..< 4 { palette.colours[k] += (targetPalette.colours[k] - palette.colours[k]) * blend }
        for k in 0 ..< 4 { coverLight[k] += (targetLight[k] - coverLight[k]) * blend }
        for k in 0 ..< 6 { swatches[k] += (targetSwatches[k] - swatches[k]) * blend }
        palette.base += (targetPalette.base - palette.base) * blend
        speed += ((frame.playing ? 1 : 0.45) - speed) * min(1, dt * 1.5)
        time += dt * speed * pace
        let rise = 1 - exp(-dt / 0.05), fall = 1 - exp(-dt / 0.25)
        func step(_ current: Float, _ target: Float) -> Float { current + (target - current) * (target > current ? rise : fall) }
        let target = frame.playing ? frame.levels : .zero
        for i in 0 ..< 4 { smoothed[i] = step(smoothed[i], target[i]) }
        light.step(toward: target, seconds: dt)

        historyClock += Double(dt)
        while historyClock >= Self.historyStep {
            historyClock -= Self.historyStep
            wave.replaceSubrange(4 ..< wave.count, with: wave[0 ..< wave.count - 4])
            let order = [smoothed.w, smoothed.x, smoothed.y, smoothed.z]
            for k in 0 ..< 4 { wave[k] = UInt8(min(1, max(0, order[k])) * 255) }
        }
    }

    /// Laid out as `BackdropUniforms` in TVBackdrop.metal.
    private struct Uniforms {
        var res: SIMD2<Float>
        var time: Float
        var gain: Float
        var levels: SIMD4<Float>
        var c0, c1, c2, c3: SIMD4<Float>
        var bg: SIMD4<Float>
        var rec: SIMD4<Float>
        var effect: Int32
        var phase: Float
        var previous: Int32
        var fade: Float
        var follow: Float
        var frost: Float
        var coverFade: Float
        var coverHas: SIMD2<Float>
        var coverLook: SIMD4<Float>
        var coverTone: SIMD4<Float>
        var s0, s1, s2, s3, s4, s5: SIMD4<Float>
        var b0, b1, b2, b3: SIMD4<Float>
    }
}

/// Which look a song gets. Slow songs get the looks that drift, fast songs the looks with quick detail, and the key
/// picks one of the three in its group. A song gets the same look every time it plays, and songs in neighbouring
/// keys of the circle of fifths get different looks.
enum TVBackdropLook {
    static let slow = [4, 5, 1]      // Liquid colour, Silk, Aurora ribbon
    static let middle = [6, 2, 3]    // Horizon, Waveform from the record, Bass, mids and highs
    static let fast = [8, 9, 10]     // Ripples, Dot field, Glow strings
    /// The look while the TV waits for a song: the calmest one.
    static let waiting = 4

    /// - Parameters:
    ///   - pitch: the key's pitch class, 0 for C up to 11 for B
    ///   - title: only used when the key or the tempo is unknown, so that the song still gets a look of its own
    static func effect(bpm: Double?, pitch: Int?, minor: Bool, title: String) -> Int {
        let hash = title.unicodeScalars.reduce(UInt32(2_166_136_261)) { ($0 ^ $1.value) &* 16_777_619 }
        guard let bpm, bpm > 0 else {
            let all = slow + middle + fast
            return all[Int(hash % UInt32(all.count))]
        }
        let group = bpm < 92 ? slow : bpm < 118 ? middle : fast
        guard let pitch else { return group[Int(hash % 3)] }
        let fifths = (pitch % 12 + 12) % 12 * 7 % 12
        return group[(fifths + (minor ? 1 : 0)) % 3]
    }

    /// How fast a look moves for a song: its tempo over 100, kept between 0.75 and 1.3.
    static func pace(bpm: Double?) -> Float {
        guard let bpm, bpm > 0 else { return 1 }
        return Float(min(1.3, max(0.75, bpm / 100)))
    }
}

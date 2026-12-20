import MetalKit
import UIKit

/// Draws one backdrop from TVBackdrop.metal into a small drawable that the screen scales up.
///
/// The levels are read once a frame from `source` rather than pushed through SwiftUI, so the music moving the
/// backdrop never invalidates a view.
@MainActor
final class TVBackdropRenderer: NSObject, MTKViewDelegate {
    /// What the renderer reads on every frame.
    struct Frame {
        var levels: SIMD4<Float>   // bass, mids, highs, loudness, 0...1
        var playing: Bool
    }

    var effect = 1
    var gain: Float = 1
    /// Record centre x, y and radius in the shader's space (height 1, centred).
    var record = SIMD3<Float>(-0.44, 0, 0.3)
    var source: () -> Frame = { Frame(levels: .zero, playing: false) }
    /// How fast the looks move: a song's tempo over 100, kept between 0.75 and 1.3.
    var pace: Float = 1

    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let waveTexture: MTLTexture

    private static let history = 256
    private var wave = [UInt8](repeating: 0, count: history * 4)
    private var smoothed = SIMD4<Float>(repeating: 0)
    private var historyClock: Double = 0
    private var time: Float = 0
    private var speed: Float = 1
    private var last = CACurrentMediaTime()
    private var palette = TVBackdropPalette.fallback
    private var targetPalette = TVBackdropPalette.fallback

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "backdropVertex"),
              let fragment = library.makeFunction(name: "backdropFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        func strip(_ width: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: 1, mipmapped: false)
            d.usage = .shaderRead
            d.storageMode = .shared
            return device.makeTexture(descriptor: d)
        }
        guard let waveTexture = strip(Self.history) else { return nil }
        self.queue = queue
        self.pipeline = pipeline
        self.waveTexture = waveTexture
    }

    /// The colours move to the new cover's over about a second, the way the record's label changes.
    func setCover(_ image: UIImage?) {
        targetPalette = image.flatMap(TVBackdropPalette.init(cover:)) ?? .fallback
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(0.1, now - last))
        last = now
        let frame = source()
        advance(dt: dt, frame: frame)
        // Paused, the backdrop keeps drifting at a slower pace and at half the frame rate.
        view.preferredFramesPerSecond = frame.playing ? 60 : 30

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let size = view.drawableSize
        var u = Uniforms(
            res: SIMD2(Float(size.width), Float(size.height)), time: time, gain: gain,
            levels: smoothed,
            c0: palette.colours[0], c1: palette.colours[1], c2: palette.colours[2], c3: palette.colours[3],
            bg: palette.base, rec: SIMD4(record, 0), effect: Int32(effect)
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(waveTexture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// Smooths the levels with a quick rise of 0.05 seconds and a fall of 0.25, and keeps
    /// the last 12.8 seconds of them for the looks that draw the waveform.
    private func advance(dt: Float, frame: Frame) {
        let blend = 1 - exp(-dt / 0.4)
        for k in 0 ..< 4 { palette.colours[k] += (targetPalette.colours[k] - palette.colours[k]) * blend }
        palette.base += (targetPalette.base - palette.base) * blend
        speed += ((frame.playing ? 1 : 0.45) - speed) * min(1, dt * 1.5)
        time += dt * speed * pace
        let rise = 1 - exp(-dt / 0.05), fall = 1 - exp(-dt / 0.25)
        func step(_ current: Float, _ target: Float) -> Float { current + (target - current) * (target > current ? rise : fall) }
        let target = frame.playing ? frame.levels : .zero
        for i in 0 ..< 4 { smoothed[i] = step(smoothed[i], target[i]) }

        historyClock += Double(dt)
        var shifted = false
        while historyClock >= 0.05 {
            historyClock -= 0.05
            wave.replaceSubrange(4 ..< wave.count, with: wave[0 ..< wave.count - 4])
            let order = [smoothed.w, smoothed.x, smoothed.y, smoothed.z]
            for k in 0 ..< 4 { wave[k] = UInt8(min(1, max(0, order[k])) * 255) }
            shifted = true
        }
        if shifted {
            waveTexture.replace(region: MTLRegionMake2D(0, 0, Self.history, 1), mipmapLevel: 0, withBytes: wave, bytesPerRow: Self.history * 4)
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
    }
}

/// The four colours of a cover and a dark base tinted by it.
struct TVBackdropPalette {
    var colours: [SIMD4<Float>]
    var base: SIMD4<Float>

    init(colours: [SIMD4<Float>], base: SIMD4<Float>) {
        self.colours = colours
        self.base = base
    }

    static let fallback = TVBackdropPalette(
        colours: [SIMD4(0.89, 0.64, 0.27, 1), SIMD4(0.82, 0.4, 0.31, 1), SIMD4(0.42, 0.56, 0.73, 1), SIMD4(0.6, 0.48, 0.77, 1)],
        base: SIMD4(0.035, 0.03, 0.03, 1)
    )

    /// Clusters the cover's colours, then keeps four that differ in hue, giving small bright clusters (lamps, a
    /// sunset) as much weight as big plain ones. The hues stay the cover's own; only saturation and lightness are
    /// brought into a range that glows on a dark screen.
    init?(cover: UIImage) {
        let n = 40
        guard let cg = cover.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        guard let context = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var pixels: [SIMD3<Float>] = []
        pixels.reserveCapacity(n * n)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            pixels.append(SIMD3(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2])) / 255)
        }
        var centres = [0.02, 0.2, 0.4, 0.55, 0.7, 0.85, 0.98].map { pixels[Int($0 * Double(pixels.count - 1))] }
        var counts = [Int](repeating: 0, count: centres.count)
        for _ in 0 ..< 10 {
            var sums = [SIMD3<Float>](repeating: .zero, count: centres.count)
            counts = [Int](repeating: 0, count: centres.count)
            for p in pixels {
                var best = 0, bestDistance = Float.infinity
                for (j, c) in centres.enumerated() {
                    let d = p - c, distance = (d * d).sum()
                    if distance < bestDistance { bestDistance = distance; best = j }
                }
                sums[best] += p
                counts[best] += 1
            }
            for j in centres.indices where counts[j] > 0 { centres[j] = sums[j] / Float(counts[j]) }
        }
        let clusters = centres.indices.filter { counts[$0] > 0 }.map { (hsl: HSL(rgb: centres[$0]), count: Float(counts[$0])) }
        guard let darkest = clusters.min(by: { $0.hsl.l < $1.hsl.l }) else { return nil }
        func score(_ c: (hsl: HSL, count: Float)) -> Float { c.count.squareRoot() * (0.2 + c.hsl.s) * (0.3 + c.hsl.l) }
        func hueDistance(_ a: Float, _ b: Float) -> Float { let d = abs(a - b); return min(d, 1 - d) }
        let ranked = clusters.sorted { score($0) > score($1) }
        var picked: [HSL] = []
        for c in ranked where picked.count < 4 && picked.allSatisfy({ hueDistance($0.h, c.hsl.h) > 0.06 || abs($0.l - c.hsl.l) > 0.25 }) {
            picked.append(c.hsl)
        }
        for c in ranked where picked.count < 4 && !picked.contains(c.hsl) { picked.append(c.hsl) }
        while picked.count < 4 { picked.append(picked.last!) }
        picked.sort { $0.h < $1.h }
        colours = picked.map { c in
            SIMD4(HSL(h: c.h, s: min(1, c.s * 1.35 + 0.12), l: min(0.66, max(0.46, c.l))).rgb, 1)
        }
        base = SIMD4(HSL(h: darkest.hsl.h, s: min(0.5, darkest.hsl.s), l: 0.04).rgb, 1)
    }
}

private struct HSL: Equatable {
    var h, s, l: Float

    init(h: Float, s: Float, l: Float) { self.h = h; self.s = s; self.l = l }

    init(rgb c: SIMD3<Float>) {
        let mx = c.max(), mn = c.min()
        l = (mx + mn) / 2
        guard mx != mn else { h = 0; s = 0; return }
        let d = mx - mn
        s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        if mx == c.x { h = (c.y - c.z) / d + (c.y < c.z ? 6 : 0) } else if mx == c.y { h = (c.z - c.x) / d + 2 } else { h = (c.x - c.y) / d + 4 }
        h /= 6
    }

    var rgb: SIMD3<Float> {
        func f(_ n: Float) -> Float {
            let k = (n + h * 12).truncatingRemainder(dividingBy: 12), a = s * min(l, 1 - l)
            return l - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return SIMD3(f(0), f(8), f(4))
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

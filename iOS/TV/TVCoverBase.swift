import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import simd

/// The cover under the backdrop's light: the song's cover blurred and dimmed into a small picture, which the shader
/// stretches over the screen (or around the record) and slowly lets drift, so Now Playing never sits on plain black.
///
/// The light of the looks is added on top of it through the same soft roll-off as on the dark base, so the cover reads
/// as the room that the light shines into and never as a second picture beside the record.
///
/// `--cover-backdrop=<letter>` picks one of the styles in `styles` for screenshots, and `--cover-backdrop=none` leaves
/// the cover out.
struct TVCoverBase: Sendable {
    /// 1 fills the screen with the whole cover; more shows a closer part of its middle.
    var zoom: CGFloat = 1
    /// The blur's radius as a share of the screen's width.
    var blur: CGFloat
    /// How bright the cover stays, from 0 (black) to 1 (as it is).
    var brightness: CGFloat
    var saturation: CGFloat = 1
    /// The cover's light and shade mapped onto the backdrop's deeper and main colours.
    var duotone = false
    /// 0 fills the screen; more draws the cover as a soft disc around the record, this many record radii wide.
    var halo: Float = 0
    /// How strong the light of the looks stays over the cover.
    var light: Float = 1
    /// How far the cover drifts and breathes, 0 for a still picture.
    var drift: Float = 1
    var motion: Motion = .waves

    /// How the shader moves the cover (`base` in TVBackdrop.metal).
    enum Motion: Float, Sendable {
        /// Slow waves bend it, and it breathes in and out.
        case waves
        /// Noise pushes it around like a liquid.
        case flow
        /// Its colours melt into soft blobs that wander over the screen.
        case blobs
        /// Blobs with soft edges rise and sink over the darker cover.
        case lava
        /// It turns slowly around the record.
        case turn
    }

    static let styles: [String: TVCoverBase] = [
        "a": TVCoverBase(blur: 0.06, brightness: 0.38),
        "b": TVCoverBase(blur: 0.025, brightness: 0.3, saturation: 0.9),
        "c": TVCoverBase(zoom: 2.2, blur: 0.08, brightness: 0.42, saturation: 1.25),
        "d": TVCoverBase(blur: 0.06, brightness: 0.2, saturation: 0.8),
        "e": TVCoverBase(blur: 0.05, brightness: 0.55, saturation: 1.1, halo: 2.8),
        "f": TVCoverBase(blur: 0.06, brightness: 0.45, duotone: true),
        "h": TVCoverBase(blur: 0.05, brightness: 0.45, saturation: 1.05, light: 0.55),
        "j": TVCoverBase(blur: 0.03, brightness: 0.42, saturation: 1.2, motion: .flow),
        "k": TVCoverBase(blur: 0.02, brightness: 0.45, saturation: 1.4, motion: .blobs),
        "l": TVCoverBase(blur: 0.02, brightness: 0.5, saturation: 1.35, motion: .lava),
        "m": TVCoverBase(blur: 0.07, brightness: 0.4, saturation: 1.1, motion: .turn),
        "n": TVCoverBase(blur: 0.02, brightness: 0.34, saturation: 1.3, light: 0.8, motion: .blobs),
    ]

    /// The style of `--cover-backdrop=<letter>`, nil for none.
    static let chosen: TVCoverBase? = {
        guard let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--cover-backdrop=") })?
            .dropFirst("--cover-backdrop=".count) else { return nil }
        return styles[String(value)]
    }()

    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any, .cacheIntermediates: false])

    /// The cover as the shader draws it: 192 × 108 for the whole screen, 128 × 128 for the disc around the record.
    func picture(of cover: CGImage, palette: TVBackdropPalette) -> CGImage? {
        let size = halo > 0 ? CGSize(width: 128, height: 128) : CGSize(width: 192, height: 108)
        var image = CIImage(cgImage: cover)
        let scale = max(size.width / image.extent.width, size.height / image.extent.height) * zoom
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = image.extent
        image = image.transformed(by: CGAffineTransform(translationX: -(extent.midX - size.width / 2), y: -(extent.midY - size.height / 2)))
        if blur > 0 {
            image = image.clampedToExtent().applyingGaussianBlur(sigma: blur * size.width)
        }
        let controls = CIFilter.colorControls()
        controls.inputImage = image
        controls.saturation = Float(saturation)
        image = controls.outputImage ?? image
        if duotone {
            let falseColour = CIFilter.falseColor()
            falseColour.inputImage = image
            falseColour.color0 = Self.colour(palette.colours[2] * 0.35)
            falseColour.color1 = Self.colour(palette.colours[0])
            image = falseColour.outputImage ?? image
        }
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.rVector = CIVector(x: brightness, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: brightness, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: brightness, w: 0)
        image = matrix.outputImage ?? image
        return Self.context.createCGImage(image, from: CGRect(origin: .zero, size: size))
    }

    private static func colour(_ c: SIMD4<Float>) -> CIColor {
        CIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
    }
}

import SwiftUI

extension Color {
    /// A colour in OKLCH, which keeps the same lightness across hues, so one lightness works for every tint.
    /// It is drawn in Display P3, so a vivid red isn't clipped to the sRGB gamut.
    static func oklch(_ lightness: Double, _ chroma: Double, _ hue: Double, opacity: Double = 1) -> Color {
        let a = chroma * cos(hue * .pi / 180), b = chroma * sin(hue * .pi / 180)
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        // Linear sRGB, then linear Display P3.
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        func encode(_ value: Double) -> Double {
            let v = min(1, max(0, value))
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return Color(
            .displayP3,
            red: encode(0.8224621 * r + 0.1775380 * g),
            green: encode(0.0331941 * r + 0.9668058 * g),
            blue: encode(0.0170827 * r + 0.0723974 * g + 0.9105199 * bl),
            opacity: opacity
        )
    }
}

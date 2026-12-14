import SwiftUI

/// Text and icon colours: warm near-black ink in light mode, warm near-white in dark mode.
struct Palette {
    let ink: Color
    let muted: Color
    let accent: Color

    static func of(_ scheme: ColorScheme) -> Palette {
        scheme == .dark
            ? Palette(
                ink: Color(red: 1.0, green: 0.97, blue: 0.96),
                muted: Color(red: 0.91, green: 0.85, blue: 0.86),
                accent: Color(red: 0.96, green: 0.85, blue: 0.89)
            )
            : Palette(
                ink: Color(red: 0.13, green: 0.08, blue: 0.10),
                muted: Color(red: 0.29, green: 0.20, blue: 0.24),
                accent: Color(red: 0.33, green: 0.19, blue: 0.26)
            )
    }
}

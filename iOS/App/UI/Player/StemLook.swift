import SwiftUI
import UIKit

extension Stem {
    /// The instrument's orb in OKLCH (lightness, chroma, hue) in dark and light mode. The web remote (`Web/remote.js`)
    /// and the Mac HUD (`Sources/StemsView.swift`) use the same values.
    var tone: (dark: (l: Double, c: Double, h: Double), light: (l: Double, c: Double, h: Double)) {
        switch self {
        case .bass: ((0.515, 0.217, 42.7), (0.865, 0.1996, 42.7))
        case .drums: ((0.61, 0.126, 36), (0.96, 0.1159, 36))
        case .guitar: ((0.49, 0.136, 119.2), (0.84, 0.1251, 119.2))
        case .piano: ((0.415, 0.15, 275.2), (0.765, 0.138, 275.2))
        case .vocals: ((0.68, 0.193, 7.5), (1, 0.1776, 7.5))
        case .winds: ((0.53, 0.152, 95.2), (0.88, 0.1398, 95.2))
        case .other: ((0.56, 0.043, 7.5), (0.91, 0.0396, 7.5))
        // The finer stems of the Mac's accurate separation, with hues between the ones above, close to the stem they split.
        case .acousticGuitar: ((0.52, 0.12, 140), (0.87, 0.11, 140))
        case .electricGuitar: ((0.49, 0.136, 119.2), (0.84, 0.1251, 119.2))
        case .keys: ((0.45, 0.13, 300), (0.8, 0.12, 300))
        case .strings: ((0.52, 0.11, 65), (0.87, 0.1, 65))
        case .mallets: ((0.55, 0.1, 205), (0.9, 0.09, 205))
        case .sitar: ((0.52, 0.11, 165), (0.87, 0.1, 165))
        case .effects: ((0.5, 0.1, 245), (0.85, 0.09, 245))
        }
    }

    /// The hue of the instrument, for its orb, its ring and its lane in the waveform.
    var hue: Double { tone.dark.h }

    /// The volume ring: at 100% the palette's ring (lightness 0.67, chroma 0.1), towards a dim grey at 0% (0.45, 0.05)
    /// and towards white with no chroma at 150%, in a straight line between those. Light mode mirrors the lightness, so
    /// a louder ring gets darker on the light background, up to near black at 150%.
    func ring(volume: Double, dark: Bool) -> UIColor {
        let v = min(1.5, max(0, volume))
        let lightness = v <= 1 ? 0.45 + 0.22 * v : 0.67 + 0.33 * (v - 1) / 0.5
        let chroma = v <= 1 ? 0.05 + 0.05 * v : 0.1 * (1 - (v - 1) / 0.5)
        return Theme.oklch(dark ? lightness : 1.12 - lightness, chroma, hue)
    }

    var symbol: String {
        switch self {
        case .bass: "hifispeaker.fill"
        case .drums: "metronome.fill"
        case .guitar: "guitars.fill"
        case .piano: "pianokeys"
        case .vocals: "music.mic"
        case .winds: "wind"
        case .other: "music.quarternote.3"
        case .acousticGuitar: "guitars"
        case .electricGuitar: "guitars.fill"
        case .keys: "pianokeys.inverse"
        case .strings: "tuningfork"
        case .mallets: "bell.fill"
        case .sitar: "music.note"
        case .effects: "sparkles"
        }
    }
}

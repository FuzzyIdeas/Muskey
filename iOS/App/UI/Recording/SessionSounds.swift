import SwiftUI

// The everyday sounds that the classifier heard in a long recording, such as a dog or a doorbell, as small glyphs above
// the bars of the session view while Sound marks is on (RecordingAnalysis.Sound).

extension RecordingAnalysis.Sound {
    /// The sound's name, as VoiceOver reads it.
    var name: String {
        switch sound {
        case "dog": "Dog"
        case "cat": "Cat"
        case "bird": "Bird"
        case "applause": "Applause"
        case "door": "Door"
        case "doorbell": "Doorbell"
        case "phone": "Phone"
        case "alarm": "Alarm"
        case "baby": "Baby"
        case "cough": "Cough"
        case "sneeze": "Sneeze"
        case "siren": "Siren"
        case "car_horn": "Car horn"
        case "glass": "Glass breaking"
        case "thunder": "Thunder"
        case "keys": "Keys"
        case "microwave": "Microwave"
        default: sound.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    var symbol: String {
        switch sound {
        case "dog": "pawprint"
        case "cat": "cat"
        case "bird": "bird"
        case "applause": "hands.clap"
        case "door": "door.left.hand.closed"
        case "doorbell": "bell"
        case "phone": "phone"
        case "alarm": "alarm"
        case "baby": "stroller"
        case "cough": "lungs"
        case "sneeze": "allergens"
        case "siren": "light.beacon.max"
        case "car_horn": "car"
        case "glass": "wineglass"
        case "thunder": "cloud.bolt"
        case "keys": "key"
        case "microwave": "microwave"
        default: "waveform"
        }
    }
}

/// A sound's glyph above the bars: as faint as the instrument marks, so that the track names and the times on the
/// lines stay the first thing read. It only shows where the sound was; a tap goes to the part under it.
struct SessionSoundMark: View {
    let sound: RecordingAnalysis.Sound

    /// Half the mark's width, for the marks around it.
    static let half: CGFloat = 8

    var body: some View {
        Image(systemName: sound.symbol)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Theme.muted.opacity(0.5))
            .frame(width: Self.half * 2, height: 16)
            .background(Theme.muted.opacity(0.08), in: .capsule)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("\(sound.name), \(timeText(sound.start))")
    }
}

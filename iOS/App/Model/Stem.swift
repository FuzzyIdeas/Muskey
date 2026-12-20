import Foundation

/// The instruments of Muskey's stems, with the raw values of the Mac's `Stem`: the seven of the live separation, in the
/// order of the Mac's stems cache planes, then the finer stems that only the Mac's accurate separation gives.
enum Stem: Int, CaseIterable, Codable, Sendable, Identifiable {
    case bass = 0, drums, other, vocals, guitar, piano, winds
    case acousticGuitar, electricGuitar, keys, strings, mallets, sitar, effects

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .bass: "Bass"
        case .drums: "Drums"
        case .other: "Other"
        case .vocals: "Vocals"
        case .guitar: "Guitar"
        case .piano: "Piano"
        case .winds: "Winds"
        case .acousticGuitar: "Acoustic guitar"
        case .electricGuitar: "Electric guitar"
        case .keys: "Keys"
        case .strings: "Strings"
        case .mallets: "Mallets"
        case .sitar: "Sitar"
        case .effects: "Effects"
        }
    }

    /// The name under the instrument's circle, where the guitar's symbol already says which instrument it is.
    var short: String {
        switch self {
        case .acousticGuitar: "Acoustic"
        case .electricGuitar: "Electric"
        default: name
        }
    }

    /// The stems of the live separation, which the iPhone separates and which every stems file of version 1 holds,
    /// in the order of the file's planes.
    static let live: [Stem] = [.bass, .drums, .other, .vocals, .guitar, .piano, .winds]

    /// The stems of the Mac's accurate separation. Other is what its model leaves out of the song.
    static let accurate: [Stem] = [.vocals, .drums, .bass, .piano, .acousticGuitar, .electricGuitar, .keys, .strings, .winds, .mallets,
                                   .sitar, .effects, .other]

    /// The live stem that a finer stem of the accurate separation is part of.
    var parent: Stem {
        switch self {
        case .acousticGuitar, .electricGuitar: .guitar
        case .keys, .strings, .mallets, .sitar, .effects: .other
        default: self
        }
    }

    /// The finer stems of the accurate separation whose sound adds up to this live stem.
    var parts: [Stem] {
        switch self {
        case .guitar: [.acousticGuitar, .electricGuitar]
        case .other: [.keys, .strings, .mallets, .sitar, .effects, .other]
        default: [self]
        }
    }

    /// Order of the instruments row on screen, as in the web remote.
    static let displayOrder: [Stem] = [.bass, .drums, .guitar, .piano, .vocals, .winds, .other]

    /// Order of the accurate stems on screen: each finer stem in the place of the live stem that it splits, with Other
    /// last.
    static let accurateDisplayOrder: [Stem] = [.bass, .drums, .acousticGuitar, .electricGuitar, .piano, .vocals, .winds, .keys, .strings,
                                               .mallets, .sitar, .effects, .other]
}

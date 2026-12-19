import Foundation
import UIKit

/// The custom buttons of CarPlay's Now Playing, in screen order.
enum CarPlayAction: CaseIterable {
    case keyDown, keyUp, vocals, shuffle, repeatSong, fromTheStart

    /// The buttons that Now Playing shows: five at most, which is all that CarPlay shows. The build with Vocals leaves out
    /// From the start, since the Previous button also starts the song again after its first 3 seconds.
    #if APPSTORE
        static let shown: [CarPlayAction] = [.keyDown, .keyUp, .shuffle, .repeatSong, .fromTheStart]
    #else
        static let shown: [CarPlayAction] = [.keyDown, .keyUp, .vocals, .shuffle, .repeatSong]
    #endif

    /// Accessibility label, from the copy draft.
    var label: String {
        switch self {
        case .keyDown: "Key down"
        case .keyUp: "Key up"
        case .vocals: "Vocals"
        case .shuffle: "Shuffle"
        case .repeatSong: "Repeat song"
        case .fromTheStart: "From the start"
        }
    }

    /// The web remote's glyphs: its key stepper, the vocals stem, Repeat song and the start-over.
    var symbol: String {
        switch self {
        case .keyDown: "minus"
        case .keyUp: "plus"
        case .vocals: "music.mic"
        case .shuffle: "shuffle"
        case .repeatSong: "repeat.1"
        case .fromTheStart: "arrow.counterclockwise"
        }
    }

    @MainActor
    func perform(on player: Player) {
        switch self {
        case .keyDown: player.setSemitones(player.semitones - 1)
        case .keyUp: player.setSemitones(player.semitones + 1)
        // A separation that failed starts again, as a tap on the iPhone's red Vocals button does.
        case .vocals: if case .failed = player.stemsState { player.separateStems() } else { player.toggleVocals() }
        // A shuffled list plays in order again, as Shuffle turned off does in other players.
        case .shuffle: if player.isShuffled { player.playInOrder() } else { player.reshuffle() }
        case .repeatSong: player.repeatSong.toggle()
        case .fromTheStart: player.fromTheStart()
        }
    }

    /// Vocals shows as selected while the vocals are off, Shuffle while the list plays shuffled, Repeat song while it
    /// repeats.
    @MainActor
    func isSelected(_ player: Player) -> Bool {
        switch self {
        case .vocals: player.vocalsOff
        case .shuffle: player.isShuffled
        case .repeatSong: player.repeatSong
        default: false
        }
    }

    @MainActor
    func isEnabled(_ player: Player) -> Bool {
        guard player.song != nil else { return false }
        switch self {
        case .keyDown: return player.semitones > -12
        case .keyUp: return player.semitones < 12
        case .shuffle: return player.isShuffled || player.canShuffle
        default: return true
        }
    }
}

/// The texts of CarPlay's Lyrics screen.
enum LyricsScreen {
    /// One row for every line with words; empty lines only mark instrumental breaks. `line` is the index in all lines.
    static func rows(_ lines: [LyricLine]) -> [(line: Int, text: String, time: TimeInterval)] {
        lines.enumerated().compactMap { i, line in LyricsCursor.words(line.text).map { (i, $0, line.time) } }
    }

    /// The first row that the Lyrics list shows: the row before the line being sung, or the first row before the song
    /// reaches its first line.
    static func firstRow(_ rows: [(line: Int, text: String, time: TimeInterval)], current: Int?) -> Int {
        guard let current, let at = rows.lastIndex(where: { $0.line <= current }) else { return 0 }
        return max(0, at - 1)
    }
}

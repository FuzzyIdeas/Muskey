import SwiftUI

/// The Controls menu: what the transport, the ring and the dock do, with keys for a hardware keyboard. An iPad lists
/// them in its menu bar and in the overlay that holding ⌘ shows. Keys without ⌘ go to the search bar instead while
/// it has the keyboard, so typing a space or moving the cursor never plays, pauses or skips.
/// Only an iPad has the menu, so the iPhone app stays as it was.
struct ControlsCommands: Commands {
    var body: some Commands {
        if UIDevice.current.userInterfaceIdiom == .pad {
            CommandMenu("Controls") {
                ControlsMenu()
            }
        }
    }
}

extension Notification.Name {
    /// Search in the Controls menu, which the songs face answers by opening its search bar.
    static let muskeySearch = Notification.Name("com.lowtechguys.Muskey.search")
}

private struct ControlsMenu: View {
    var body: some View {
        // The model is made when the app finishes launching, which can come after the menu bar is built. The tag
        // editor takes the arrows, the space and the letters for its cells while it is open.
        if let model = AppModel.shared, !model.tagEditorOpen {
            let player = model.player
            let none = player.song == nil
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(none)
            // The plain arrows change the key, as on the Mac, so the seek keys take Shift.
            Button("Back 5 seconds") { player.skip(-5) }
                .keyboardShortcut(.leftArrow, modifiers: .shift)
                .disabled(none)
            Button("Forward 5 seconds") { player.skip(5) }
                .keyboardShortcut(.rightArrow, modifiers: .shift)
                .disabled(none)
            Button("Previous song") { Task { await player.previous() } }
                .keyboardShortcut("p", modifiers: [])
                .disabled(none || !player.hasPrevious)
            Button("Next song") { Task { await player.next() } }
                .keyboardShortcut("n", modifiers: [])
                .disabled(none || !player.hasNext)
            Divider()
            Button("Key up") { player.setSemitones(player.semitones + 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(none || player.semitones >= 12)
            Button("Key down") { player.setSemitones(player.semitones - 1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(none || player.semitones <= -12)
            Button("Octave up") { player.shiftOctave(1) }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(!player.canShiftOctave(1))
            Button("Octave down") { player.shiftOctave(-1) }
                .keyboardShortcut(.downArrow, modifiers: [])
                .disabled(!player.canShiftOctave(-1))
            Button("Reset key") { player.resetKey() }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(none || player.semitones == 0)
            Button("Vocals") {
                if case .failed = player.stemsState { player.separateStems() } else { player.toggleVocals() }
            }
            .keyboardShortcut("v", modifiers: [])
            .disabled(none)
            Divider()
            Button("Lyrics") { NotificationCenter.default.post(name: .muskeyLyrics, object: nil) }
                .keyboardShortcut("l", modifiers: [])
                .disabled(none)
            // No key: T transcribes on the Mac.
            Button("Tracks") { NotificationCenter.default.post(name: .muskeyTracks, object: nil) }
                .disabled(none || !TrackListDisc.hasSongs(in: model))
            Button("Search") {
                model.face = .songs
                NotificationCenter.default.post(name: .muskeySearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)
            // J, as in Winamp: the same search bar, which ranks songs, albums and artists.
            Button("Jump to") {
                model.face = .songs
                NotificationCenter.default.post(name: .muskeySearch, object: nil)
            }
            .keyboardShortcut("j", modifiers: [])
        }
    }
}

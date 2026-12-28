import SwiftUI

/// The record of the song that is loaded, floating at the bottom right of the songs face and its folders. It turns
/// while the song plays and rests while it is paused, and a tap turns the page back to the player. A long press opens
/// the song on other sites.
struct SongsMiniPlayer: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage

    static let size: CGFloat = 60
    /// The record's width, which the glass controls beside it line up with. It floats on its shadow, with no glass
    /// behind it.
    static let outer: CGFloat = size + 10
    /// Room under the last rows of a list, so nothing stays hidden under the record.
    static let room: CGFloat = size + 30

    /// Room under the last rows of a list for the record, or for the glass button of the controls without one. With
    /// `albumRow`, the controls stay open with the album view and order in a row above their buttons, which reaches
    /// higher than the record.
    static func room(_ song: Song?, albumRow: Bool = false) -> CGFloat {
        let controls = SongsFloatingControls.room + (albumRow ? SongsFloatingControls.size + SongsFloatingControls.spacing : 0)
        return song == nil ? controls : max(room, controls)
    }

    /// The space under the record. A toast at the bottom pushes it up instead of sliding under it.
    static func bottom(toast: Bool) -> CGFloat { toast ? 66 : 8 }

    var body: some View {
        ZStack {
            // Taken out rather than only faded while a row's swipe buttons or the Select bar show, so it leaves
            // VoiceOver and can't be tapped while hidden. The two columns of an upright iPad window have their own
            // player above the row of buttons.
            if let song = model.player.song, !state.bottomCleared, !state.padColumns {
                Button {
                    Haptics.tap()
                    turnPage(.down)
                } label: {
                    SongsRecord(song: song, size: Self.outer, spinning: model.player.isPlaying)
                        .contentShape(.circle)
                }
                .buttonStyle(SongsPressStyle())
                .contextMenu {
                    OpenInLibraryMenu { model.libraryPlaces(of: song) }
                    OpenInMenu(subjects: OpenIn.song(song), places: { model.openInPlaces(of: song) })
                }
                .accessibilityLabel("Now Playing")
                .accessibilityValue(song.title)
                .accessibilityIdentifier("miniPlayer")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.trailing, 16)
        .padding(.bottom, Self.bottom(toast: state.toast != nil))
        .songsFadeForSwipes(state)
        .animation(.spring(duration: 0.35), value: model.player.song?.id)
        .animation(.spring(duration: 0.35), value: state.toast == nil)
    }
}

extension View {
    /// Fades out the bottom right corner while a row's swipe buttons or the Select bar show, and brings it back once
    /// they close.
    func songsFadeForSwipes(_ state: SongsState) -> some View {
        let open = state.bottomCleared
        return opacity(open ? 0 : 1)
            .allowsHitTesting(!open)
            .animation(.easeOut(duration: 0.18), value: open)
    }

    /// Room at the bottom of a list of the songs face for the glass controls and the record of a loaded song.
    func songsMiniPlayerRoom(_ song: Song?, albumRow: Bool = false) -> some View {
        contentMargins(.bottom, SongsMiniPlayer.room(song, albumRow: albumRow), for: .scrollContent)
    }
}

extension SleeveFlowLayout {
    /// The room that the mini player takes at the foot of the songs face, which the last sleeve of a riffle stays above.
    static var miniPlayerRoom: CGFloat { SongsMiniPlayer.room }
}

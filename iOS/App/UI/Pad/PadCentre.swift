import SwiftUI

/// Whether the cards beside the disc of a window held sideways are open, and which tab the songs card shows. Both
/// cards start closed, so the disc has room around it.
@MainActor @Observable
final class PadCentreState {
    static let shared = PadCentreState()
    /// The card on the left: Tempo and Instruments closed, Transcribe and the notes too once open.
    var tools = false
    /// The card on the right: Up next closed, the album, the Queue and the lyrics once open.
    var songs = false
    var tab: PadCentreTab = .album

    init() {
        // For UI tests and screenshots: `--centre-open=tools|songs|both` and `--centre-tab=album|queue|lyrics`.
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return }
        func value(_ name: String) -> String? {
            arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
        }
        let open = value("centre-open") ?? ""
        tools = open == "tools" || open == "both"
        songs = open == "songs" || open == "both"
        tab = value("centre-tab").flatMap(PadCentreTab.init(rawValue:)) ?? .album
    }
}

enum PadCentreTab: String, CaseIterable, Identifiable {
    case album, queue, lyrics
    var id: Self { self }
    var glyph: String {
        switch self {
        case .album: "square.stack"
        case .queue: "list.bullet"
        case .lyrics: "quote.bubble"
        }
    }
}

/// Now Playing in a window wider than tall with the room for it: the iPhone's disc, title and transport card in a
/// column in the middle, as wide as the disc, with a card on each side. Closed, the cards show a little of what they
/// hold and are as tall as the transport card; open, each one reaches from under the top row to the bottom of the
/// transport card. The disc keeps the iPhone's gestures, so its lyrics and track list show on it as on an iPhone.
struct PadCentreFace: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGSize
    let safeBottom: CGFloat
    @State private var dockRoom: CGFloat = 280
    /// The heights that the transport card and the closed cards take with nothing stretching them: the three cards
    /// take the tallest one.
    @State private var natural: [String: CGFloat] = [:]

    private var state: PadCentreState { .shared }
    private var songsState: SongsState { SongsState.shared(model: model) }

    static let margin: CGFloat = 20
    static let gap: CGFloat = 16
    /// The cards are wide enough for the seven circles of the instruments.
    static let side: CGFloat = 370
    /// The narrowest column that fits the transport's waveform and five buttons, on an iPad mini held sideways.
    static let narrowestColumn: CGFloat = 300
    static let widestColumn: CGFloat = 560

    /// The column of the disc and the transport, with the cards at their width on each side.
    static func column(width: CGFloat) -> CGFloat {
        min(widestColumn, width - 2 * margin - 2 * gap - 2 * side)
    }

    /// The window has room for the column between the two cards: every iPad held sideways, and Stage Manager windows
    /// as wide. A narrower window shows the lyrics beside the record (`PadSideStage`).
    static func fits(_ size: CGSize) -> Bool {
        column(width: size.width) >= narrowestColumn
    }

    var body: some View {
        let column = Self.column(width: size.width)
        let side = max(0, (size.width - 2 * Self.margin - 2 * Self.gap - column) / 2)
        let bottom = 14 + safeBottom * 0.6
        let full = size.height + safeBottom - bottom - PadPlayer.topRow - 8
        let row = natural.values.max()
        // An open card reaches up beside the disc.
        let beside = BackdropRoom(left: state.tools ? 0 : Self.gap + side + Self.margin, right: state.songs ? 0 : Self.gap + side + Self.margin)
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                TopRow(ui: ui, notesOpen: ui.notes != nil)
                    .zIndex(1)
                LyricsZoom(ui: ui, progress: ui.zoomHold ?? (ui.lyricsFull && model.discFace == .lyrics ? 1 : 0), pinch: ui.pinch,
                           disc: Stage(ui: ui, fullWidth: column, pad: nil, size: column, beside: beside), full: FullLyrics(ui: ui))
                    .frame(width: column)
                    .padding(.bottom, dockRoom + 12)
            }
            .padding(.horizontal, Self.margin)

            HStack(alignment: .bottom, spacing: Self.gap) {
                PadCentreCard(open: state.tools, closedHeight: row, full: full, name: "Tempo and instruments",
                              identifier: "centreTools", toggle: { state.tools.toggle() },
                              natural: { natural["tools"] = $0 }) {
                    toolsClosed
                } fullView: {
                    toolsOpen
                }
                .frame(width: side)
                transport(row: row)
                    .frame(width: column)
                PadCentreCard(open: state.songs, closedHeight: row, full: full, name: "Songs and lyrics",
                              identifier: "centreSongs", toggle: { state.songs.toggle() },
                              natural: { natural["songs"] = $0 }) {
                    upNext
                } fullView: {
                    songsOpen(width: side)
                }
                .frame(width: side)
            }
            .environment(\.accurateButton, true)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(edges: .bottom)
        }
        .coordinateSpace(name: "centre")
        .animation(.spring(duration: 0.42, bounce: 0.1), value: state.tools)
        .animation(.spring(duration: 0.42, bounce: 0.1), value: state.songs)
        .animation(.snappy(duration: 0.25), value: state.tab)
        // Transcribing an instrument opens the tools, where its notes show.
        .onChange(of: ui.notes != nil) { _, shown in
            if shown { state.tools = true }
        }
    }

    // MARK: Middle

    /// The iPhone's transport card, with the waveform at its tall height so the closed cards beside it fit Tempo and
    /// Instruments.
    private func transport(row: CGFloat?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        return Transport(ui: ui, drag: .none)
            .environment(\.tallWaveform, true)
            .padding(.top, 20)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural["transport"] = $0 }
            .frame(height: row, alignment: .bottom)
            .faceGlass(.regular, in: shape)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("centre")).minY } action: { top in
                dockRoom = max(0, size.height - top)
            }
    }

    // MARK: Tools

    private var toolsClosed: some View {
        VStack(spacing: 14) {
            TempoSection()
                .padding(.horizontal, 2)
            InstrumentsSection(ui: ui)
        }
    }

    /// Tempo, Instruments and Transcribe, with the notes under them once an instrument was transcribed.
    private var toolsOpen: some View {
        VStack(spacing: 14) {
            VStack(spacing: 22) {
                TempoSection()
                InstrumentsSection(ui: ui)
                if ui.notes == nil { TranscribeButton(ui: ui) }
            }
            .padding(.horizontal, 2)
            .padding(.top, 4)
            if let notes = ui.notes {
                NotesScreen(ui: ui, sheet: notes)
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            }
        }
    }

    // MARK: Songs

    /// The next three songs, with Shuffle beside the name while the list has songs to shuffle.
    private var upNext: some View {
        let player = model.player
        let songs = upcoming(3)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                SectionLabel(text: "Up next")
                Spacer(minLength: 0)
                if player.canShuffle {
                    ShuffleButton(shuffled: player.isShuffled, shuffle: { player.shuffleFromButton() },
                                  playInOrder: { player.playInOrder() })
                }
            }
            .frame(minHeight: 30)
            .padding(.horizontal, 8)
            if songs.isEmpty {
                SongsEmptyLine("Nothing up next")
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity)
            }
            ForEach(songs) { item in
                SongsRow(song: item.song, context: item.context, subtitle: item.song.artist, state: songsState, testID: "upNext")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
        }
        .animation(.snappy(duration: 0.25), value: songs.map(\.id))
    }

    /// The tabs, then the list that the song plays among, the Queue or the lyrics.
    private func songsOpen(width: CGFloat) -> some View {
        let tab = shownTab
        return VStack(spacing: 10) {
            tabs
            switch tab {
            case .album:
                TrackListDisc(ui: ui, size: width, panel: true)
            case .queue:
                queueList
            case .lyrics:
                PanelLyricsTiming()
                GeometryReader { space in
                    LyricsContent(ui: ui, width: space.size.width, height: space.size.height, panel: true)
                        .environment(\.lyricsCurve, nil)
                        .environment(\.lyricsFont, 22)
                }
            }
        }
    }

    /// A song that plays from the Queue lists the Queue under its own tab, so the first tab shows only for other lists.
    private var listTab: Bool { model.player.context != .queue }

    private var shownTab: PadCentreTab { state.tab == .album && !listTab ? .queue : state.tab }

    private var tabs: some View {
        let shown = shownTab
        return PadSwitch {
            ForEach(PadCentreTab.allCases.filter { $0 != .album || listTab }) { tab in
                let count = tab == .queue ? model.library.queue.count : 0
                PadSwitchSegment(glyph: tab.glyph, label: label(of: tab), selected: shown == tab,
                                 identifier: "centre-tab.\(tab.rawValue)", stacked: true, count: count, countValue: "\(count) songs") {
                    Haptics.tick()
                    state.tab = tab
                }
            }
        }
    }

    /// The first tab names the list that the song plays among.
    private func label(of tab: PadCentreTab) -> String {
        switch tab {
        case .album:
            switch model.player.context {
            case .artist: "Artist"
            case .folder: "Folder"
            case .recents: "Recents"
            case .preset: "Blend"
            default: "Album"
            }
        case .queue: "Queue"
        case .lyrics: "Lyrics"
        }
    }

    @ViewBuilder private var queueList: some View {
        if model.library.queueIDs.isEmpty {
            SongsEmptyLine("Swipe right on a song to queue it")
                .padding(.top, 24)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            List { SongsQueueSection(state: songsState) }
                .songsListStyle()
                .contentMargins(.horizontal, 0, for: .scrollContent)
                .contentMargins(.top, 0, for: .scrollContent)
        }
    }

    /// The songs that play next: the Queue's, then the ones after this song in the list that it plays among.
    private func upcoming(_ count: Int) -> [PadCentreUpcoming] {
        let player = model.player
        var result = model.library.queue.filter { $0.id != player.song?.id }.map { PadCentreUpcoming(song: $0, context: .queue) }
        if player.context != .queue {
            let list = player.contextSongs
            if let i = list.firstIndex(where: { $0.id == player.song?.id }) {
                result += list[(i + 1)...].filter { model.canPlay($0) }.map { PadCentreUpcoming(song: $0, context: player.context) }
            }
        }
        return Array(result.prefix(count))
    }
}

private struct PadCentreUpcoming: Identifiable {
    let song: Song
    let context: PlaybackContext
    var id: String { song.id }
}

/// A card beside the disc: closed, it shows a little of what it holds, with the dock's handle at its top; open, it
/// reaches from under the top row to the bottom of the transport card.
private struct PadCentreCard<Closed: View, Open: View>: View {
    let open: Bool
    let closedHeight: CGFloat?
    let full: CGFloat
    /// What the card holds, for VoiceOver's name of the handle.
    let name: String
    let identifier: String
    let toggle: () -> Void
    /// Hears the height of the closed card with nothing stretching it.
    let natural: (CGFloat) -> Void
    @ViewBuilder let closed: Closed
    @ViewBuilder let fullView: Open

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        VStack(spacing: 0) {
            Capsule()
                .fill(Theme.ink.opacity(0.3))
                .frame(width: 40, height: 5)
                .frame(height: 24)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.tick()
                    toggle()
                }
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(name)
                .accessibilityValue(open ? "Open" : "Closed")
                .accessibilityIdentifier("\(identifier)Handle")
            Group {
                if open {
                    fullView
                        .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    closed
                        .fixedSize(horizontal: false, vertical: true)
                        // The handle's 24 points above and the 12 points of margin below.
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural($0 + 36) }
                        .frame(maxHeight: closedHeight == nil ? nil : .infinity, alignment: .top)
                }
            }
            .transition(.opacity)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .frame(height: open ? full : closedHeight, alignment: .top)
        .frame(maxWidth: .infinity)
        .faceGlass(.regular, in: shape)
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

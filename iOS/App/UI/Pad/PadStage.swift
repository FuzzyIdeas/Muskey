import SwiftUI

/// Now Playing in a wide window. Upright, the iPhone's Now Playing takes the room beside the rail, with a disc as wide
/// as that room allows. Sideways, the lyrics show beside the record, along the curve of the ring, and the dock is two
/// cards that stay open: the transport under the record, and the tempo, the instruments and Transcribe under the lyrics.
struct PadPlayer: Equatable {
    /// The room of Now Playing inside the safe area, the rail's part included.
    var size: CGSize
    var upright: Bool
    /// Upright, the rail's side and width.
    var rail: PadRailPlacement?
    /// The tempo, the instruments and Transcribe stay open, without the dock's handle.
    var pinsDock: Bool
    /// The lyrics show beside the record, sideways or in the rail, so the record stays on the disc on the lyrics face.
    var lyricsBeside: Bool
    /// The width that Now Playing lays out in: the face less the rail upright, the whole face sideways.
    var width: CGFloat

    /// Room on each side of the stage, sideways.
    static let margin: CGFloat = 28
    /// Room on each side of the stage upright, where the disc is as wide as Now Playing.
    static let uprightMargin: CGFloat = 20
    /// Room between the record's column and the lyrics, and between the two cards of the dock.
    static let gap: CGFloat = 32
    /// The top row, as tall as its glass buttons with the room above them.
    static let topRow: CGFloat = 54
    /// The height of the dock with its sheet open: the waveform, the clocks and the buttons under Tempo, Instruments
    /// and Transcribe, with Tempo and Instruments side by side in a dock `width` points wide, or stacked in a narrower one.
    static func openDock(width: CGFloat) -> CGFloat { width - 56 >= PadDockRow.narrowest ? 400 : 480 }
    /// The smallest disc that the open dock leaves room for upright, below which the dock closes to its handle.
    static let smallestPinnedDisc: CGFloat = 300
    /// The title and the key row under the record, or the key row alone while the title is in the top row.
    static func under(below: Bool) -> CGFloat { below ? 160 : 80 }

    init?(size: CGSize, mode: PadMode?, rail: PadRailPlacement, below: Bool) {
        guard let mode else { return nil }
        self.size = size
        upright = mode.upright
        if upright {
            self.rail = rail
            width = max(0, size.width - rail.room)
            lyricsBeside = rail.lyrics
            // The dock stays open in a room of its own under a smaller disc, since a disc as wide as Now Playing looks
            // oversized on an iPad. It closes to its handle only in a window too short for a disc of a useful size
            // above the open dock, as on an iPhone.
            let besideOpenDock = size.height - Self.topRow - Self.openDock(width: width) - 12 - Self.under(below: below)
            pinsDock = besideOpenDock >= Self.smallestPinnedDisc
        } else {
            self.rail = nil
            width = size.width
            lyricsBeside = true
            pinsDock = true
        }
    }

    /// The side margin of the stage and the top row.
    var margin: CGFloat { upright ? Self.uprightMargin : Self.margin }
}

/// The sizes of the sideways stage, from the room above the dock's cards and inside the side margins.
struct PadSideLayout: Equatable {
    /// The stage inside its side margins.
    let width: CGFloat
    let disc: CGFloat
    /// The record's column, which the transport under it takes too.
    let column: CGFloat
    /// The size of the lyrics beside the record, and over the full screen.
    let font: CGFloat

    /// The narrowest transport that fits the waveform and its five buttons, as on an iPhone.
    static let narrowestColumn: CGFloat = 360
    /// The largest disc, as large as the 13-inch iPad lays it out.
    static let largestDisc: CGFloat = 560

    /// The lowest point of the lyrics' band, above the card of Tempo and Instruments, from the top of the stage.
    let bandBottom: CGFloat
    /// Tempo beside Instruments in the panel's half under the lyrics, or above them. Only the window's size picks it
    /// (`toolsRow(width:height:under:)`): the panel's height sets the disc, the disc sets the width of the tools' half,
    /// and a pick by the measured width could go back and forth between the two.
    let toolsRow: Bool

    /// `height` is the stage's room over the transport, `under` the title and the key under the record, and
    /// `bandBottom` the top of the card under the lyrics, all from the top of the stage.
    init(width: CGFloat, height: CGFloat, under: CGFloat, bandBottom: CGFloat, toolsRow: Bool) {
        let band = bandBottom - 2 * Self.bandOverhang
        let disc = max(200, min(height - under, band, (width - PadPlayer.gap) * 0.45, Self.largestDisc)).rounded()
        self.width = width
        self.disc = disc
        self.bandBottom = bandBottom
        column = max(disc, Self.narrowestColumn)
        font = min(30, max(22, (disc * 0.055).rounded()))
        self.toolsRow = toolsRow
    }

    /// The height of the sideways panel with Tempo beside Instruments, the waveform at its tallest on the other half.
    static let rowPanel: CGFloat = 250

    /// Tempo beside Instruments when the tools' half of a one-row panel is wide enough next to the record's column that
    /// such a panel leaves room for. `width` is the stage inside its side margins, `height` the whole face.
    static func toolsRow(width: CGFloat, height: CGFloat, under: CGFloat) -> Bool {
        let room = height - PadPlayer.topRow - rowPanel - 12 - under
        let disc = max(200, min(room, (width - PadPlayer.gap) * 0.45, largestDisc))
        let column = max(disc, narrowestColumn)
        return width - column - 1 - 2 * 16 >= PadDockRow.narrowest
    }

    /// The lyrics' band beside the record: from the middle of the ring to the right edge, and from a little above
    /// the ring to a little below it, so the lines that the ring has no part of come closer to its middle.
    static let bandOverhang: CGFloat = 10
}

/// The record in the ring with the title and the key under it, a little above the middle of the room over the dock's
/// cards, and the lyrics beside it, level with the ring. Without a song, the record shows alone.
struct PadSideStage: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let layout: PadSideLayout

    var body: some View {
        let below = model.settings.songTitle == .below
        PadSideArrange(layout: layout, notes: ui.notes != nil) {
            // Under the record, which takes the touches on the ring where the band of lyrics reaches under it. The
            // notes take the lyrics' place, in a card over the one of Tempo and Instruments.
            if let notes = ui.notes {
                NotesScreen(ui: ui, sheet: notes)
                    .scratchHole()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else if model.player.song != nil {
                PadLyrics(ui: ui, layout: layout)
            } else {
                Color.clear
            }
            VStack(spacing: 10) {
                Disc(ui: ui, size: layout.disc)
                if below {
                    SongTitle(ui: ui, place: .below)
                        .lyricsZoomBlur()
                        .padding(.top, 8)
                }
                // The lyrics show beside the record, so the row keeps its faint look under the record on both faces.
                KeyStepRow(ui: ui)
                    .frame(width: min(layout.column, 340))
            }
            .frame(width: layout.column)
        }
        // The lyrics start under the right half of the column, and a slide up or down scrolls them from there on.
        .scratchBackdrop(enabled: !(ui.lyricsFull && model.discFace == .lyrics),
                         room: BackdropRoom(left: PadPlayer.margin, right: PadPlayer.margin),
                         volume: BackdropRoom(left: PadPlayer.margin, right: layout.column / 2 - layout.width))
    }
}

/// Places the lyrics' band and the record's column: the column at the leading edge, a little above the middle as the
/// iPhone's stage is (the room above it and below it are as 1 to 1.6), and the band from the middle of the ring to the
/// trailing edge, as tall as the ring and a little more.
private struct PadSideArrange: Layout {
    let layout: PadSideLayout
    /// The notes in the place of the lyrics: from the card under them to the trailing edge, as tall as the ring.
    let notes: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let lyrics = subviews[0], record = subviews[1]
        let size = record.sizeThatFits(ProposedViewSize(width: layout.column, height: nil))
        // Raised as the iPhone's stage is, while the band of lyrics beside the ring still ends above the card under it.
        let raised = (max(0, bounds.height - size.height) / 2.6).rounded()
        let highest = layout.bandBottom - layout.disc - PadSideLayout.bandOverhang
        let top = bounds.minY + max(PadSideLayout.bandOverhang, min(raised, highest))
        record.place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                     proposal: ProposedViewSize(width: layout.column, height: size.height))
        if notes {
            let left = bounds.minX + layout.column + PadPlayer.gap
            lyrics.place(at: CGPoint(x: left, y: top), anchor: .topLeading,
                         proposal: ProposedViewSize(width: max(0, bounds.maxX - left), height: layout.disc))
            return
        }
        let middle = bounds.minX + layout.column / 2
        let overhang = PadSideLayout.bandOverhang
        lyrics.place(at: CGPoint(x: middle, y: top - overhang), anchor: .topLeading,
                     proposal: ProposedViewSize(width: max(0, bounds.maxX - middle), height: layout.disc + 2 * overhang))
    }
}

/// The dock sideways, open for good, in one panel across the bottom: the transport on the leading side, as wide as the
/// record's column above it, and Tempo, Instruments and Transcribe on the trailing side, under the lyrics. One panel
/// keeps both halves the same height, where two cards of their own heights looked unrelated.
struct PadSidePanel: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let layout: PadSideLayout
    let safeBottom: CGFloat

    /// The full screen lyrics take the room of the tools, and the transport stays under them.
    private var toolsHidden: Bool { ui.lyricsFull && model.discFace == .lyrics }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        HStack(spacing: 0) {
            Transport(ui: ui, drag: .none)
                .environment(\.tallWaveform, true)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .frame(width: layout.column)
            if !toolsHidden {
                Rectangle()
                    .fill(Theme.ink.opacity(0.08))
                    .frame(width: 1)
                    .padding(.vertical, 20)
                    .transition(.opacity)
                DockSheet(ui: ui)
                    .environment(\.padToolsRow, layout.toolsRow)
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .faceGlass(.regular, in: shape)
        .animation(.easeInOut(duration: 0.3), value: toolsHidden)
        .padding(.horizontal, PadPlayer.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, max(12, safeBottom * 0.6))
    }
}

extension Notification.Name {
    /// Lyrics in the Controls menu: the lyrics on the disc and back to the record, or, where they show beside the
    /// record, the full screen lyrics and back.
    static let muskeyLyrics = Notification.Name("com.lowtechguys.Muskey.lyrics")
    /// Tracks in the Controls menu: the songs that the song plays among, and the record or the lyrics again.
    static let muskeyTracks = Notification.Name("com.lowtechguys.Muskey.tracks")
}

extension PadPlayer {
    /// The dock is open because a wide window keeps it open, rather than by its handle.
    @MainActor static var openedDock = false
    /// The disc shows the lyrics face because the lyrics showed beside the record.
    @MainActor static var showedLyrics = false

    /// The lyrics show on the disc: the lyrics face, unless the lyrics show beside the record. While the rail's lyrics
    /// close, the lyrics face that they opened lasts until PadSync turns it back to the record, a frame later, and the
    /// disc keeps the record through that frame instead of turning to the lyrics and back.
    @MainActor static func lyricsOnDisc(_ face: DiscFace, pad: PadPlayer?) -> Bool {
        guard face == .lyrics else { return false }
        guard let pad else { return true }
        return !pad.lyricsBeside && !showedLyrics
    }
}

extension View {
    /// Keeps the dock and the disc in step with the window: the dock stays open while a wide window keeps it open, and
    /// the disc stays on the lyrics face while the lyrics show beside the record, with the record on it. A window that
    /// gets narrow again closes the dock and shows the record, as an iPhone does.
    func padSync(_ pad: PadPlayer?, ui: PlayerUI) -> some View {
        modifier(PadSync(pad: pad, ui: ui))
    }
}

private struct PadSync: ViewModifier {
    @Environment(AppModel.self) private var model
    let pad: PadPlayer?
    let ui: PlayerUI

    func body(content: Content) -> some View {
        let pinned = pad?.pinsDock == true
        let beside = pad?.lyricsBeside == true
        content
            .onChange(of: pinned, initial: true) {
                if pinned {
                    PadPlayer.openedDock = true
                    if !model.dockOpen { model.dockOpen = true }
                } else if PadPlayer.openedDock {
                    PadPlayer.openedDock = false
                    model.dockOpen = false
                }
            }
            // Without its handle the dock stays open, also when the notes show.
            .onChange(of: model.dockOpen) {
                if pinned, !model.dockOpen { model.dockOpen = true }
            }
            // Beside the record, the lyrics never leave for the record's sake: a swipe that sends them away on an
            // iPhone, or a song that changes, leaves them where they are.
            .onChange(of: "\(beside) \(model.discFace) \(model.player.song?.id ?? "")", initial: true) {
                if beside {
                    guard model.discFace == .record, model.player.song != nil else { return }
                    model.discFace = .lyrics
                    PadPlayer.showedLyrics = true
                } else if PadPlayer.showedLyrics {
                    PadPlayer.showedLyrics = false
                    if model.discFace == .lyrics, !ui.lyricsFull { model.discFace = .record }
                }
            }
            // Upright, the lyrics in the rail are as tall as the screen already, and the full screen would show them
            // twice.
            .onChange(of: "\(beside && pad?.upright == true) \(ui.lyricsFull)", initial: true) {
                if beside, pad?.upright == true, ui.lyricsFull { ui.setLyricsFull(false) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .muskeyLyrics)) { _ in
                guard model.player.song != nil else { return }
                showPlayer()
                // Upright, the lyrics come and go in the rail, which is as tall as the screen.
                if pad?.upright == true {
                    if ui.lyricsFull { ui.setLyricsFull(false) }
                    withAnimation(PadRail.spring) { PadRailState.shared.lyrics.toggle() }
                    return
                }
                if beside, model.discFace != .tracks {
                    ui.setLyricsFull(!ui.lyricsFull)
                } else {
                    ui.showDiscFace(model.discFace == .lyrics ? .record : .lyrics, of: model)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .muskeyTracks)) { _ in
                guard model.player.song != nil else { return }
                showPlayer()
                if ui.lyricsFull { ui.setLyricsFull(false) }
                ui.showTracks(model.discFace != .tracks, of: model)
            }
    }

    private func showPlayer() {
        if model.face != .player { model.face = .player }
    }
}

/// Tempo and Instruments side by side in the dock of a wide window, in two halves of the row. The instruments' seven
/// circles need 350 points, which they take from Tempo in a narrow row, as on an iPad mini held upright.
struct PadDockRow: Layout {
    static let gap: CGFloat = 28
    static let instruments: CGFloat = 350
    /// The narrowest row that leaves Tempo room for its buttons beside the instruments. A narrower dock stacks them.
    static let narrowest: CGFloat = 680

    private func widths(_ width: CGFloat) -> (CGFloat, CGFloat) {
        let instruments = max(Self.instruments, ((width - Self.gap) / 2).rounded())
        return (max(0, width - Self.gap - instruments), instruments)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 720
        let (tempo, instruments) = widths(width)
        let heights = zip(subviews, [tempo, instruments]).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (tempo, instruments) = widths(bounds.width)
        var x = bounds.minX
        for (subview, width) in zip(subviews, [tempo, instruments]) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
            x += width + Self.gap
        }
    }
}

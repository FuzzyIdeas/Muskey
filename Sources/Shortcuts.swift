import SwiftUI

/// Every key and gesture of the HUD on one glass, in groups with a warm tint each, which `?` and the ? buttons show
/// in place of the HUD. It names the keys of the layout that it covers: the arrows step a semitone on the key row of
/// the wide layout, and a fifth around the ring of the card.
struct ShortcutsSheet: View {
    let card: Bool
    /// The other mode than the song's, which Option picks a key in.
    let otherMode: String
    /// The hotkey from Settings, which finds the key of the song that plays. Empty for a hotkey that was removed in
    /// Settings, which leaves its rows out, like the other hotkeys.
    let hotkey: String
    /// The hotkey shows the sources, and a double press listens (the menu beside the hotkey in Settings > General).
    var sourcesFirst = false
    /// The link hotkey from Settings, which downloads the copied link into the library.
    var linkHotkey = Shortcut.link.symbols
    /// The vinyl cabinet hotkey from Settings, which opens it from any app.
    var cabinetHotkey = Shortcut.cabinet.symbols
    /// The Jump to hotkey from Settings, which searches the library from any app.
    var jumpHotkey = Shortcut.jump.symbols
    /// The tallest that the sheet can be, nil for no limit. The wide glass has less height below its top than the
    /// sheet needs, so there the groups scroll under the title.
    var maxHeight: CGFloat?
    let palette: Palette
    let close: () -> Void

    @State private var groupsHeight: CGFloat = 0
    @Environment(\.renderingPreview) private var renderingPreview
    /// Rows of the groups are below the bottom edge of the scroll view.
    @State private var moreBelow = false

    /// The title, its spacing and the padding above and below the groups.
    private static let chrome: CGFloat = 22 + 14 + 10 + 20

    private struct KeyGroup: Identifiable {
        let name: String
        let symbol: String
        let hue: Double
        let rows: [Row]
        var id: String { name }
    }

    private struct Row {
        let caps: [Cap]
        let name: String
        var condition: String?
    }

    private enum Cap: Hashable {
        case key(String)
        /// A gesture with the mouse or the trackpad, a symbol and its word.
        case gesture(String, symbol: String)
    }

    /// Three columns of this width, their spacing and the sheet's padding make 850 points, which fits in the glass of
    /// the HUD docked in the library (880 points). A name too long for its column takes a second line.
    private static let width: CGFloat = 262

    private var columns: [[KeyGroup]] {
        let stems = "1–\(min(9, Stem.shown.count))"
        let key = KeyGroup(name: "Key", symbol: "tuningfork", hue: 20, rows: [
            Row(caps: [.key("A–G")], name: "key"),
            Row(caps: [.key("hold"), .key("A–G")], name: "\(otherMode) key"),
            Row(caps: [.key("⌥"), .gesture("click key", symbol: "cursorarrow.click")], name: "relative key"),
            Row(caps: [.key("⇧"), .key("A–G")], name: "sharp or flat"),
            Row(caps: [.key("←"), .key("→")], name: card ? "fifth" : "semitone"),
            Row(caps: [.key("↑"), .key("↓")], name: "octave"),
            Row(caps: [.key("⌫")], name: "original key"),
            Row(caps: [.key("K"), .key("K")], name: "lock key"),
        ])
        let tempo = KeyGroup(name: "Tempo", symbol: "metronome", hue: 70, rows: [
            Row(caps: [.key("["), .key("]")], name: "slower or faster"),
            Row(caps: [.key("=")], name: "original tempo"),
            Row(caps: [.key("K"), .key("T")], name: "lock tempo"),
        ])
        let hotkeyRows: [Row] = hotkey.isEmpty ? [] : [
            Row(caps: [.key(hotkey)], name: sourcesFirst ? "sources" : "find key"),
            Row(caps: [.key(hotkey), .key("twice")], name: sourcesFirst ? "find key" : "sources"),
        ]
        let hud = KeyGroup(name: "HUD", symbol: "macwindow", hue: 95, rows: hotkeyRows + [
            Row(caps: [.key("S")], name: card ? "wide style" : "card style"),
            Row(caps: [.key("esc"), .key("⌫")], name: "hide mini player", condition: "over the mini player"),
            Row(caps: [.key("⌘"), .key("⌥"), .key("C")], name: "center window"),
            Row(caps: [.key("⌘"), .key(",")], name: "settings"),
            Row(caps: [.key("?")], name: "shortcuts"),
            Row(caps: [.key("esc")], name: "close"),
            Row(caps: [.key("⌫")], name: "remove from Recents", condition: "in Recents"),
        ])
        let playback = KeyGroup(name: "Playback", symbol: "playpause", hue: 45, rows: [
            Row(caps: [.key("space")], name: "play or pause"),
            Row(caps: [.key("N"), .key("P")], name: "next or previous song"),
            Row(caps: [.key("Y"), .key("X")], name: "like or dislike", condition: "in a blend"),
            Row(caps: [.key("←"), .key("→")], name: "5 seconds back/forward", condition: "when hovering the record or the waveform"),
            Row(caps: [.key("0")], name: "from the beginning", condition: "when hovering the record"),
            Row(caps: [.key("1–9")], name: "seek to 10%-90%", condition: "when hovering the record"),
        ])
        let lyrics = KeyGroup(name: "Lyrics and karaoke", symbol: "quote.bubble", hue: 8, rows: [
            Row(caps: [.key("L")], name: "lyrics"),
            Row(caps: [.key("⌘"), .key("K")], name: "karaoke"),
            Row(caps: [.key("↩")], name: "karaoke", condition: "when lyrics are visible"),
            Row(caps: [.key("esc")], name: "close lyrics", condition: "when lyrics are visible"),
            Row(caps: [.key("0–9")], name: "seek to 0%-90%", condition: "in karaoke"),
            Row(caps: [.key("←"), .key("→")], name: "transpose", condition: "when chords are visible"),
            Row(caps: [.key("⌥"), .key("←"), .key("→")], name: "capo", condition: "when chords are visible"),
        ])
        let instruments = KeyGroup(name: "Instruments and vocals", symbol: "slider.vertical.3", hue: 82, rows: [
            Row(caps: [.key(stems)], name: "mute instrument"),
            Row(caps: [.key("hold"), .key(stems)], name: "solo instrument"),
            Row(caps: [.key("2×"), .key(stems)], name: "original volume"),
            Row(caps: [.key("V")], name: "toggle vocals"),
            Row(caps: [.key("0")], name: "play all"),
            Row(caps: [.key("K"), .key("I")], name: "lock instruments"),
        ])
        var songRows: [Row] = [
            Row(caps: [.key("⌘"), .key("S")], name: "save song"),
            Row(caps: [.key("⌘"), .key("⌫")], name: "original song"),
            Row(caps: [.key("⌘"), .key("V")], name: "play copied file or link"),
            Row(caps: [.key("⌘"), .key("O")], name: "open file"),
            Row(caps: [.key("⌘"), .key("U")], name: "open URL"),
        ]
        if !linkHotkey.isEmpty { songRows.append(Row(caps: [.key(linkHotkey)], name: "download copied link")) }
        songRows.append(Row(caps: [.key("⌘"), .key("L")], name: "library"))
        songRows.append(Row(caps: [.key("⌘"), .key("M")], name: "mini player"))
        if !cabinetHotkey.isEmpty { songRows.append(Row(caps: [.key(cabinetHotkey)], name: "library", condition: "from any app")) }
        songRows.append(Row(caps: [.key("J")], name: "jump to"))
        if !jumpHotkey.isEmpty { songRows.append(Row(caps: [.key(jumpHotkey)], name: "jump to", condition: "from any app")) }
        songRows += [
            Row(caps: [.key("esc")], name: "cancel", condition: "while a song opens"),
            Row(caps: [.key("⌫")], name: "continue in background", condition: "while a song opens"),
        ]
        let song = KeyGroup(name: "Song", symbol: "music.note", hue: 32, rows: songRows)
        let waveform = KeyGroup(name: "Waveform and loop", symbol: "waveform", hue: 74, rows: [
            Row(caps: [.key("W")], name: "waveform"),
            Row(caps: [.key("hold"), .key("W")], name: "one waveform per instrument", condition: "with the common instruments model"),
            Row(caps: [.key("⌘"), .key("+"), .key("−")], name: "zoom"),
            Row(caps: [.key("⌘"), .key("0")], name: "whole song", condition: "after zoom"),
            Row(caps: [.key("R")], name: "region loop", condition: "start, end, clear"),
            Row(caps: [.key("⇧"), .key("R")], name: "region loop end without snapping"),
            Row(caps: [.key("hold"), .key("R")], name: "loop song"),
            Row(caps: [.key("⌥"), .key("R")], name: "loop song"),
            Row(caps: [.key("0")], name: "region loop or song start", condition: "when hovering the waveform"),
            Row(caps: [.key("1–9")], name: "numbered bar", condition: "when hovering the waveform"),
            Row(caps: [.key("←"), .key("→")], name: "nudge region loop end", condition: "over its tab"),
            Row(caps: [.key("⌥"), .key("←"), .key("→")], name: "nudge region loop end by a beat", condition: "over its tab"),
        ])
        let queue = KeyGroup(name: "Queue", symbol: "list.bullet", hue: 40, rows: [
            Row(caps: [.key("Q")], name: "queue"),
            Row(caps: [.key("↩")], name: "play song", condition: "in the queue"),
            Row(caps: [.key("⌫")], name: "remove songs", condition: "in the queue"),
            Row(caps: [.key("⇧"), .key("⌘"), .key("O")], name: "add files"),
            Row(caps: [.key("⇧"), .key("⌘"), .key("U")], name: "add URL"),
            Row(caps: [.key("⇧"), .key("⌘"), .key("V")], name: "add copied songs"),
            Row(caps: [.gesture("swipe on song", symbol: "arrow.left.and.right")], name: "remove or play next"),
            Row(caps: [.gesture("swipe down", symbol: "arrow.down")], name: "close queue", condition: "on its title, or at the edge of the list"),
        ])
        let notes = KeyGroup(name: "Notes", symbol: "music.quarternote.3", hue: 300, rows: [
            Row(caps: [.key("T")], name: "transcribe notes"),
            Row(caps: [.key("1"), .key("2"), .key("3")], name: "tab, sheet or piano roll", condition: "in the notes window"),
            Row(caps: [.key("⇥")], name: "next view", condition: "in the notes window"),
            Row(caps: [.key("←"), .key("→")], name: "previous or next page", condition: "in the notes window"),
            Row(caps: [.key("↑"), .key("↓")], name: "transpose", condition: "in the notes window"),
            Row(caps: [.key("⌥"), .key("↑"), .key("↓")], name: "capo", condition: "in the notes window's Tab view"),
            Row(caps: [.gesture("click on notes", symbol: "cursorarrow.click")], name: "play from there"),
            Row(caps: [.gesture("drag on notes", symbol: "arrow.left.and.right")], name: "region loop"),
        ])
        let pointer = KeyGroup(name: "Mouse and trackpad", symbol: "computermouse", hue: 58, rows: [
            Row(caps: [.gesture("click record", symbol: "cursorarrow.click")], name: "play or pause"),
            Row(caps: [.gesture("swipe", symbol: "arrow.left.and.right")], name: "next or previous song"),
            Row(caps: [.gesture("swipe up on record", symbol: "arrow.up")], name: "queue or album"),
            Row(caps: [.gesture("double-click record", symbol: "cursorarrow.click.2")], name: "from the beginning"),
            Row(caps: [.gesture("scroll on instrument", symbol: "arrow.up.and.down")], name: "adjust volume"),
            Row(caps: [.gesture("scroll on tempo", symbol: "arrow.up.and.down")], name: "adjust tempo"),
            Row(caps: [.key("⌥"), .gesture("click instrument", symbol: "cursorarrow.click")], name: "solo instrument"),
            Row(caps: [.gesture("double-click instrument", symbol: "cursorarrow.click.2")], name: "original volume"),
            Row(caps: [.gesture("drop file", symbol: "arrow.down.doc")], name: "play file or link"),
            Row(caps: [.gesture("pinch on waveform", symbol: "arrow.up.left.and.arrow.down.right")], name: "zoom"),
        ])
        return [[key, tempo, hud, notes], [playback, lyrics, instruments, queue], [song, waveform, pointer]]
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("Shortcuts")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(palette.ink)
                .frame(height: 22)
            if let maxHeight {
                // The HUD takes its content at its ideal height, which a scroll view doesn't have, so the groups are
                // measured and the scroll view gets their height up to the limit.
                let limit = max(120, maxHeight - Self.chrome)
                if renderingPreview {
                    // ImageRenderer draws no scroll view, so `--render` gets the top of the groups, cut at the limit.
                    groups
                        .frame(height: limit, alignment: .top)
                        .clipped()
                } else {
                ScrollView(.vertical) {
                    groups.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { groupsHeight = $0 }
                }
                .scrollIndicators(groupsHeight > limit ? .visible : .hidden)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height < $0.contentSize.height - 2 } action: { _, below in
                    moreBelow = below
                }
                .frame(height: min(groupsHeight > 0 ? groupsHeight : limit, limit))
                // The rows cut off at the bottom edge fade out, which shows that more of them scroll in.
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 28)
                    }
                }
                }
            } else {
                groups
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 20)
        .overlay(alignment: .topTrailing) {
            RoundButton(symbol: "questionmark", help: "Close the shortcuts (?)", isOn: true, palette: palette, action: close)
                .padding(10)
        }
    }

    /// The columns of groups.
    private var groups: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                VStack(spacing: 12) {
                    // The last group of each column reaches the bottom of the tallest one, so the columns end
                    // on one line.
                    ForEach(column) { GroupTile(group: $0, fills: $0.id == column.last?.id, palette: palette) }
                }
                .frame(width: Self.width)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A group: its symbol in a tile of its hue and its name, then a row for each key or gesture. The keycaps take
    /// the group's hue, so a key reads as part of its group at a glance.
    private struct GroupTile: View {
        let group: KeyGroup
        let fills: Bool
        let palette: Palette
        @Environment(\.colorScheme) private var scheme

        private var fill: Color { scheme == .dark ? .oklch(0.44, 0.07, group.hue) : .oklch(0.9, 0.055, group.hue) }
        private var ink: Color { scheme == .dark ? .oklch(0.9, 0.07, group.hue) : .oklch(0.45, 0.11, group.hue) }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: group.symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(ink)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(fill))
                    Text(group.name)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.ink)
                }
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                    ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                        GridRow(alignment: .firstTextBaseline) {
                            HStack(spacing: 3) {
                                ForEach(Array(row.caps.enumerated()), id: \.offset) { _, cap in capView(cap) }
                            }
                            .fixedSize()
                            .gridColumnAlignment(.trailing)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.name)
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(palette.ink.opacity(0.86))
                                if let condition = row.condition {
                                    Text(condition)
                                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(palette.muted.opacity(0.75))
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            // The names take what the keycaps leave of the column, and wrap only past that.
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14).fill(palette.ink.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.ink.opacity(0.06), lineWidth: 1))
        }

        @ViewBuilder private func capView(_ cap: Cap) -> some View {
            switch cap {
            case let .key(text):
                Text(text)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    // Brackets reach below the baseline, which centres them a point lower than the text beside them.
                    .offset(y: text == "[" || text == "]" ? -1 : 0)
                    .foregroundStyle(ink)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 19, minHeight: 18)
                    .background(RoundedRectangle(cornerRadius: 5).fill(fill.opacity(0.6)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ink.opacity(0.22), lineWidth: 0.5))
                    .fixedSize()
            case let .gesture(word, symbol):
                HStack(spacing: 3) {
                    Image(systemName: symbol).font(.system(size: 8.5, weight: .bold))
                    Text(word).font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(ink)
                .padding(.horizontal, 7)
                .frame(minHeight: 18)
                .background(Capsule().fill(fill.opacity(0.6)))
                .overlay(Capsule().strokeBorder(ink.opacity(0.22), lineWidth: 0.5))
                .fixedSize()
            }
        }
    }
}

import SwiftUI

/// Muted tints of the swipe actions. Their labels are white, so the tints stay dark enough in both modes, and dull
/// enough to sit next to the honey palette.
enum SongsTints {
    static let queue = Color(Theme.oklch(0.6, 0.1, 70))
    static let keep = Color(Theme.oklch(0.55, 0.06, 150))
    static let remove = Color(Theme.oklch(0.55, 0.15, 25))
    static let hide = Color(Theme.oklch(0.5, 0.02, 70))
    static let edit = Color(Theme.oklch(0.52, 0.03, 245))
}

/// A press that dims the row, like the web remote's `:active` rows. A List row with more than one button needs a
/// plain style on each, or the whole row presses them all.
struct SongsPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// What a song row shows on its left.
enum SongsRowLeading { case cover, track }

/// A song in a list of the songs face. A tap plays it from that list, which decides what plays next.
struct SongsRow: View {
    let song: Song
    let context: PlaybackContext
    var leading: SongsRowLeading = .cover
    /// The digits of the list's largest track number, which the column of numbers is as wide as.
    var numberDigits = 2
    /// Every track number of the list sits on a tile, because some rows of the list have a second line. The titles then
    /// start on the same line down the list.
    var numberTiles = false
    /// The tint of the tiles and numbers of an album's list, from its cover.
    var tint: Color?
    /// The widest length of the list, when the song's length goes under its key in a list whose second lines name the
    /// artists. The column is as wide as that length, so the keys of every row start on the same line.
    var widestLength: String?
    var subtitle: String?
    /// What a search found in the song's sound, after the subtitle, which gives it the room that it needs.
    var values: String?
    /// A pill in place of the key, like the Mac's name on the song that the Mac plays from another app.
    var pill: String?
    let state: SongsState
    /// Where the row is, for UI tests: "album", "queue", "search", "folder", "nowplaying".
    var testID = "song"
    /// While Select is on for the row's list: whether the row is picked, and what a tap does instead of playing.
    var selected: Bool?
    var select: (() -> Void)?
    @Environment(AppModel.self) private var model

    private var isCurrent: Bool { model.player.song?.id == song.id }

    /// How much a song shows while it waits for a Mac that doesn't answer and has no copy on the iPhone.
    static let waitingOpacity = SongsSleeve.waitingOpacity

    /// The song waits for a Mac that doesn't answer: the row is dimmed, and a tap says Not reachable.
    private var waiting: Bool {
        _ = state.version
        return !model.canPlay(song)
    }

    /// The shift that plays now for the current song, or the one saved for it.
    private var shift: Int {
        if isCurrent { return model.player.semitones }
        _ = state.version
        return model.player.memory[song]?.semitones ?? 0
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if let select { select() } else { state.play(song, context) }
            } label: { content }
                .buttonStyle(SongsPressStyle())
                // A long press on a row of the queue starts a move of the row, and Select takes taps only.
                .songsRowMenu(select == nil && !song.isStream && context != .queue) {
                    SongsSongMenu(song: song, context: context, state: state)
                }
                .accessibilityAction(named: "Edit tags") { state.editTags(song) }
                .accessibilityAddTraits(selected == true ? .isSelected : [])
                .accessibilityValue(waiting && state.rowFailures[song.id] == nil ? "Not reachable" : "")
                .accessibilityIdentifier("\(testID).\(song.title)")
            if let failure = state.rowFailures[song.id] {
                if let retry = failure.retry {
                    SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { retry() }
                        .accessibilityIdentifier("row-retry")
                }
                SongsDismissButton { state.dismissRowFailure(song) }
                    .accessibilityIdentifier("row-dismiss")
            }
        }
    }

    private var content: some View {
        let dim = waiting ? Self.waitingOpacity : 1
        return HStack(spacing: 12) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(selected ? Theme.honeyText : Theme.muted.opacity(0.45))
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            switch leading {
            case .cover:
                SongsCover(song: song, size: 44, radius: 10)
                    .opacity(dim)
            case .track:
                if tiled {
                    // A tile as tall as the title and the line under it, with the number in its middle.
                    trackNumber
                        .frame(width: Self.tileSize, height: Self.tileSize)
                        .background(tileFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .opacity(dim)
                } else {
                    SongsNumberColumn(digits: max(2, numberDigits)) { trackNumber }
                        .font(Self.numberFont)
                        .frame(minWidth: 24, alignment: .trailing)
                        .opacity(dim)
                }
            }
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                HStack(spacing: 5) {
                    Marquee(active: isCurrent) {
                        Text(song.title)
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(titleInk)
                    }
                    badge
                }
                .opacity(dim)
                // The red pill takes the subtitle's place, so the title keeps its width beside Retry and the ✕.
                if let failure = state.rowFailures[song.id]?.pill {
                    Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                        .accessibilityIdentifier("row-failure")
                } else if let values {
                    HStack(spacing: 0) {
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle + " · ").foregroundStyle(Theme.muted.opacity(0.8))
                        }
                        Text(values)
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink.opacity(0.8))
                            .fixedSize()
                    }
                    .font(Theme.font(14))
                    .lineLimit(1)
                    .opacity(dim)
                } else if let subtitle, !subtitle.isEmpty {
                    Marquee(active: isCurrent) {
                        Text(subtitle)
                            .font(leading == .track ? Self.subtitleFont : Theme.font(14))
                            // The faintest text that the veil over a cover keeps readable, in an album's list.
                            .foregroundStyle(Theme.muted.opacity(leading == .track ? CoverVeil.mutedOpacity : 0.8))
                    }
                    .opacity(dim)
                }
            }
            // The line between rows starts at the title when a tile holds the number, rather than at the number.
            .modifier(SongsSeparatorAtText(on: leading == .track && tiled))
            Spacer(minLength: 6)
            if state.keeping.contains(song.id) || state.checking.contains(song.id) || state.working.contains(.song(song.id)) || state.moving.contains(song.id) {
                ProgressView().controlSize(.small)
            }
            if state.rowFailures[song.id] != nil {
                EmptyView()
            } else if let pill {
                Pill(text: pill, tint: Theme.blueTint, textColor: Theme.blueText)
                    .opacity(dim)
            } else if leading == .track {
                trackKey.opacity(dim)
            } else if let key = song.key.flatMap(MusicKey.init) {
                SongsKeyPress(key: key, shift: shift)
                    .opacity(dim)
                    .accessibilityLabel(key.transposed(shift).longName)
                    .transition(.opacity)
            } else {
                // Analyze reads the song's key.
                SongsKeyPress.column { SongsKeyWaiting(id: song.id) }
            }
        }
        .animation(.easeOut(duration: 0.35), value: song.key)
        .frame(minHeight: leading == .track ? nil : 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        // An album's rows have no lines between them, and a little more room instead: 16 points between the tiles, with
        // no insets of the list on top (SongsAlbumSongs).
        .padding(.vertical, leading == .track ? 8 : 0)
        .background {
            if leading == .track, isCurrent {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(Theme.honey).opacity(0.1))
                    .padding(.horizontal, -6)
            }
        }
    }

    /// The key on the title's line of an album's row, with the song's length under it when the second line names the
    /// artist. The keys of every row start on the same line.
    private var trackKey: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            Group {
                if let key = song.key.flatMap(MusicKey.init) {
                    SongsKeyPress(key: key, shift: shift, size: Self.keySize, pressed: false)
                        .accessibilityLabel(key.transposed(shift).longName)
                        .transition(.opacity)
                } else {
                    // Analyze reads the song's key.
                    SongsKeyPress.column(size: Self.keySize) { SongsKeyWaiting(id: song.id) }
                }
            }
            .frame(height: Self.titleLine)
            if let widestLength {
                ZStack(alignment: .leading) {
                    Text(verbatim: widestLength).hidden()
                    if song.duration > 0 { Text(timeText(song.duration)) }
                }
                .font(Theme.font(12.5, .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(Theme.muted.opacity(CoverVeil.mutedOpacity))
                .frame(height: Self.subtitleLine)
            }
        }
        .frame(height: tiled ? Self.tileSize : nil, alignment: .top)
    }

    private var titleInk: Color {
        guard leading == .track else { return Theme.ink }
        return isCurrent ? Theme.honeyText : Theme.ink.opacity(0.94)
    }

    private var tileFill: Color {
        if isCurrent { return Color(Theme.honey).opacity(0.22) }
        return tint?.opacity(0.14) ?? Theme.fill
    }

    static let keySize: CGFloat = 15
    static let lineSpacing: CGFloat = 2
    static let subtitleFont = Theme.font(13, .medium)
    static let numberFont = Font.system(size: 12.5, weight: .medium, design: .monospaced)

    private static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
    }

    static let titleLine = rounded(16, .semibold).lineHeight
    static let subtitleLine = rounded(13, .medium).lineHeight
    /// The height of a title of 16 points over a line of 13 points, 2 points apart.
    static let tileSize = (titleLine + lineSpacing + subtitleLine).rounded()

    /// A track number with zeros in front, as wide as the list's largest number and two digits at least: 01, 02, 117.
    static func paddedNumber(_ number: Int, digits: Int) -> String {
        let text = String(number)
        return String(repeating: "0", count: max(0, max(2, digits) - text.count)) + text
    }

    /// The track number sits on a tile: in a list with tiles, or beside a second line, which is the row's subtitle or the
    /// pill that takes its place.
    private var tiled: Bool {
        numberTiles || state.rowFailures[song.id]?.pill != nil || !(subtitle ?? "").isEmpty
    }

    @ViewBuilder private var trackNumber: some View {
        if isCurrent {
            SongsPlayingBars(playing: model.player.isPlaying)
        } else {
            Text(verbatim: song.trackNumber > 0 ? Self.paddedNumber(song.trackNumber, digits: numberDigits) : "·")
                .font(Self.numberFont)
                .kerning(0.25)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // In the cover's tint, or as faint as the veil over a cover allows.
                .foregroundStyle(tint ?? Theme.muted.opacity(CoverVeil.mutedOpacity))
        }
    }

    @ViewBuilder private var badge: some View {
        if !song.isLocal {
            if state.isKept(song) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
                    .accessibilityLabel("Kept on iPhone")
            } else if state.isCached(song) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
                    .accessibilityLabel("Cached on iPhone")
            }
        }
    }
}

extension View {
    /// The long-press menu of a song row, on the rows that have one.
    @ViewBuilder func songsRowMenu(_ on: Bool, @ViewBuilder items: () -> some View) -> some View {
        if on { contextMenu(menuItems: items) } else { self }
    }

    /// Swipe right to queue; swipe left to delete the song (after the dialog), to hide it, or to keep a Mac song on the
    /// iPhone. Delete isn't a destructive role: the list would take the row away before the dialog asks.
    func songsSwipes(_ song: Song, state: SongsState) -> some View {
        songsSwipeActions(song.id, edge: .leading, state: state) {
            Button { state.enqueue([song]) } label: {
                Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .tint(SongsTints.queue)
        }
        .songsSwipeActions(song.id, state: state) {
            Button { state.askDelete([song], name: song.title, from: .song(song.id)) } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(SongsTints.remove)
            Button { state.hide(.song(song)) } label: {
                Label("Hide", systemImage: "eye.slash")
            }
            .tint(SongsTints.hide)
            Button { state.editTags(song) } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(SongsTints.edit)
            .accessibilityLabel("Edit tags")
            if case .mac = song.source, !state.isKept(song) {
                Button { state.keep(song) } label: {
                    Label("Keep on iPhone", systemImage: "arrow.down.circle")
                }
                .tint(SongsTints.keep)
            }
        }
    }

    /// Swipe buttons on a row of the songs face. While they show, the record and the glass button at the bottom right
    /// fade out, since a row at their height would have its buttons under them. A row that goes away with its buttons
    /// open counts as closed.
    func songsSwipeActions(_ id: String, edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, state: SongsState,
                           @ViewBuilder content: () -> some View) -> some View {
        let key = "\(id)|\(edge == .leading ? "leading" : "trailing")"
        return swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content) { shown in
            state.swipesShown(key, shown)
        }
        .onDisappear { state.swipesShown(key, false) }
    }
}

/// Starts the line between rows of a list at the leading edge of this view.
private struct SongsSeparatorAtText: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content.alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        } else {
            content
        }
    }
}

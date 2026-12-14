import SwiftUI
import UIKit

/// The page that the notes screen shows and how many it has, which the page and the pager in the status row share.
@MainActor @Observable
final class NotesPager {
    var page = 0
    var count = 1
    /// Moves the song to the first bar of a page, which turns the pages to it, as the Mac's page buttons do.
    @ObservationIgnored var go: (Int) -> Void = { _ in }
}

/// The notes of one instrument in the record's place: the view switch and Save As at the top, a page of tab, sheet
/// music, chords or the piano roll, and the instrument, the key, the tempo, the capo and the pages at the bottom. On an
/// iPhone held sideways it fills the screen with a close button and a play button of its own (`full`).
struct NotesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.padPlayer) private var pad
    let ui: PlayerUI
    let sheet: NotesSheet
    var full = false
    @State private var book: NotesBook?
    @State private var pager = NotesPager()
    /// The width of the card: a narrow one puts the pages beside the gestures, under the key, the tempo and the capo.
    @State private var width: CGFloat = 400

    var body: some View {
        let player = model.player
        Group {
            if let book, book.sheet == sheet {
                content(book)
            } else {
                Color.clear
            }
        }
        .task(id: sheet) {
            let book = NotesBook(sheet: sheet, song: player.song, duration: player.duration > 0 ? player.duration : player.song?.duration ?? 0,
                                 loop: player.loop)
            book.follow(shift: player.semitones, relative: ui.relative)
            self.book = book
            await book.loadGrid(file: player.song.flatMap { model.fileOnPhone(of: $0) }, mock: PlayerTestHooks.active)
        }
        .onChange(of: player.semitones) { book?.follow(shift: player.semitones, relative: ui.relative) }
        .onChange(of: ui.relative) { book?.follow(shift: player.semitones, relative: ui.relative) }
        .onChange(of: player.song?.key) { book?.follow(song: player.song) }
    }

    private var metrics: NotesMetrics { NotesMetrics(pad: pad != nil, full: full) }

    /// Whether the notes fill the screen: on an iPhone held sideways, where the player face's own layout has no room.
    static func fills(pad: PadPlayer?, size: CGSize) -> Bool { pad == nil && size.width > size.height }

    @ViewBuilder private func content(_ book: NotesBook) -> some View {
        let metrics = metrics
        let shape = RoundedRectangle(cornerRadius: metrics.corner, style: .continuous)
        VStack(spacing: 0) {
            NotesTopBar(ui: ui, book: book, full: full)
                .padding(.horizontal, metrics.inset)
                .padding(.top, metrics.inset)
                .padding(.bottom, 6)
            page(book)
                .padding(.horizontal, 4)
            NotesStatusRow(book: book, pager: pager, full: full, narrow: width < 600)
                .padding(.horizontal, metrics.inset)
                .padding(.top, 6)
                .padding(.bottom, metrics.inset - 6)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(NotesCard(shape: shape, paper: NotesColors.paper(scheme), full: full))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notes")
    }

    @ViewBuilder private func page(_ book: NotesBook) -> some View {
        Group {
            if book.sheet.notes.isEmpty, book.view != .chords {
                NotesEmptyCard(title: "No notes to transcribe")
            } else {
                switch book.view {
                case .tab: NotesPages(book: book, view: .tab, scale: metrics.scale, pager: pager)
                case .sheet: NotesPages(book: book, view: .sheet, scale: metrics.scale, pager: pager)
                case .chords: NotesChords(book: book, scale: metrics.scale, pager: pager)
                case .roll: NotesRoll(book: book, pager: pager)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// The drawn notes as one element for VoiceOver and the UI tests, named by the view and the page that shows.
    func notesPageElement(_ view: NotesScreenView, pager: NotesPager) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel("Notes")
            .accessibilityValue(view == .roll ? view.name : "\(view.name), page \(pager.page + 1) of \(pager.count)")
            .accessibilityIdentifier("notesPage")
    }
}

/// The paper under the notes: a card with a thin line, or the whole screen behind the notch and the home indicator on
/// an iPhone held sideways, where the notes keep to the safe area.
private struct NotesCard: ViewModifier {
    let shape: RoundedRectangle
    let paper: Color
    let full: Bool

    func body(content: Content) -> some View {
        if full {
            content.background(paper.ignoresSafeArea())
        } else {
            content
                .background(paper, in: shape)
                .overlay(shape.strokeBorder(Theme.cardLine, lineWidth: 1))
                .clipShape(shape)
        }
    }
}

/// Sizes of the notes screen on an iPhone, on an iPad and on an iPhone held sideways.
struct NotesMetrics {
    let pad: Bool
    let full: Bool

    /// How much larger than the Mac's window the page is drawn: a phone's points are smaller than a Mac's, and an
    /// iPad sits further away than a phone in the hand.
    var scale: CGFloat { pad ? 1.3 : full ? 1.05 : 1.12 }
    var corner: CGFloat { pad ? 30 : full ? 0 : 16 }
    var inset: CGFloat { pad ? 16 : 12 }
}

/// The colours of the notes page, the same as the Mac's notes window on its paper: the ink of the web remote and the
/// card under it.
enum NotesColors {
    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1, green: 0.969, blue: 0.961) : Color(red: 0.129, green: 0.078, blue: 0.102)
    }

    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.125, green: 0.114, blue: 0.118) : Color(red: 1, green: 0.992, blue: 0.988)
    }
}

/// The views in a capsule, like the Mac's, and Save As. Sideways, the close button and the song come first.
private struct NotesTopBar: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let book: NotesBook
    let full: Bool

    var body: some View {
        HStack(spacing: 10) {
            if full {
                GlassRoundButton(systemImage: "xmark", label: "Close notes") {
                    withAnimation(.snappy(duration: 0.3)) { ui.notes = nil }
                }
                .accessibilityIdentifier("notesClose")
                VStack(alignment: .leading, spacing: 1) {
                    Text(book.title)
                        .font(Theme.font(15, .bold))
                        .foregroundStyle(Theme.ink)
                    Text([book.sheet.stem.name, book.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(Theme.muted)
                }
                .lineLimit(1)
                .frame(minWidth: 80, alignment: .leading)
                .layoutPriority(-1)
            }
            NotesViewSwitch(book: book)
            Spacer(minLength: 0)
            NotesSaveMenu(book: book)
        }
    }
}

/// Tab, Sheet, Chords and Piano roll in a capsule, the picked one on a darker fill.
private struct NotesViewSwitch: View {
    let book: NotesBook

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NotesScreenView.offered(for: book.sheet.stem)) { option in
                Button {
                    guard book.view != option else { return }
                    Haptics.tick()
                    withAnimation(.snappy(duration: 0.2)) { book.view = option }
                } label: {
                    Text(option.name)
                        .font(Theme.font(12.5, .heavy))
                        .foregroundStyle(option == book.view ? Theme.ink : Theme.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(Theme.ink.opacity(option == book.view ? 0.13 : 0)))
                        .contentShape(Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == book.view ? .isSelected : [])
                .accessibilityIdentifier("notesView-\(option.rawValue)")
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.ink.opacity(0.06)))
    }
}

/// Save As: the notes as MusicXML, MIDI, text tab or PDF, handed to the share sheet, which also saves to Files, and the
/// text tab copied. A narrow screen shows the save glyph alone.
private struct NotesSaveMenu: View {
    let book: NotesBook

    var body: some View {
        Menu {
            Section("Save the notes as") {
                ForEach(NotesExport.offered(tab: book.hasTab)) { format in
                    Button(format.name) { share(format) }
                        .accessibilityIdentifier("notesSave-\(format.rawValue)")
                }
            }
            if book.hasTab {
                Button("Copy Text Tab", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = book.fullScore.textTab
                    Haptics.tap()
                }
                .accessibilityIdentifier("notesCopyTab")
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                Text("Save As…")
                    .font(Theme.font(12.5, .heavy))
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Capsule().fill(Theme.ink.opacity(0.08)))
                    .fixedSize()
                // Not the share glyph, which the song's Share button above uses for the song's audio.
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.ink.opacity(0.08)))
            }
            .foregroundStyle(Theme.ink)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Save As")
        .accessibilityIdentifier("notesSave")
    }

    private func share(_ format: NotesExport) {
        do {
            let url = try book.write(format)
            Haptics.tap()
            ShareSheet.present([url])
        } catch {
            Haptics.tick()
        }
    }
}

/// The instrument, the key with the arrows that move it a semitone, the tempo, the capo for tab and chords, the loop
/// and the play button sideways, and the pages. Under them, the gestures of the page; on a narrow card the pages sit
/// beside the gestures, since a phone held upright has no room for them in the first row.
private struct NotesStatusRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let book: NotesBook
    let pager: NotesPager
    let full: Bool
    let narrow: Bool

    var body: some View {
        let player = model.player
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if full {
                    Button { player.togglePlay() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 36, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier("notesPlay")
                    .padding(.trailing, 4)
                }
                ViewThatFits(in: .horizontal) {
                    state(instrument: true).fixedSize()
                    state(instrument: false).fixedSize()
                    // The last choice of ViewThatFits shows even when it doesn't fit, so it shrinks its text instead
                    // of widening the card past the screen.
                    state(instrument: false)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 6)
                if full, player.loop != nil {
                    loopPill.padding(.trailing, 8)
                }
                if !narrow, book.view != .roll { NotesPagerControl(pager: pager) }
            }
            .frame(height: 30)
            HStack(spacing: 8) {
                NotesHints(view: book.view)
                if narrow, book.view != .roll { NotesPagerControl(pager: pager).fixedSize() }
            }
            .frame(minHeight: 22)
        }
        .font(Theme.font(12.5, .heavy))
        .monospacedDigit()
        .foregroundStyle(Theme.ink.opacity(0.85))
    }

    private func state(instrument: Bool) -> some View {
        HStack(spacing: 0) {
            if instrument {
                Text(book.sheet.stem.name)
                    .foregroundStyle(Theme.muted)
                    .padding(.trailing, 10)
                    .fixedSize()
            }
            if book.key != nil {
                item(first: !instrument) { NotesKeyControl(book: book) }
            }
            item(first: !instrument && book.key == nil) { tempo }
            if book.hasTab, book.view == .tab || book.view == .chords {
                item { NotesCapoControl(book: book) }
            }
        }
    }

    /// The tempo at the speed that plays, with the speed after it while it is changed, as in the Mac's status bar.
    private var tempo: some View {
        let speed = model.player.speed
        return HStack(spacing: 4) {
            Text("\(Int((book.bpm * speed).rounded())) BPM")
            if abs(speed - 1) > 0.004 {
                let percent = Int(((speed - 1) * 100).rounded())
                Text(percent < 0 ? "−\(-percent)%" : "+\(percent)%")
                    .foregroundStyle(speed < 1 ? Theme.slowerText : Theme.fasterText)
            }
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notesTempo")
    }

    /// An item of the row after a hairline that parts it from the one before, as the Mac's status bar parts them.
    private func item(first: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0) {
            if !first { Capsule().fill(Theme.ink.opacity(0.09)).frame(width: 1, height: 16) }
            content()
        }
        .frame(maxHeight: .infinity)
    }

    private var loopPill: some View {
        HStack(spacing: 6) {
            Text("Loop")
            Button {
                model.player.setLoop(nil)
                Haptics.tick()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Theme.ink.opacity(0.1)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear loop")
            .accessibilityIdentifier("notesClearLoop")
        }
        .foregroundStyle(NotesAccent.color(scheme))
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .background(Capsule().fill(NotesAccent.color(scheme).opacity(0.12)))
    }
}

/// The key that plays, with the shift in the accent, between arrows that move it a semitone through the player's key
/// change, so the song and the notes change together.
private struct NotesKeyControl: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let book: NotesBook

    var body: some View {
        let player = model.player
        HStack(spacing: 0) {
            arrow("chevron.left", label: "Semitone down", identifier: "notesKeyDown") { player.setSemitones(player.semitones - 1) }
                .disabled(player.semitones <= -12)
            HStack(spacing: 4) {
                if let shown = book.shownKey { Text(shown.name) }
                if book.shift != 0 {
                    Text(FifthsRing.label(ofShift: book.shift)).foregroundStyle(NotesAccent.color(scheme))
                }
            }
            .contentTransition(.numericText())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("notesKey")
            arrow("chevron.right", label: "Semitone up", identifier: "notesKeyUp") { player.setSemitones(player.semitones + 1) }
                .disabled(player.semitones >= 12)
        }
        .animation(.snappy(duration: 0.2), value: book.shift)
    }

    private func arrow(_ symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Theme.ink.opacity(0.6))
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// The capo for the tab and the chords, with round buttons that move it a fret down or up, as in the Mac's status bar.
private struct NotesCapoControl: View {
    let book: NotesBook

    var body: some View {
        HStack(spacing: 5) {
            step("minus", label: "Capo down", by: -1).disabled(book.capo == 0)
            Text(book.capo == 0 ? "No capo" : "Capo \(book.capo)")
                .foregroundStyle(book.capo == 0 ? Theme.muted : Theme.ink.opacity(0.85))
                .contentTransition(.numericText(value: Double(book.capo)))
                .accessibilityIdentifier("notesCapo")
            step("plus", label: "Capo up", by: 1).disabled(book.capo >= NotesCapoStore.highest)
        }
        .padding(.horizontal, 8)
        .animation(.snappy(duration: 0.2), value: book.capo)
    }

    private func step(_ symbol: String, label: String, by amount: Int) -> some View {
        Button {
            Haptics.tick()
            book.capo = max(0, min(NotesCapoStore.highest, book.capo + amount))
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .heavy))
                .foregroundStyle(Theme.ink)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.ink.opacity(0.08)))
                .frame(width: 26, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(amount < 0 ? "notesCapoDown" : "notesCapoUp")
    }
}

/// "1 of 3" between the chevrons that turn the pages.
private struct NotesPagerControl: View {
    let pager: NotesPager

    var body: some View {
        HStack(spacing: 0) {
            chevron("chevron.left", label: "Previous page", identifier: "notesPreviousPage", to: pager.page - 1)
                .disabled(pager.page <= 0)
            Text("\(pager.page + 1) of \(pager.count)")
                .contentTransition(.numericText())
                .fixedSize()
                .accessibilityIdentifier("notesPageNumber")
            chevron("chevron.right", label: "Next page", identifier: "notesNextPage", to: pager.page + 1)
                .disabled(pager.page >= pager.count - 1)
        }
        .animation(.snappy(duration: 0.2), value: pager.page)
        .opacity(pager.count > 1 ? 1 : 0.5)
    }

    private func chevron(_ symbol: String, label: String, identifier: String, to page: Int) -> some View {
        Button {
            Haptics.tick()
            pager.go(page)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(Theme.ink.opacity(0.7))
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// The gestures of the page, faint under the status row, as the Mac's key hints are under its notes.
private struct NotesHints: View {
    let view: NotesScreenView

    var body: some View {
        // The piano roll scrolls with the song and has no pages to turn, and the chords take no loop.
        let all = [("tap", "play from here"), ("hold, then slide", "loop a part"), ("swipe", "turn the page")]
            .filter { view != .roll || $0.0 != "swipe" }
            .filter { view != .chords || $0.0 != "hold, then slide" }
        ViewThatFits(in: .horizontal) {
            hints(all)
            hints(Array(all.prefix(2)))
            hints(Array(all.prefix(1)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func hints(_ list: [(String, String)]) -> some View {
        HStack(spacing: 12) {
            ForEach(list, id: \.1) { gesture, action in
                HStack(spacing: 4) {
                    Text(gesture).font(Theme.font(10.5, .heavy))
                    Text(action).font(Theme.font(10.5, .medium))
                }
                .fixedSize()
            }
        }
        .foregroundStyle(Theme.muted.opacity(0.7))
    }
}

/// A card in the middle of the page, for a page without notes.
struct NotesEmptyCard: View {
    let title: String
    var pill: String? = nil
    var working = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if working { ProgressView().controlSize(.small) }
                Text(title)
                    .font(Theme.font(15, .bold))
                    .foregroundStyle(Theme.muted)
            }
            if let pill {
                Pill(text: pill, tint: Theme.fill, textColor: Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notesEmpty")
    }
}

/// Lets an iPhone turn sideways while the notes show, where they fill the screen.
@MainActor
enum NotesOrientation {
    private(set) static var showing = false

    static func shown(_ on: Bool) {
        guard showing != on else { return }
        showing = on
        OrientationLock.update()
    }
}

import GameController
import PhotosUI
import SwiftUI
import UIKit

/// A row of the Edit sheet's inspector: the field's name in a column on the left, its value beside it, and a menu that
/// picks a value on the right where the field has one.
struct TagInspectorField: View {
    /// Wide enough for "Album", the longest name, so every value starts at the same place.
    static let nameWidth: CGFloat = 52
    /// The suggested value in an empty field, lighter than the names of the fields so it doesn't read as a value.
    static let dimmed = 0.7

    let name: String
    @Binding var text: String
    var placeholder = ""
    var numeric = false
    var disabled = false
    var identifier: String
    /// Completes from the library's artists while typing.
    var completes = false
    /// Gives the field the focus, for a tap on its name.
    var focus: () -> Void = {}
    /// The view at the end of the row, given the width that is left beside the typed text.
    var trailing: ((CGFloat) -> AnyView)?
    /// The surest suggested value, dimmed where the value goes while the field is empty.
    var suggestion: String?
    /// Writes the suggestion into the field, for its Use pill.
    var use: () -> Void = {}
    /// Every suggested value, for the menu of the split pill and of the tag icon.
    var alternatives: [TagSuggest.Alternative] = []
    /// Writes a value picked from that menu.
    var pick: (String) -> Void = { _ in }
    /// Cleans up the field with the language model, for the magic button at its end. Nil hides the button.
    var magic: (() -> Void)?
    /// The language model cleans up the field now.
    var magicking = false
    /// The text that a cleanup replaced, shown muted under the field until the sheet is saved or closed, also while
    /// the field is edited.
    var original: String?
    /// Puts the original back, for the arrow that takes the magic button's place after a cleanup.
    var restore: (() -> Void)?
    @State private var width: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(name)
                .font(Theme.font(14))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .frame(width: Self.nameWidth, height: 38, alignment: .leading)
                // The tap sits on a view behind the name, so the name stays plain text for VoiceOver.
                .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: focus) }
            HStack(spacing: 8) {
                TextField(name, text: $text, prompt: prompt)
                    .font(Theme.font(16))
                    .foregroundStyle(Theme.ink)
                    .keyboardType(numeric ? .numberPad : .default)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .completesArtists(completes)
                    .submitLabel(.next)
                    .disabled(disabled)
                    .accessibilityIdentifier(identifier)
                    .accessibilityLabel(name)
                    .frame(maxWidth: .infinity, minHeight: 38)
                controls
                if let original, let restore {
                    MagicButton(label: MagicButton.restoreHelp(name), symbol: "arrow.uturn.backward", identifier: "tag-restore", disabled: disabled,
                                action: restore)
                        .accessibilityValue(original)
                } else if let magic {
                    MagicButton(label: "Clean up this \(name.lowercased())", working: magicking, disabled: disabled, action: magic)
                }
                if let trailing { trailing(room) }
            }
            .padding(.bottom, original == nil ? 0 : 20)
            .overlay(alignment: .bottomLeading) {
                // Under the typed text, where it stays while the field is edited, to type from it.
                if let original { TagOriginalText(original: original, name: name).padding(.bottom, 4) }
            }
        }
        .opacity(disabled ? 0.5 : 1)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var controls: TagSuggestControls {
        TagSuggestControls(name: name, identifier: identifier, current: text.trimmed, inline: inline, alternatives: alternatives,
                           disabled: disabled, use: use, pick: pick)
    }

    /// The suggestion goes where the value goes while there is nothing typed and no placeholder like Mixed.
    private var inline: Bool { suggestion != nil && text.isEmpty && placeholder.isEmpty }

    private var prompt: Text {
        if inline, let suggestion { return Text(suggestion).foregroundStyle(Theme.muted.opacity(Self.dimmed)) }
        return Text(placeholder).foregroundStyle(Theme.muted.opacity(0.45))
    }

    /// The width beside the name, the typed text and the suggestion's controls, or the dimmed text while nothing is typed.
    private var room: CGFloat {
        guard width > 0 else { return 0 }
        let shown = text.isEmpty ? (inline ? suggestion ?? "" : placeholder) : text
        let font = UIFont.systemFont(ofSize: 16).rounded
        return width - Self.nameWidth - 16 - (shown as NSString).size(withAttributes: [.font: font]).width - controls.width
    }
}

/// The text that a cleanup replaced in a field, muted under it, until the sheet is saved or closed.
struct TagOriginalText: View {
    let original: String
    /// The field's name, for VoiceOver.
    let name: String

    var body: some View {
        Text(original.isEmpty ? "Empty" : original)
            .font(Theme.font(13))
            .foregroundStyle(Theme.muted.opacity(0.85))
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityLabel("Original \(name.lowercased())")
            .accessibilityValue(original)
            .accessibilityIdentifier("tag-original")
    }
}

/// The wand at the end of a field, and in the toolbar, that cleans up titles and artists with the language model. A
/// spinner takes its place while the model answers. After a cleanup changed the field, an arrow takes its place and
/// puts back the text from before.
struct MagicButton: View {
    static let width: CGFloat = 28

    /// The label of a field's wand, also its tooltip under a pointer on iPad.
    static func help(_ field: TagField) -> String {
        "Clean up this \(field.name.lowercased())"
    }

    /// The label of the wand that cleans up every song's title.
    static let allHelp = "Clean up the titles of every song"

    /// The label of the arrow that puts back what a cleanup replaced.
    static func restoreHelp(_ name: String) -> String {
        "Restore the original \(name.lowercased())"
    }

    let label: String
    var working = false
    var symbol = "wand.and.sparkles"
    var identifier = "tag-magic"
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if working {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(width: Self.width, height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled || working)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// What a field offers of its suggested values, at its end. An empty field shows the surest value dimmed with a Use pill,
/// split by a chevron that opens the menu of every suggested value when the sources give more than one. A field that
/// holds a value shows only a tag icon for that menu, when a source gives another value.
struct TagSuggestControls: View {
    let name: String
    let identifier: String
    /// The field's value, which the menu ticks.
    let current: String
    /// The surest value is dimmed in the empty field.
    let inline: Bool
    let alternatives: [TagSuggest.Alternative]
    var disabled = false
    let use: () -> Void
    let pick: (String) -> Void

    private var split: Bool { inline && alternatives.count > 1 }
    private var tag: Bool { !inline && alternatives.contains { $0.text != current } }

    /// The width that the controls take at the end of the field, with the space before them.
    var width: CGFloat { inline ? (split ? 96 : 58) : tag ? 40 : 0 }

    var body: some View {
        if inline {
            HStack(spacing: 0) {
                Button {
                    use()
                    Haptics.tap()
                } label: {
                    Text("Use")
                        .font(Theme.font(14, .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.leading, 12)
                        .padding(.trailing, split ? 9 : 12)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(identifier)-use")
                .accessibilityLabel("Use the suggested \(name.lowercased())")
                if split {
                    Rectangle()
                        .fill(Theme.muted.opacity(0.3))
                        .frame(width: 1, height: 14)
                    Menu { items } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .padding(.leading, 8)
                            .padding(.trailing, 11)
                            .frame(height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("\(identifier)-more")
                    .accessibilityLabel("More suggested values")
                }
            }
            .background(Theme.fill, in: Capsule())
            .padding(.vertical, 5)
            .disabled(disabled)
        } else if tag {
            Menu { items } label: {
                Image(systemName: "tag")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 32, height: 38)
                    .contentShape(Rectangle())
            }
            .disabled(disabled)
            .accessibilityIdentifier("\(identifier)-suggestions")
            .accessibilityLabel("Suggested values")
        }
    }

    /// One item for each value, with the names of its sources under it, and a checkmark on the field's value.
    @ViewBuilder private var items: some View {
        ForEach(alternatives) { alternative in
            Toggle(isOn: Binding(get: { alternative.text == current }, set: { _ in
                pick(alternative.text)
                Haptics.tap()
            })) {
                Text(alternative.text)
                Text(alternative.sourceNames)
            }
        }
    }
}

/// The Year row of the Edit sheet: the year, picked from the wheel that a tap opens under the row. None, the wheel's
/// first row, removes the year.
struct TagYearField: View {
    let name: String
    /// The year, or empty for none.
    @Binding var year: String
    /// Songs whose years differ, shown as Mixed until a year is picked.
    var mixed = false
    var disabled = false
    var identifier: String
    /// The surest suggested year, dimmed where the year goes while there is none.
    var suggestion: String?
    var use: () -> Void = {}
    var alternatives: [TagSuggest.Alternative] = []
    var pick: (String) -> Void = { _ in }
    @Binding var open: Bool
    /// Ends the typing in a text field, which would keep the keyboard over the wheel.
    var opening: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Text(name)
                    .font(Theme.font(14))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .frame(width: TagInspectorField.nameWidth, height: 38, alignment: .leading)
                    .accessibilityHidden(true)
                HStack(spacing: 8) {
                    Button {
                        if !open { opening() }
                        withAnimation(.snappy(duration: 0.25)) { open.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Text(shown)
                                .font(Theme.font(16))
                                .foregroundStyle(year.isEmpty ? Theme.muted.opacity(inline ? TagInspectorField.dimmed : 0.45) : Theme.ink)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.muted.opacity(0.6))
                        }
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                    .accessibilityIdentifier(identifier)
                    .accessibilityLabel(name)
                    .accessibilityValue(year.isEmpty ? (mixed ? "Mixed" : "None") : year)
                    TagSuggestControls(name: name, identifier: identifier, current: year, inline: inline, alternatives: alternatives,
                                       disabled: disabled, use: use, pick: pick)
                }
            }
            if open, !disabled {
                Picker(name, selection: $year) {
                    Text("None").tag("")
                    ForEach(TagEdit.pickableYears(with: year), id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(height: 150)
                .accessibilityIdentifier("\(identifier)-wheel")
                .transition(.opacity)
            }
        }
        .opacity(disabled ? 0.5 : 1)
    }

    /// The suggestion goes where the year goes while there is no year and the songs don't differ.
    private var inline: Bool { suggestion != nil && year.isEmpty && !mixed }

    private var shown: String {
        if !year.isEmpty { return year }
        if inline, let suggestion { return suggestion }
        return mixed ? "Mixed" : "None"
    }
}

private extension UIFont {
    var rounded: UIFont {
        fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: pointSize) } ?? self
    }
}

/// Open in for the songs of the Edit sheet: the song, its album and its artist, or the album and its artist, on other
/// sites. A row near the end, since it's rarely what the sheet is opened for.
struct TagOpenInRow: View {
    let sections: [OpenInSection]

    var body: some View {
        Menu {
            OpenInMenuSections(sections: sections)
        } label: {
            HStack {
                Text("Open in")
                    .font(Theme.font(15))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 38)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("tag-open-in")
    }
}

/// The Release menu at the end of the Album field: Album, Single or Live for the songs, with the pick's icon, and its
/// name while the field has room for it beside the text. Mixed while the songs differ. The songs of a playlist show
/// Playlist in its place, which can't be changed.
struct TagReleaseMenu: View {
    let current: AlbumShelfMark?
    /// The menu acts on one song, so its shelf is named "Single" rather than "Singles".
    let one: Bool
    /// The width beside the field's text, which decides whether the menu's name fits beside its icon.
    var room: CGFloat = .infinity
    var playlist = false
    let pick: (AlbumShelfMark) -> Void

    var body: some View {
        if playlist { playlistMark } else { menu }
    }

    /// Playlist, drawn as a value rather than a button since there is nothing to pick.
    private var playlistMark: some View {
        let labelled = room >= Self.labelledWidth(one: one) + 8
        return HStack(spacing: 5) {
            Image(systemName: AlbumShelfMark.playlistSymbol)
                .font(.system(size: 12, weight: .semibold))
            if labelled {
                Text(AlbumShelfMark.playlistTitle).font(Theme.font(13, .semibold))
            }
        }
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, labelled ? 10 : 8)
        .frame(minWidth: 30, minHeight: 28)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Release")
        .accessibilityValue(AlbumShelfMark.playlistTitle)
        .accessibilityIdentifier("album-shelf")
    }

    private var menu: some View {
        let name = current.map { $0.title(one: one) } ?? "Mixed"
        let labelled = room >= Self.labelledWidth(one: one) + 8
        return Menu {
            Picker("Release", selection: Binding(get: { current }, set: { mark in
                guard let mark else { return }
                Haptics.tap()
                pick(mark)
            })) {
                ForEach(AlbumShelfMark.menu, id: \.self) { mark in
                    Label(mark.title(one: one), systemImage: mark.symbol).tag(AlbumShelfMark?.some(mark))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: current?.symbol ?? AlbumShelfMark.mixedSymbol)
                    .font(.system(size: 12, weight: .semibold))
                if labelled {
                    Text(name).font(Theme.font(13, .semibold))
                }
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, labelled ? 10 : 8)
            .frame(minWidth: 30, minHeight: 28)
            .background(Theme.fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Release")
        .accessibilityValue(name)
        .accessibilityIdentifier("album-shelf")
    }

    /// The menu's width with its name, for the widest name it can show.
    static func labelledWidth(one: Bool) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13, weight: .semibold).rounded
        let widest = ["Album", "Live", "Mixed", AlbumShelfMark.playlistTitle, one ? "Single" : "Singles"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 40
        return 20 + 14 + 5 + widest.rounded(.up)
    }
}

/// The cover of the songs that a sheet edits: a new one comes from the camera, the photos, the clipboard or a drop. An
/// album whose songs carry several covers opens them in the cover flow instead (`AlbumCoverPicker`).
struct TagCoverTile: View {
    let song: Song?
    /// A new cover that isn't saved yet, or empty data for a removed one.
    let pending: Data?
    /// The cover picked among several, which the album shows after the next save.
    var picked: UIImage?
    var size: CGFloat = 96
    /// A small photo badge on the corner, which says the cover can be changed where the tile is small.
    var badge = false
    /// The shown cover can be removed.
    var removable = true
    /// Opens the album's covers, when there are several.
    var choose: (() -> Void)?
    let set: (Data) -> Void
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let choose {
                Button(action: choose) { tile }
                    .accessibilityLabel("Album cover")
            } else {
                CoverSourceMenu(removable: removable && shown != nil, set: set) { tile }
                    .accessibilityLabel("Cover")
            }
        }
        .buttonStyle(.plain)
        // The badge sits outside the menu, which clips its label to the tile.
        .overlay(alignment: .bottomTrailing) {
            if badge {
                Image(systemName: choose == nil ? "photo" : "photo.stack")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 20, height: 20)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.separator))
                    .offset(x: 5, y: 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("tag-cover")
        .dropDestination(for: Data.self) { items, _ in
            guard let jpeg = items.lazy.compactMap(TagEdit.cover(from:)).first else { return false }
            set(jpeg)
            return true
        }
        .task(id: "\(song?.id ?? "")|\(song?.coverID ?? "")|\(model.coverEdits)") {
            guard let song else { return }
            image = await model.artwork.thumbnail(for: song)
        }
    }

    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill)
            if let shown {
                Image(uiImage: shown).resizable().scaledToFill()
            } else {
                Image(systemName: badge ? "music.note" : "photo.badge.plus").font(.system(size: size * 0.3)).foregroundStyle(Theme.muted.opacity(0.6))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: badge ? 9 : 10, style: .continuous))
    }

    private var shown: UIImage? {
        if let pending { return pending.isEmpty ? nil : UIImage(data: pending) }
        return picked ?? image
    }
}

/// The menu of the places that a new cover comes from: the camera, the photos and the clipboard.
struct CoverSourceMenu<Label: View>: View {
    /// There is a cover to remove.
    let removable: Bool
    /// The new cover as JPEG, or empty data to remove the cover.
    let set: (Data) -> Void
    @ViewBuilder let label: () -> Label
    @State private var picking = false
    @State private var photo: PhotosPickerItem?
    @State private var camera = false

    var body: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take Photo", systemImage: "camera") { camera = true }
            }
            Button("Choose Photo", systemImage: "photo") { picking = true }
            Button("Paste Image", systemImage: "doc.on.clipboard") { paste() }
                .disabled(!UIPasteboard.general.hasImages)
            if removable {
                Button("Remove Cover", systemImage: "trash", role: .destructive) { set(Data()) }
            }
        } label: {
            label()
        }
        .menuStyle(.button)
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = TagEdit.cover(from: data) { set(jpeg) }
                photo = nil
            }
        }
        .sheet(isPresented: $camera) {
            CameraPicker { data in if let jpeg = TagEdit.cover(from: data) { set(jpeg) } }.ignoresSafeArea()
        }
    }

    private func paste() {
        guard let data = UIPasteboard.general.image?.pngData(), let jpeg = TagEdit.cover(from: data) else { return }
        set(jpeg)
    }
}

/// The camera, for Take Photo.
struct CameraPicker: UIViewControllerRepresentable {
    let taken: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: UIImagePickerController, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) { parent.taken(data) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) { parent.dismiss() }
    }
}

/// A row of key hints, as the HUD and the library show them.
struct TagKeyHints: View {
    let hints: [(key: String, text: String)]

    var body: some View {
        FlowHints(hints: hints)
            .font(Theme.font(12))
            .foregroundStyle(Theme.muted)
    }

    private struct FlowHints: View {
        let hints: [(key: String, text: String)]
        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { items }
                VStack(alignment: .leading, spacing: 4) { items }
            }
        }

        @ViewBuilder private var items: some View {
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                HStack(spacing: 4) {
                    // ↩ draws as an emoji unless it asks for its text form.
                    Text(hint.key.replacingOccurrences(of: "↩", with: "↩\u{FE0E}")).fontWeight(.semibold).foregroundStyle(Theme.ink)
                    Text(hint.text)
                }
            }
        }
    }

    /// A hardware keyboard is connected, so its keys are worth showing.
    static var keyboard: Bool { GCKeyboard.coalesced != nil }
}

extension Notification.Name {
    /// The iPhone was shaken, which undoes the last tag edit.
    static let muskeyShake = Notification.Name("com.lowtechguys.Muskey.shake")
}

extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .muskeyShake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

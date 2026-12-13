import GameController
import PhotosUI
import SwiftUI
import UIKit

/// A large field of the Edit sheet, with its name small inside its top edge, so a field that is empty or "Mixed" still
/// says what it holds.
struct TagFieldBox: View {
    let name: String
    @Binding var text: String
    var placeholder = ""
    var numeric = false
    var disabled = false
    var identifier: String
    /// Completes from the library's artists while typing.
    var completes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .font(Theme.font(11, .semibold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .lineLimit(1)
            TextField(name, text: $text, prompt: Text(placeholder).foregroundStyle(Theme.muted.opacity(0.45)))
                .font(Theme.font(17, .medium))
                .foregroundStyle(Theme.ink)
                .keyboardType(numeric ? .numberPad : .default)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .completesArtists(completes)
                .submitLabel(.next)
                .disabled(disabled)
                .accessibilityIdentifier(identifier)
                .accessibilityLabel(name)
        }
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(disabled ? 0.5 : 1)
    }
}

/// The suggestions of TagSuggest, one row each: the values that it fills, where they come from under them, and Use,
/// which fills them in.
struct TagSuggestionRows: View {
    let suggestions: [TagSuggest.Suggestion]
    let fields: [TagField]
    let accept: (TagSuggest.Suggestion) -> Void

    static func source(_ source: TagSuggest.Suggestion.Source) -> String {
        switch source {
        case .fileName: "File name"
        case .page: "Web page"
        case .noiseblend: "Noiseblend"
        }
    }

    /// The values with dots between them, broken over two lines only between values: no-break spaces keep a short
    /// value whole and each dot on the line of the value before it.
    static func line(_ values: [String]) -> String {
        values.map { $0.count <= 24 ? $0.replacingOccurrences(of: " ", with: "\u{00A0}") : $0 }.joined(separator: "\u{00A0}· ")
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                Button { accept(suggestion) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.line(fields.compactMap { field in field.text(in: suggestion.change)?.nonEmpty(field) }))
                                .font(Theme.font(16, .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(Self.source(suggestion.source))
                                .font(Theme.font(13, .medium))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text("Use")
                            .font(Theme.font(15, .semibold))
                            .foregroundStyle(Theme.honeyText)
                            .padding(.horizontal, 16)
                            .frame(height: 32)
                            .background(Theme.honeyTint, in: Capsule())
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 10)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tag-chip-\(index)")
                .accessibilityLabel("Use tags from \(Self.source(suggestion.source))")
            }
        }
    }
}

/// Open in for the songs of the Edit sheet: the song, its album and its artist, or the album and its artist, on other
/// sites. A row near the end, since it's rarely what the sheet is opened for.
struct TagOpenInRow: View {
    let subjects: [LinkSubject]

    var body: some View {
        let sections = OpenIn.sections(subjects)
        if !sections.isEmpty {
            Menu {
                OpenInMenuSections(sections: sections)
            } label: {
                HStack {
                    Text("Open in")
                        .font(Theme.font(16, .medium))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityIdentifier("tag-open-in")
        }
    }
}

/// Singles and Live as values of the Album field, which move songs to that shelf of their artist. A picked pill takes
/// them off again. `label` names the field beside the pills where no Album field is next to them.
struct ShelfChips: View {
    var label = false
    let picked: (AlbumShelf) -> Bool
    let toggle: (AlbumShelf) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if label {
                Text("Album")
                    .font(Theme.font(12, .semibold))
                    .foregroundStyle(Theme.muted)
            }
            ForEach(AlbumShelf.allCases, id: \.self) { shelf in
                let on = picked(shelf)
                Button {
                    Haptics.tap()
                    toggle(shelf)
                } label: {
                    Text(shelf.title)
                        .font(Theme.font(14, .semibold))
                        .foregroundStyle(on ? Theme.ink : Theme.muted)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(on ? Theme.honeyTint : Theme.fill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Album: \(shelf.title)")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("tag-shelf-\(shelf.rawValue)")
            }
        }
    }
}

/// Single, Live or Album for the only song of an album, in place of `ShelfChips`: Single and Live put the song on that
/// shelf of its artist and keep its album's name, and Album shows it as an album. One of them is always picked.
struct ReleaseChips: View {
    let picked: (AlbumShelfMark) -> Bool
    let pick: (AlbumShelfMark) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Release")
                .font(Theme.font(12, .semibold))
                .foregroundStyle(Theme.muted)
            ForEach(AlbumShelfMark.allCases, id: \.self) { mark in
                let on = picked(mark)
                Button {
                    Haptics.tap()
                    pick(mark)
                } label: {
                    Text(mark.title)
                        .font(Theme.font(14, .semibold))
                        .foregroundStyle(on ? Theme.ink : Theme.muted)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(on ? Theme.honeyTint : Theme.fill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Release: \(mark.title)")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("tag-release-\(mark.rawValue)")
            }
        }
    }
}

private extension String {
    func nonEmpty(_ field: TagField) -> String? {
        let text = trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return field == .track ? "#\(text)" : text
    }
}

/// The cover of the songs that a sheet edits: a new one comes from the camera, the photos, the clipboard or a drop.
struct TagCoverTile: View {
    let song: Song?
    /// A new cover that isn't saved yet, or empty data for a removed one.
    let pending: Data?
    var size: CGFloat = 96
    let set: (Data) -> Void
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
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
            if shown != nil {
                Button("Remove Cover", systemImage: "trash", role: .destructive) { set(Data()) }
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill)
                if let shown {
                    Image(uiImage: shown).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo.badge.plus").font(.system(size: size * 0.26)).foregroundStyle(Theme.muted.opacity(0.6))
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .accessibilityLabel("Cover")
        .accessibilityIdentifier("tag-cover")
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
        .dropDestination(for: Data.self) { items, _ in
            guard let jpeg = items.lazy.compactMap(TagEdit.cover(from:)).first else { return false }
            set(jpeg)
            return true
        }
        .task(id: song?.id) {
            guard let song else { return }
            image = await model.artwork.thumbnail(for: song)
        }
    }

    private var shown: UIImage? {
        if let pending { return pending.isEmpty ? nil : UIImage(data: pending) }
        return image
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

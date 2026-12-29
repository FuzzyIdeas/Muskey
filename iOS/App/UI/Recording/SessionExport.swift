import SwiftUI

/// Save: the recording and the album made of it. The sleeve on top, which a tap turns over to its back, the sleeve
/// styles under it with Shuffle, the name, the tracks with a switch each, music on and the rest off, and the format of
/// the album's tracks (one setting with Share's). Save writes the recording into Recordings under the name, as Apple
/// Lossless, then the tracks that are on as an album into Muskey/Sessions; a save after that writes both again.
/// Closing the sheet without Save leaves the recording unsaved, as it was.
struct SessionExportSheet: View {
    let studio: RecordingStudio
    /// The name in the Session screen's top row, which the sheet starts with before the recording has an album.
    let initialName: String
    /// Writes the recording into Recordings under a name, and says whether that worked.
    let saveRecording: (String) async -> Bool
    let close: () -> Void
    /// Closes the recording screen and shows the album on the songs face.
    let show: (SessionAlbum) -> Void
    /// Save as separate album: a new album, numbered after the one saved before, which stays as it is.
    var separate = false

    @State private var rows: [SessionExportRow] = []
    @State private var source: SessionSleeveSource?
    @State private var name = ""
    @State private var sleeve = SessionSleeve(style: .stripes, seed: 0)
    @State private var photos: [String] = []
    @State private var photo: UIImage?
    @State private var photosAccess = SessionPhotos.access
    /// A tap on the Photo style found no photos, or no access to them.
    @State private var photosMissing = false
    @State private var place: String?
    @State private var turned = false
    @State private var progress: (done: Int, total: Int)?
    @State private var written: SessionAlbum?
    /// The recording was written, with no album since no track was on.
    @State private var saved = false
    /// The recording is being written, before the album's tracks.
    @State private var savingRecording = false
    @State private var failed = false
    /// The row whose track a tap started, while it plays.
    @State private var playingRow: Double?
    @FocusState private var editing: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    private var onRows: [SessionExportRow] { rows.filter(\.on) }
    private var placeholder: String { SessionExport.defaultName(studio.recordedAt ?? Date()) }
    private var albumName: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? placeholder : name }
    private var format: SessionFormat { SessionFormat.effective(model.settings.sessionFormat) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(spacing: 16) {
                    sleeveView
                    styles
                    if photosMissing { missingPhotos }
                    nameField
                    tracks
                    if !onRows.isEmpty {
                        SessionFormatPicker(format: Binding(get: { format }, set: { model.settings.sessionFormat = $0 }), title: "Track format",
                                            seconds: onRows.reduce(0) { $0 + $1.length }, shape: studio.recordingShape, id: "export")
                            .disabled(progress != nil || savingRecording)
                            .transition(.opacity)
                    }
                }
                .animation(.snappy(duration: 0.25), value: onRows.isEmpty)
                .animation(.snappy(duration: 0.25), value: photosMissing)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            exportButton
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .task { await load() }
        .onDisappear { stopTrack() }
        .onChange(of: sleeve.photo) { _, id in
            Task { await loadPhoto(id) }
        }
    }

    // MARK: Parts

    private var topBar: some View {
        ZStack {
            Text(separate ? "Separate album" : "Save")
                .font(Theme.font(17, .bold))
                .foregroundStyle(Theme.ink)
            HStack {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 40, height: 40)
                        .background(Theme.fill, in: .circle)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Close")
                .accessibilityIdentifier("export-close")
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var sleeveView: some View {
        if let source {
            ZStack {
                SessionSleeveArt(source: source, sleeve: sleeve, name: albumName, photo: photo)
                    .clipShape(.rect(cornerRadius: 6))
                    .opacity(turned ? 0 : 1)
                SessionSleeveBackPreview(name: albumName, date: source.date, place: place, rows: onRows)
                    .clipShape(.rect(cornerRadius: 6))
                    .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                    .opacity(turned ? 1 : 0)
            }
            .frame(maxWidth: 300)
            .shadow(color: Theme.shadow, radius: 14, y: 6)
            .rotation3DEffect(.degrees(turned ? 180 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .contentShape(.rect)
            .onTapGesture {
                Haptics.tick()
                withAnimation(.snappy(duration: 0.45)) { turned.toggle() }
            }
            .accessibilityElement()
            .accessibilityLabel("Sleeve")
            .accessibilityValue(turned ? "Back" : "Front")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("export-sleeve")
            .padding(.top, 4)
        }
    }

    private var styles: some View {
        HStack(alignment: .top, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(SessionSleeve.Style.allCases.filter { $0 != .photo || !photos.isEmpty || photosAccess != .allowed }, id: \.self) { style in
                        styleTile(style)
                    }
                }
                .padding(.vertical, 2)
            }
            Button {
                Haptics.tick()
                shuffle()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 52, height: 52)
                        .background(Theme.fill, in: .rect(cornerRadius: 8, style: .continuous))
                    Text("Shuffle")
                        .font(Theme.font(11, .semibold))
                }
                .foregroundStyle(Theme.ink)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("export-shuffle")
        }
    }

    private func styleTile(_ style: SessionSleeve.Style) -> some View {
        let chosen = sleeve.style == style
        return Button {
            Haptics.tick()
            if style == .photo, photos.isEmpty {
                Task { await pickPhoto() }
                return
            }
            withAnimation(.snappy(duration: 0.25)) {
                sleeve.style = style
                if style == .photo, sleeve.photo == nil { sleeve.photo = photos.first }
            }
        } label: {
            VStack(spacing: 4) {
                if style == .photo, photos.isEmpty {
                    Image(systemName: "photo")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 52, height: 52)
                        .background(Theme.fill, in: .rect(cornerRadius: 4))
                } else if let source {
                    SessionSleeveArt(source: source, sleeve: SessionSleeve(style: style, seed: chosen ? sleeve.seed : 0, photo: sleeve.photo ?? photos.first),
                                     name: albumName, photo: style == .photo ? photo : nil)
                        .frame(width: 52, height: 52)
                        .clipShape(.rect(cornerRadius: 4))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(chosen ? Color(Theme.honey) : .clear, lineWidth: 2)
                                .padding(-3)
                        }
                }
                Text(Self.title(style))
                    .font(Theme.font(11, chosen ? .bold : .semibold))
                    .foregroundStyle(chosen ? Theme.ink : Theme.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.top, 3)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Self.title(style))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("export-style-\(style.rawValue)")
    }

    static func title(_ style: SessionSleeve.Style) -> String {
        switch style {
        case .stripes: "Kind stripes"
        case .dots: "Dot field"
        case .photo: "Photo"
        case .date: "Date"
        case .lines: "Lines"
        case .record: "Record"
        case .field: "Colour field"
        }
    }

    /// What a tap on the Photo style found instead of photos.
    private var missingPhotos: some View {
        HStack(spacing: 8) {
            if photosAccess == .refused {
                Pill(text: "No access to Photos", tint: Theme.redTint, textColor: Theme.redText, height: 30)
                    .accessibilityIdentifier("export-photos-refused")
                SongsCapsuleButton(title: "Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else {
                Pill(text: "No photos from this session").accessibilityIdentifier("export-photos-none")
            }
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Name")
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .accessibilityHidden(true)
            TextField(placeholder, text: $name)
                .font(Theme.font(16, .bold))
                .foregroundStyle(Theme.ink)
                .submitLabel(.done)
                .focused($editing)
                .accessibilityLabel("Name")
                .accessibilityIdentifier("export-name")
                .onChange(of: name) { old, typed in
                    // Only while typing: the album's saved name, loaded when the sheet opens, stays as it was written.
                    guard editing else { return }
                    let capitalized = RecordingText.capitalized(typed, after: old)
                    if capitalized != typed { name = capitalized }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { editing = true }
    }

    private var tracks: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Tracks")
                    .font(Theme.font(15, .bold))
                    .foregroundStyle(Theme.ink)
                Pill(text: "\(onRows.count == 1 ? "1 track" : "\(onRows.count) tracks") · \(timeText(onRows.reduce(0) { $0 + $1.length }))")
                    .accessibilityIdentifier("export-count")
                Spacer(minLength: 0)
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    trackRow(index, row)
                    if index < rows.count - 1 {
                        Divider().overlay(Theme.separator).padding(.leading, 40)
                    }
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardLine, lineWidth: 1) }
        }
    }

    private func trackRow(_ index: Int, _ row: SessionExportRow) -> some View {
        let number = row.on ? (rows[..<index].filter(\.on).count + 1) : nil
        let plays = playingRow == row.id && studio.state == .playing
        return HStack(spacing: 10) {
            Group {
                // The playing track shows a speaker where its number was.
                if plays {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(Theme.honey))
                        .symbolEffect(.variableColor.iterative, isActive: true)
                } else {
                    Text(number.map(String.init) ?? "")
                        .font(Theme.font(13, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 20, alignment: .trailing)
            Image(systemName: row.kind.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(row.kind.color)
                .frame(width: 16)
            Text(row.name)
                .font(Theme.font(15, .semibold))
                .foregroundStyle(row.on ? Theme.ink : Theme.muted.opacity(0.7))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(timeText(row.length))
                .font(Theme.font(13, .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
            Toggle("", isOn: Binding(get: { rows[index].on }, set: { on in
                Haptics.tick()
                rows[index].on = on
            }))
            .labelsHidden()
            .tint(Color(Theme.honey))
            .accessibilityLabel(row.name)
            .accessibilityValue(row.on ? "in the album" : "left out")
            .accessibilityIdentifier("export-row-\(index)")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 50)
        // A tap on the row plays its track, and a second tap stops it. The switch keeps its own taps.
        .contentShape(Rectangle())
        .onTapGesture { togglePlay(row) }
        .accessibilityAction(named: plays ? "Stop" : "Play") { togglePlay(row) }
        .disabled(progress != nil)
    }

    private func togglePlay(_ row: SessionExportRow) {
        Haptics.tap()
        if studio.state == .playing, playingRow == row.id {
            studio.pause()
            playingRow = nil
            return
        }
        studio.play(only: row.parts, from: nil)
        playingRow = row.id
    }

    private func stopTrack() {
        guard playingRow != nil else { return }
        if studio.state == .playing { studio.pause() }
        playingRow = nil
    }

    private var exportButton: some View {
        let busy = progress != nil || savingRecording
        let title: String
        if savingRecording {
            title = "Saving"
        } else if let progress {
            title = "Track \(min(progress.total, progress.done + 1)) of \(progress.total)"
        } else if written != nil {
            title = "Show album"
        } else if saved {
            title = "Saved"
        } else if failed {
            title = "Retry"
        } else {
            title = "Save"
        }
        let icon = busy ? nil : written != nil ? "square.stack" : saved ? "checkmark" : failed ? "arrow.clockwise" : "square.and.arrow.down"
        return Button {
            if let written {
                show(written)
            } else {
                export()
            }
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView(value: Double(progress?.done ?? 0), total: Double(max(1, progress?.total ?? 1)))
                        .progressViewStyle(.circular)
                        .tint(failed ? Theme.redText : Color(Theme.honeyInk))
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                }
                Text(title)
                    .font(Theme.font(16, .bold))
                    .monospacedDigit()
            }
            .foregroundStyle(failed ? Theme.redText : Color(Theme.honeyInk))
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(failed ? Theme.redTint : Color(Theme.honey), in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(busy || saved)
        .accessibilityIdentifier("export-go")
    }

    // MARK: Work

    private func load() async {
        rows = studio.exportRows()
        source = studio.sleeveSource()
        let album = studio.sessionAlbum
        name = album?.name ?? initialName
        if let album { sleeve = album.sleeve }
        if separate { name = SessionExport.nextName(name) }
        photos = album?.photos ?? []
        findPhotos()
        if album == nil, let id = UUID(uuidString: studio.recordingID ?? "") {
            sleeve = SessionSleeve.automatic(id: id, photos: photos)
        } else if album == nil {
            sleeve = SessionSleeve.automatic(id: UUID(), photos: photos)
        }
        if sleeve.style == .photo, sleeve.photo == nil || !photos.contains(sleeve.photo!) { sleeve.photo = photos.first }
        // A separate album starts with the next version of the sleeve, so the two albums are told apart on the shelf.
        if separate, album != nil {
            if sleeve.style == .photo, photos.count > 1 {
                let at = sleeve.photo.flatMap { photos.firstIndex(of: $0) } ?? -1
                sleeve.photo = photos[(at + 1) % photos.count]
            } else {
                sleeve.seed += 1
            }
        }
        await loadPhoto(sleeve.photo)
        place = await SessionPhotos.place(of: photos) ?? album?.place
    }

    /// The photos of the whole session, with five minutes after the end for a photo of the room once it stopped.
    private func findPhotos() {
        let start = studio.recordedAt ?? Date()
        let found = SessionPhotos.taken(from: start, to: start.addingTimeInterval(studio.duration + 300))
        if !found.isEmpty { photos = found }
    }

    /// The Photo style without photos: iOS asks for the access to them the first time, and the session's first photo goes
    /// on the sleeve.
    private func pickPhoto() async {
        photosAccess = await SessionPhotos.ask()
        findPhotos()
        photosMissing = photos.isEmpty
        guard let first = photos.first else { return }
        withAnimation(.snappy(duration: 0.25)) {
            sleeve.style = .photo
            sleeve.photo = first
        }
        place = await SessionPhotos.place(of: photos) ?? studio.sessionAlbum?.place
    }

    private func loadPhoto(_ id: String?) async {
        guard let id else {
            photo = nil
            return
        }
        photo = await SessionPhotos.image(id, side: 400)
    }

    /// The next version of the style, and for Photo the next photo of the session.
    private func shuffle() {
        withAnimation(.snappy(duration: 0.25)) {
            if sleeve.style == .photo, photos.count > 1 {
                let at = sleeve.photo.flatMap { photos.firstIndex(of: $0) } ?? -1
                sleeve.photo = photos[(at + 1) % photos.count]
            } else {
                sleeve.seed += 1
            }
        }
    }

    private func export() {
        editing = false
        failed = false
        stopTrack()
        let name = albumName
        Task { @MainActor in
            // The recording first, so Recordings can play it, find its notes and share it, then its album.
            let result = await SessionSave.run(studio, name: name, saveRecording: saveRecording, request: {
                guard let source, !onRows.isEmpty else { return nil }
                let chosen = sleeve.style == .photo ? sleeve : SessionSleeve(style: sleeve.style, seed: sleeve.seed, photo: nil)
                let cover = SessionSleeveArt.cover(source: source, sleeve: chosen, name: name, photo: chosen.style == .photo ? photo : nil)
                return SessionExportRequest(name: name, rows: rows, sleeve: chosen, cover: cover, place: place, photos: photos, format: format,
                                            separate: separate)
            }, step: { step in
                switch step {
                case .recording:
                    savingRecording = true
                case let .tracks(done, total):
                    savingRecording = false
                    progress = (done, total)
                }
            })
            savingRecording = false
            progress = nil
            switch result {
            case .failed:
                Haptics.tap()
                failed = true
            case .recording:
                Haptics.flip()
                saved = true
            case let .album(album):
                Haptics.flip()
                written = album
            }
        }
    }
}

/// The back of the sleeve while Export is open: the name, the date and place, and the tracks that are on.
struct SessionSleeveBackPreview: View {
    let name: String
    let date: Date
    let place: String?
    let rows: [SessionExportRow]

    var body: some View {
        GeometryReader { space in
            let s = space.size.width
            VStack(alignment: .leading, spacing: s * 0.02) {
                Text(name)
                    .font(.system(size: s * 0.065, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text([SessionExport.longDate(date), place].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: s * 0.038, weight: .bold, design: .rounded))
                    .opacity(0.6)
                    .lineLimit(1)
                Spacer().frame(height: s * 0.02)
                ForEach(Array(rows.prefix(12).enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: s * 0.025) {
                        Text("\(index + 1)")
                            .monospacedDigit()
                            .opacity(0.5)
                            .frame(width: s * 0.05, alignment: .trailing)
                        Text(row.name)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(timeText(row.length))
                            .monospacedDigit()
                            .opacity(0.6)
                    }
                    .font(.system(size: s * 0.042, weight: .semibold, design: .rounded))
                }
                Spacer(minLength: 0)
            }
            .padding(s * 0.07)
            .foregroundStyle(Color(red: 0.13, green: 0.078, blue: 0.1))
            .frame(width: s, height: s, alignment: .topLeading)
            .background(Color(red: 0.98, green: 0.957, blue: 0.94))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

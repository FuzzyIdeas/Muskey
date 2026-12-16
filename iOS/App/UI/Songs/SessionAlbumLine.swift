import SwiftUI

/// The line under the artist of an album that Export made of a long recording: the day it was recorded and the place
/// of its photos, how many marks its tracks hold, and Edit parts, which opens the recording in the session view. While
/// the recording has changes since the last Save, Save changes writes it and the album again.
struct SessionAlbumLine: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @State private var info: SessionAlbumInfo?
    /// Save changes while it writes, or after it failed.
    @State private var saving: Saving?

    private enum Saving {
        case writing, failed
    }

    var body: some View {
        HStack(spacing: 8) {
            if let info {
                // The longest form that fits on one line: the full date, then a shorter date, then the date alone, and the
                // day without its year beside Save changes on a narrow phone.
                ViewThatFits(in: .horizontal) {
                    ForEach(info.lines + [SessionExport.shortDate(info.date, year: false)], id: \.self) { line in
                        Text(line).fixedSize()
                    }
                }
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(info.lines.first ?? "")
                .accessibilityIdentifier("session-album-line")
                if info.marks > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(info.marks)")
                            .font(Theme.font(12, .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Theme.fill, in: .capsule)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(info.marks == 1 ? "1 mark" : "\(info.marks) marks")
                }
            }
            Spacer(minLength: 0)
            if let id = info?.id, info?.unsaved == true || saving != nil {
                saveButton(id)
            }
            if let id = info?.id {
                Button {
                    Haptics.tap()
                    model.openSession(id)
                } label: {
                    Label("Edit parts", systemImage: "waveform")
                        .font(Theme.font(13, .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Theme.fill, in: .capsule)
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("session-album-edit")
            }
        }
        .frame(minHeight: 28)
        .animation(.snappy(duration: 0.2), value: info?.unsaved)
        // Read again once the recording screen closes, where the parts may have changed.
        .task(id: "\(album.id) \(model.recordingScreen)") { info = await SessionAlbumInfo.load(album, studio: model.studio) }
    }

    private func saveButton(_ id: String) -> some View {
        let failed = saving == .failed
        return Button {
            Haptics.tap()
            save(id)
        } label: {
            HStack(spacing: 5) {
                if saving == .writing {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Theme.honeyText)
                }
                Text(failed ? "Retry" : saving == .writing ? "Saving" : "Save changes")
                    .font(Theme.font(13, .bold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(failed ? Theme.redText : Theme.honeyText)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(failed ? Theme.redTint : Theme.honeyTint, in: .capsule)
        }
        .buttonStyle(PressStyle())
        .disabled(saving == .writing)
        .accessibilityIdentifier("session-album-save")
        .overlay(alignment: .topTrailing) {
            if failed {
                Button {
                    saving = nil
                    model.studio?.dismissFailure()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 18, height: 18)
                        .background(Theme.card, in: .circle)
                        .overlay { Circle().strokeBorder(Theme.redTint, lineWidth: 1) }
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .offset(x: 16, y: -16)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("session-album-save-dismiss")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .transition(.opacity)
    }

    private func save(_ id: String) {
        guard saving != .writing else { return }
        saving = .writing
        Task { @MainActor in
            let wrote = await model.saveSessionChanges(id)
            if wrote {
                Haptics.flip()
                saving = nil
            } else {
                Haptics.tap()
                saving = .failed
            }
            info = await SessionAlbumInfo.load(album, studio: model.studio)
        }
    }
}

/// What the line under a session album's artist shows, read from the recording's project.
struct SessionAlbumInfo: Equatable, Sendable {
    /// The recording's id, nil when its project is gone and Edit parts has nothing to open.
    var id: String?
    var date: Date
    /// The town of the photos taken during the session, "Riverton".
    var place: String?
    var marks: Int
    /// The recording has changes since the last Save.
    var unsaved = false

    /// The line in its longest form first: "14 December 2026 · Riverton", "14 Dec 2026 · Riverton", "14 Dec · Riverton",
    /// then "14 Dec 2026" alone.
    var lines: [String] {
        let dates = [SessionExport.longDate(date), SessionExport.shortDate(date, year: true), SessionExport.shortDate(date, year: false)]
        guard let place else { return [dates[0], dates[1]] }
        return dates.map { "\($0) · \(place)" } + [dates[1]]
    }

    @MainActor
    static func load(_ album: Album, studio: RecordingStudio?) async -> SessionAlbumInfo? {
        guard let session = album.songs.lazy.compactMap(\.session).first else { return nil }
        // The open recording's changes, which reach its project file only after a while.
        let open = studio.flatMap { $0.recordingID == session ? $0.hasSave && $0.unsaved : nil }
        if ProcessInfo.processInfo.arguments.contains("--mock") {
            // The mock's session albums have no project; the one of the mock studio's session opens in Edit parts.
            let held = studio?.recordingID == session ? studio?.sessionAlbum : nil
            let newest = held.map { $0.name == album.title } ?? true
            return SessionAlbumInfo(id: session == MockRecordingStudio.sessionRow.id ? session : nil, date: album.sessionDate,
                                    place: "Riverton", marks: newest ? 3 : 0, unsaved: newest && open == true)
        }
        guard let uuid = UUID(uuidString: session) else { return nil }
        let folder = StudioFolders.live.project(uuid)
        let file = await Task.detached(priority: .utility) { RecordingProjectFile.load(folder) }.value
        guard let file else {
            // Without the project, the date that the tracks came to the library.
            return SessionAlbumInfo(id: nil, date: album.sessionDate, marks: 0)
        }
        // An album that Save as separate album made a newer one next to keeps only the date and Edit parts: Save changes
        // writes the newer one, and the project keeps the parts of that one only.
        let newest = file.album.map { newest in album.songs.contains { $0.source.path?.hasPrefix(newest.folder + "/") == true } } ?? false
        let parts = newest ? file.album?.tracks.flatMap(\.parts) ?? [] : []
        let marks = (file.state.markers ?? []).count { mark in parts.contains { $0.contains(mark.time) } }
        return SessionAlbumInfo(id: session, date: file.created, place: file.album?.place, marks: marks,
                                unsaved: newest && (open ?? (file.unsaved && file.savedFile != nil)))
    }

    /// How many marks each track holds, by the track's file name.
    @MainActor
    static func marks(_ album: Album) async -> [String: Int] {
        guard let session = album.songs.lazy.compactMap(\.session).first else { return [:] }
        if ProcessInfo.processInfo.arguments.contains("--mock") {
            return Dictionary(uniqueKeysWithValues: album.songs.enumerated().compactMap { i, song in
                song.source.path.map { (($0 as NSString).lastPathComponent, i == 1 ? 2 : i == 0 ? 1 : 0) }
            })
        }
        guard let uuid = UUID(uuidString: session) else { return [:] }
        let folder = StudioFolders.live.project(uuid)
        let paths = album.songs.compactMap(\.source.path)
        return await Task.detached(priority: .utility) { () -> [String: Int] in
            guard let file = RecordingProjectFile.load(folder), let album = file.album,
                  paths.contains(where: { $0.hasPrefix(album.folder + "/") }) else { return [:] }
            let markers = file.state.markers ?? []
            return Dictionary(album.tracks.map { track in
                (track.file, markers.count { mark in track.parts.contains { $0.contains(mark.time) } })
            }, uniquingKeysWith: { a, _ in a })
        }.value
    }

    /// The line under a track of a session album: its length, its tempo and its marks, "3:12 · 92 BPM · 2 marks".
    static func trackLine(_ song: Song, marks: Int?) -> String {
        let marked = marks.flatMap { $0 > 0 ? ($0 == 1 ? "1 mark" : "\($0) marks") : nil }
        return [timeText(song.duration), RecordingText.bpm(song.bpm), marked].compactMap { $0 }.joined(separator: " · ")
    }
}

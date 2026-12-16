import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Studio")

/// The album of a long recording: its tracks written as files in Muskey/Sessions, tagged as one album with the sleeve
/// as its cover, while the recording stays as it was.
extension LiveRecordingStudio: SessionAlbumStudio {
    var sessionAlbum: SessionAlbum? {
        _ = soundRevision
        return project?.album
    }

    var recordedAt: Date? { project?.created }

    /// Muskey/Sessions, next to Muskey/Recordings.
    var sessionsFolder: URL { folders.recordings.deletingLastPathComponent().appendingPathComponent("Sessions", isDirectory: true) }

    /// The kind and loudness of every quarter second, of the lane that is loudest there.
    func heardCells() -> (kinds: [SoundKind], levels: [Float]) {
        guard let file = project else { return ([], []) }
        let analyses = file.state.lanes.compactMap { analysis(of: $0.id) }
        let count = analyses.map(\.levels.count).max() ?? 0
        var kinds = [SoundKind](repeating: .silence, count: count)
        // Levels are in decibels, so a cell that no lane recorded starts below every level that a lane can have.
        var levels = [Float](repeating: -.infinity, count: count)
        for analysis in analyses {
            let laneKinds = analysis.kinds()
            for i in analysis.levels.indices where analysis.unrecorded.map({ i >= $0.count || !$0[i] }) ?? true {
                if analysis.levels[i] > levels[i] {
                    levels[i] = analysis.levels[i]
                    kinds[i] = laneKinds[i]
                }
            }
        }
        // From decibels to 0…1 for the sleeves: -60 dB and quieter is 0, a full-scale cell is 1.
        return (kinds, levels.map { $0.isFinite ? max(0, min(1, ($0 + 60) / 60)) : 0 })
    }

    func exportRows() -> [SessionExportRow] {
        let cells = heardCells()
        return SessionExport.rows(tracks, kind: { SessionExport.majority(cells.kinds, cell: RecordingAnalysis.cell, in: $0) },
                                  partName: { partName($0) ?? StudioSound.markerName($0, markers: markers) }, album: project?.album)
    }

    func sleeveSource() -> SessionSleeveSource {
        let cells = heardCells()
        let lane = selectedLane ?? project?.state.lanes.first?.id
        let parts = lane.flatMap { analysis(of: $0) }?.parts(merging: 45).map { SessionSleeveSource.Part(range: $0.range, kind: $0.kind) } ?? []
        return SessionSleeveSource.make(kinds: cells.kinds, levels: cells.levels, duration: duration, parts: parts, tracks: tracks.count,
                                        date: project?.created ?? Date())
    }

    var recordingShape: (rate: Double, channels: Int) {
        guard let file = project else { return (48000, 1) }
        let stereo = file.state.lanes.contains { lane in lane.volume > 0 && lane.clips.contains { $0.channelCount > 1 } }
        return (file.rate > 0 ? file.rate : 48000, stereo ? 2 : 1)
    }

    func shareFiles(_ rows: [SessionExportRow], joined: Bool, name: String, format: SessionFormat,
                    progress: @escaping @MainActor (Int, Int) -> Void) async throws -> [URL] {
        if state != .paused { pause() }
        await settleRecorder()
        await settleSound()
        let rows = rows.filter(\.on)
        guard let file = project, file.rate > 0, !rows.isEmpty else { throw StudioMixdown.Failure.nothingRecorded }
        let pieces = SessionExport.sharePieces(rows, joined: joined, name: name, extension: format.fileExtension)
        let folder = try SessionExport.shareFolder()
        let (lanes, data) = renderLanes(file.state)
        let laneRegions = file.state.lanes.map { analysis(of: $0.id)?.regions() ?? [] }
        let rate = file.rate
        var urls: [URL] = []
        for (i, piece) in pieces.enumerated() {
            progress(i, pieces.count)
            let cut = StudioCut(kept: piece.parts, lanes: laneRegions, rate: rate)
            let url = folder.appendingPathComponent(piece.file)
            try await Task.detached(priority: .userInitiated) {
                try withExtendedLifetime(data) {
                    try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url, format: format)
                }
            }.value
            let numbered = pieces.count > 1
            let change = TagEdit.Change(title: piece.name, album: name, track: numbered ? i + 1 : nil, trackCount: numbered ? pieces.count : nil)
            // A file without its tags still plays, so a failed tag write doesn't stop the share.
            try? await SessionExport.tag(change, file: url, format: format)
            urls.append(url)
        }
        progress(pieces.count, pieces.count)
        log.info("studio: \(urls.count) files written to share")
        return urls
    }

    func exportAlbum(_ request: SessionExportRequest, progress: @escaping @MainActor (Int, Int) -> Void) async throws -> SessionAlbum {
        if state != .paused { pause() }
        await settleRecorder()
        await settleSound()
        let rows = request.rows.filter(\.on)
        guard let file = project, file.rate > 0, !rows.isEmpty else { throw StudioMixdown.Failure.nothingRecorded }
        let fm = FileManager.default
        let root = sessionsFolder
        let asked = SessionExport.safeName(request.name, fallback: SessionExport.defaultName(file.created))
        // A separate album leaves the one saved before as it is, files and folder.
        let old = request.separate ? nil : file.album
        // The album's folder when it was exported before, a new one otherwise, numbered past another session's folder.
        var folderName = asked
        var target = root.appendingPathComponent(folderName, isDirectory: true)
        var number = 2
        while fm.fileExists(atPath: target.path), old?.folder != "Sessions/\(folderName)" {
            folderName = "\(asked) \(number)"
            target = root.appendingPathComponent(folderName, isDirectory: true)
            number += 1
        }
        // A separate album whose folder got a number takes the same name, so the two albums don't share one in the library.
        let name = request.separate ? folderName : asked
        let format = request.format
        let names = SessionExport.fileNames(rows.map(\.name), extension: format.fileExtension)
        let (lanes, data) = renderLanes(file.state)
        let laneRegions = file.state.lanes.map { analysis(of: $0.id)?.regions() ?? [] }
        let rate = file.rate, id = file.id
        let work = folders.project(id).appendingPathComponent("export", isDirectory: true)
        let year = String(Calendar(identifier: .gregorian).component(.year, from: file.created))
        var written: [SessionAlbumTrack] = []
        let heard = heardCells().kinds
        do {
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            for (i, row) in rows.enumerated() {
                progress(i, rows.count)
                let cut = StudioCut(kept: row.parts, lanes: laneRegions, rate: rate)
                let temporary = work.appendingPathComponent(names[i])
                // Only a jam long enough for Essentia gets a key and a tempo.
                let readsKey = row.kind == .music && row.length >= 20
                let reading = try await Task.detached(priority: .userInitiated) { () -> (key: String?, bpm: Double?)? in
                    try withExtendedLifetime(data) {
                        try StudioMixdown.write(lanes, cut: cut, rate: rate, to: temporary, format: format)
                        return readsKey ? EssentiaAnalyzer.analyze(StudioMixdown.mono(lanes, cut: cut, rate: rate), rate: rate) : nil
                    }
                }.value
                let change = TagEdit.Change(title: row.name, artist: SessionExport.artist, albumArtist: SessionExport.artist, album: name,
                                            track: i + 1, trackCount: rows.count, year: year, session: id.uuidString, cover: request.cover)
                try await SessionExport.tag(change, file: temporary, format: format)
                written.append(SessionAlbumTrack(file: names[i], name: row.name, parts: row.parts, key: reading?.key, bpm: reading?.bpm,
                                                 kinds: SessionExport.letters(heard, cell: RecordingAnalysis.cell, parts: row.parts)))
            }
            progress(rows.count, rows.count)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for track in written {
                let destination = target.appendingPathComponent(track.file)
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.moveItem(at: work.appendingPathComponent(track.file), to: destination)
            }
        } catch {
            try? fm.removeItem(at: work)
            log.error("studio: album export failed: \(error.localizedDescription, privacy: .public)")
            // The recording was saved just before, but its album is older than it: Save changes writes both again.
            if project?.id == id {
                project?.unsaved = true
                persist(force: true)
                publish(all: true)
            }
            throw error
        }
        try? fm.removeItem(at: work)
        // The earlier album's files that no new track wrote over go, and its folder too once it's empty. Only files that
        // the album lists are touched.
        let documents = root.deletingLastPathComponent()
        if let old {
            let oldFolder = documents.appendingPathComponent(old.folder, isDirectory: true)
            let same = oldFolder.standardizedFileURL.path == target.standardizedFileURL.path
            for track in old.tracks where !(same && written.contains { $0.file == track.file }) {
                try? fm.removeItem(at: oldFolder.appendingPathComponent(track.file))
            }
            if !same, (try? fm.contentsOfDirectory(atPath: oldFolder.path))?.allSatisfy({ $0.hasPrefix(".") }) == true {
                try? fm.removeItem(at: oldFolder)
            }
        }
        let album = SessionAlbum(name: name, folder: "Sessions/\(folderName)", sleeve: request.sleeve, tracks: written, exported: Date(),
                                 place: request.place, photos: request.photos.isEmpty ? nil : request.photos, format: format)
        if project?.id == id {
            project?.album = album
            persist(force: true)
            publish(all: true)
        } else if var saved = RecordingProjectFile.load(folders.project(id)) {
            saved.album = album
            try? saved.write(to: folders.project(id))
        }
        addAlbumToLibrary(album, replacing: old, root: documents)
        log.info("studio: album \(album.name, privacy: .public) written with \(written.count) tracks")
        return album
    }

    /// The tracks of a new or updated album in the library, with their keys, and the earlier album's tracks out of it.
    private func addAlbumToLibrary(_ album: SessionAlbum, replacing old: SessionAlbum?, root: URL) {
        guard folders.inLibrary, let library = AppModel.shared?.library else { return }
        let oldIDs = Set((old?.tracks ?? []).map { "local:\(old!.folder)/\($0.file)" })
        Task { @MainActor in
            var songs: [Song] = []
            for track in album.tracks {
                let rel = "\(album.folder)/\(track.file)"
                let url = root.appendingPathComponent(rel)
                var song = await Library.readTags(url, id: "local:" + rel, source: .local(path: rel))
                song.added = Date()
                if track.key != nil || track.bpm != nil {
                    SongAnalysisStore.shared.store(.init(key: track.key, bpm: track.bpm), forID: SongAnalysisStore.id(of: song))
                }
                songs.append(song)
            }
            let ids = Set(songs.map(\.id))
            library.localSongs.removeAll { ids.contains($0.id) || oldIDs.contains($0.id) }
            library.localSongs.append(contentsOf: SongAnalysisStore.shared.apply(to: songs))
        }
    }
}

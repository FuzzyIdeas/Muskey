import AudioToolbox
import Foundation

/// The Mac's part of `--tags-selftest`: an edit that renames and moves a song carries its key, lyric timings, stems,
/// notes and waveform to the new name and path, and undo carries them back. Uses its own key and lyrics stores in a
/// temporary folder; the stems, notes and waveform files it makes in the caches are removed at the end.
extension TagEditMac {
    nonisolated static func selfTest(_ report: TagEditSelfTest.Report) async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "muskey-tags-mac-\(UUID().uuidString.prefix(8))")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let music = root.resolvingSymlinksInPath().appending(path: "Music")
        let song = music.appending(path: "Tide.m4a")
        var made: [URL] = []
        defer {
            for url in made { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: root)
        }
        do {
            try fm.createDirectory(at: music, withIntermediateDirectories: true)
            let raw = root.appending(path: "raw.m4a")
            try TagEditSelfTest.makeSong(raw, format: kAudioFormatMPEG4AAC)
            try await TagEditSelfTest.tag(raw, into: song, title: "Tide", artist: "mira vale", album: "Open Water", track: 1, count: 1)
        } catch {
            return report.check(false, "mac: a song to edit was made (\(error))")
        }
        guard let before = try? await TagEdit.read(song) else { return report.check(false, "mac: the song's tags were read") }

        let oldSong: [String?] = ["Tide", "mira vale", "Open Water"]
        let newSong: [String?] = ["Tides", "Mira Vale", "Open Water"]
        let (keys, lyrics, oldStems) = await MainActor.run { () -> (KeyCache, LyricsStore, URL?) in
            let keys = KeyCache(url: root.appending(path: "keys.json"))
            let lyrics = LyricsStore(url: root.appending(path: "lyrics.json"))
            _ = keys.store(DetectedKey(pitchClass: 9, minor: true), strength: 1, bpm: 120, for: oldSong)
            let stems = StemsCache.url(for: song.path)
            if let stems {
                lyrics.setFit(LyricsStore.Fit(key: "lines", file: stems.lastPathComponent, starts: [0: 1.5]),
                              for: lyricsID(oldSong, duration: before.duration))
            }
            TagEdit.host = TagEdit.Host(roots: { [music] }, didChange: { done in
                carryStores(done, stores: Stores(keyCache: keys, lyrics: lyrics, player: nil, nowPlaying: nil))
            })
            return (keys, lyrics, stems)
        }
        guard let oldStems, let oldWave = WaveformStore.key(file: song.path) else { return report.check(false, "mac: the caches name the song") }
        let oldNotes = NotesStore.folder.appending(path: oldStems.deletingPathExtension().lastPathComponent + "-vocals.json")
        let oldWaveFile = WaveformStore.folder.appending(path: oldWave + ".json")
        for file in [oldStems, oldNotes, oldWaveFile] {
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("cache".utf8).write(to: file)
            made.append(file)
        }

        var change = TagEdit.Change()
        change.title = "Tides"
        change.artist = "Mira Vale"
        change.albumArtist = "Mira Vale"
        let result = await TagEdit.apply([TagEdit.Edit(url: song, change: change)])
        guard let done = result.done.first else { return report.check(false, "mac: the edit was written (\(result.failed.map(\.failure.message)))") }
        report.check(done.to.path.hasSuffix("Music/Mira Vale/Open Water/01 Tides.m4a"), "mac: the song moved to its new place (\(done.to.path))")
        let newStems = StemsCache.url(for: done.to.path)
        let newWave = WaveformStore.key(file: done.to.path)
        for file in [newStems, newWave.map { WaveformStore.folder.appending(path: $0 + ".json") }].compactMap({ $0 }) { made.append(file) }
        if let newStems { made.append(NotesStore.folder.appending(path: newStems.deletingPathExtension().lastPathComponent + "-vocals.json")) }

        await MainActor.run {
            report.check(keys.key(for: newSong) == DetectedKey(pitchClass: 9, minor: true) && keys.key(for: oldSong) == nil,
                         "mac: the key follows the song to its new name")
            report.check(newStems.map { fm.fileExists(atPath: $0.path) } == true && !fm.fileExists(atPath: oldStems.path), "mac: the stems follow the file")
            report.check(newStems.map { fm.fileExists(atPath: NotesStore.folder.appending(path: $0.deletingPathExtension().lastPathComponent + "-vocals.json").path) } == true,
                         "mac: the notes follow the stems")
            report.check(newWave.map { fm.fileExists(atPath: WaveformStore.folder.appending(path: $0 + ".json").path) } == true && !fm.fileExists(atPath: oldWaveFile.path),
                         "mac: the waveform follows the file")
            let fit = newStems.flatMap { lyrics.fit(for: lyricsID(newSong, duration: done.after.duration), key: "lines", file: $0.lastPathComponent) }
            report.check(fit?.starts?[0] == 1.5, "mac: the lyric timings follow the song and its stems")
        }

        let undone = await TagEdit.undo()
        report.check(undone?.done.first?.to.path == TagEdit.resolved(song).path, "mac: undo moves the song back (\(undone?.done.first?.to.path ?? "nothing undone"))")
        await MainActor.run {
            report.check(keys.key(for: oldSong) != nil && keys.key(for: newSong) == nil, "mac: undo carries the key back")
            report.check(fm.fileExists(atPath: oldStems.path) || StemsCache.url(for: song.path).map { fm.fileExists(atPath: $0.path) } == true,
                         "mac: undo carries the stems back")
            TagEdit.host = TagEdit.Host()
        }
        if let back = StemsCache.url(for: song.path) { made.append(back) }
        if let back = WaveformStore.key(file: song.path) { made.append(WaveformStore.folder.appending(path: back + ".json")) }
    }
}

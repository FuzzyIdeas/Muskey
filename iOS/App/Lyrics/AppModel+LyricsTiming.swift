import Foundation

/// The timing of the lyrics, shared through the tags of the song's file: a song on this device gets it in its own file,
/// which a sync carries, and the Mac writes it into the file of a song that it lists.
extension AppModel {
    /// Where the timings are kept. The tour's song has settings of its own, which end with the tour, so a timing set there
    /// never reaches the same song in the library.
    var timingStore: UserDefaults { library.transient ? settings.defaults : .standard }

    /// Moves the lines of the lyrics that show, and shares the shift once the presses rest.
    func setLyricsShift(_ shift: Double) {
        guard let song = player.song, let mark = lyricsMark else { return }
        let timing = LyricsTiming(shift: LyricsShift.clamped(shift), mark: mark)
        LyricsShift.keep(timing, for: song.memoryKey, pending: !song.isStream, in: timingStore)
        refreshLyricsShift()
        shareLyricsTiming(of: song, after: .seconds(1.5))
    }

    /// The timing for lyrics with this mark: the newer of the one kept here and the one in the song's tags.
    func timing(of song: Song, mark: String) -> LyricsTiming? {
        LyricsTiming.newest(LyricsShift.kept(for: song.memoryKey, in: timingStore), LyricsTiming(text: (library.song(id: song.id) ?? song).lyricsTiming), mark: mark)
    }

    /// Writes a timing that the song's file doesn't have yet. One that the Mac couldn't take stays pending, and is
    /// sent when the song's lyrics show again.
    func shareLyricsTiming(of song: Song, after delay: Duration = .zero) {
        guard !library.transient, LyricsShift.pending(for: song.memoryKey) != nil else { return }
        lyricsTimingShares[song.id]?.cancel()
        lyricsTimingShares[song.id] = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            lyricsTimingShares[song.id] = nil
            // Its tags may have been edited since, which gave it another key.
            let song = library.song(id: song.id) ?? song
            guard let timing = LyricsShift.pending(for: song.memoryKey) else { return }
            if song.isLocal {
                guard let file = fileOnPhone(of: song) else { return }
                LyricsShift.written(timing, for: song.memoryKey)
                // A format without tags that can be written keeps the timing on this device only.
                _ = await TagEdit.keep(timing, in: file)
            } else if let mac, (try? await mac.keep(timing, of: song)) != nil {
                LyricsShift.written(timing, for: song.memoryKey)
                // The Mac wrote into the file, so its new hash comes with the next list. The copy kept here has the same
                // audio.
                await (mac as? MacLink)?.refreshSongs()
                if let new = library.song(id: song.id), new.memoryKey != song.memoryKey {
                    TagRekey.carry([TagRekey.Pair(old: song, new: new)], stores: .of(self))
                }
            }
        }
    }
}

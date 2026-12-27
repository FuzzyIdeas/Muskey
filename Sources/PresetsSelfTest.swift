import Foundation

/// The checks of the measures, the presets and their queues that need no song (`--selftest`), and `--print-presets`, which
/// prints a queue of each preset from the library's measured songs.
enum PresetsSelfTest {
    /// A library of made-up songs: quiet and slow ones, loud and fast ones, and some between, by many artists.
    private static func songs(_ count: Int, using random: inout SmartShuffle.Seeded) -> [SoundLibrary.Song] {
        (0 ..< count).map { i in
            let loud = Double(i % 10) / 10
            func near(_ value: Double, _ spread: Double) -> Double { value + Double.random(in: -spread ... spread, using: &random) }
            let features = (0 ..< SongSound.size).map { k in Float(sin(Double(k) * (1 + loud)) + Double.random(in: -0.3 ... 0.3, using: &random)) }
            let sound = SongSound(features: features, confidences: ["electric_guitar": i % 3 == 0 ? 0.6 : 0.01, "singing": i % 4 == 0 ? 0.01 : 0.7, "drum_kit": loud * 0.8],
                                  danceability: near(1 + loud, 0.1), onsets: near(1 + loud * 5, 0.3), brightness: near(900 + loud * 2500, 100),
                                  loudness: near(-20 + loud * 13, 0.5), range: 6)!
            return SoundLibrary.Song(id: "song-\(i)", sound: sound, bpm: 70 + loud * 80)
        }
    }

    static func run(report: (Bool, String) -> Void) {
        var random = SmartShuffle.Seeded(state: 11)
        let songs = songs(800, using: &random)
        guard let library = SoundLibrary(songs) else { return report(false, "presets          the numbers that read a fingerprint are in the app") }
        report(library.place(.energy, of: "song-0")! < 0.12 && library.place(.energy, of: "song-9")! > 0.88 && library.place(.electricGuitar, of: "song-3")! > 0.6,
               "presets          songs find their places among the others")
        let same = SmartShuffle.likeness(library.direction(of: "song-0")!, library.direction(of: "song-10")!)
        let other = SmartShuffle.likeness(library.direction(of: "song-0")!, library.direction(of: "song-9")!)
        report(same > other + 0.2, String(format: "presets          songs that sound alike are %.2f alike, others %.2f", same, other))

        func example(_ i: Int) -> SongPreset.Example {
            SongPreset.Example(title: "Song \(i)", artist: "Artist \(i % 97)", duration: 200, sound: songs[i].sound.text, bpm: songs[i].bpm)
        }
        let quiet = SongPreset(name: "Quiet", examples: [0, 1, 11, 20].map(example))
        let matches = PresetMixer.matches(quiet, in: library)
        let calm = matches.prefix(40).filter { Int($0.dropFirst(5))! % 10 <= 2 }.count
        report(calm >= 36 && matches.count >= 40, "presets          \(calm) of the 40 best matches of four quiet songs are quiet")
        let telling = PresetMixer.telling(PresetMixer.ranges(of: quiet, in: library))
        report(telling.contains { $0.trait == .energy && $0.range.middle < 0.3 }, "presets          the four songs have their low energy in common")

        let names: (String) -> PresetMixer.Names? = { id in
            Int(id.dropFirst(5)).map { PresetMixer.Names(artist: "Artist \($0 % 97)", title: $0 % 7 == 0 ? "Encore (Live \($0))" : "Song \($0)") }
        }
        let first = PresetMixer.draw(matches, names: names, using: &random)
        let second = PresetMixer.draw(matches, names: names, seldom: Set(first), using: &random)
        let artists = Dictionary(grouping: first) { names($0)!.artist }.values.map(\.count).max() ?? 0
        report(first.count == PresetMixer.length && Set(first).count == first.count && artists <= 3, "presets          a queue has \(first.count) songs, at most \(artists) by one artist")
        report(Set(first).intersection(second).count < PresetMixer.length * 2 / 3, "presets          the next queue shares \(Set(first).intersection(second).count) songs with it")

        // Two devices with changes of their own end with the same list, and a deleted preset stays deleted.
        var a = SongPresetList(), b = SongPresetList()
        let day = Date(timeIntervalSince1970: 1_000_000)
        a.save(quiet, now: day)
        b.merge(a)
        a.remove(quiet.id, now: day.addingTimeInterval(20))
        var renamed = quiet
        renamed.name = "Quieter"
        b.save(renamed, now: day.addingTimeInterval(10))
        b.remove("muskey.sleep", now: day)
        let read = (try? JSONEncoder().encode(b)).flatMap { try? JSONDecoder().decode(SongPresetList.self, from: $0) }
        a.merge(read ?? b)
        b.merge(a)
        report(a == b && read != nil && !a.shown.contains { $0.id == quiet.id || $0.id == "muskey.sleep" } && a.shown.count == SongPreset.starters.count - 1,
               "presets          two devices end with the same presets")
        report(PresetCover.draw(PresetCover.Look(quiet), name: quiet.name, pixels: 200)?.width == 200 && PresetCover.Look(quiet).energy < 0.4,
               "presets          a cover drawn from the examples")
    }

    /// `--analyze-folder PATH --library-tags FILE` runs Analyze over the songs of a folder, which get their tags, and prints
    /// what changed in each file.
    static func analyze(_ folder: String) -> Never {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        let files = ((FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL]) ?? [])
            .filter { ["m4a", "mp3", "flac", "wav", "aiff", "aac", "ogg", "opus"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
        Task.detached {
            var failures: Int32 = 0
            for url in files {
                func dates() -> (Date?, Date?, Int) {
                    let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey, .fileSizeKey])
                    return (values?.creationDate, values?.addedToDirectoryDate, values?.fileSize ?? 0)
                }
                let before = dates(), old = try? await TagEdit.read(url), started = Date()
                let done = await WebLibrary.shared.measure(url) { $0.map { _ in nil } }
                let time = Date().timeIntervalSince(started), after = dates(), new = try? await TagEdit.read(url)
                let kept = old.map { old in new.map { $0.title == old.title && $0.artist == old.artist && $0.album == old.album && $0.track == old.track } ?? false } ?? false
                let sameAge = before.0.flatMap { a in after.0.map { abs($0.timeIntervalSince(a)) < 1 } } ?? false
                if done != true || !kept || !sameAge { failures += 1 }
                print(String(format: "%@ %.1f s, tag %d characters, file %+d bytes, names %@, date made %@, %@", done == true ? "measured" : done == false ? "skipped " : "refused ", time,
                             new?.sound?.count ?? 0, after.2 - before.2, kept ? "kept" : "CHANGED", sameAge ? "kept" : "CHANGED", url.lastPathComponent))
            }
            let again = Date()
            for url in files { _ = await WebLibrary.shared.measure(url) { $0.map { _ in nil } } }
            print(String(format: "%d files, a second run took %.2f s", files.count, Date().timeIntervalSince(again)))
            await WebLibrary.shared.saveNow()
            exit(failures)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(7200))
        exit(2)
    }

    /// Prints a queue of each preset from the measured songs of the library, then quits.
    @MainActor static func printLibrary() {
        let presets = LibraryPresets.shared
        presets.refresh()
        Task { @MainActor in
            for _ in 0 ..< 200 where presets.library == nil { try? await Task.sleep(for: .milliseconds(100)) }
            print("\(presets.library?.count ?? 0) songs measured")
            for preset in presets.shown.reversed() {
                let queue = presets.queue(of: preset, recent: [])
                print("\n\(preset.name)\n  " + queue.compactMap { presets.songs[$0] }.map { "\($0.artist) · \($0.title)" }.joined(separator: "\n  "))
            }
            exit(presets.library == nil ? 1 : 0)
        }
    }
}

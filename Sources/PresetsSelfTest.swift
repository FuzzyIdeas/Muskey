import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The checks of the measures, the presets, their queues and their place in the library that need no song (`--selftest`), and
/// `--print-presets`, which prints a queue of each preset from the library's measured songs.
enum PresetsSelfTest {
    /// A library of made-up songs: quiet and slow ones, loud and fast ones, and some between, by many artists.
    static func songs(_ count: Int, using random: inout SmartShuffle.Seeded) -> [SoundLibrary.Song] {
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
        art(quiet, report: report)
        draft(songs, library, example, report: report)
    }

    /// A square of coarse stripes, as a picture that Gemini could have painted.
    static func picture(_ tone: Double, side: Int = 512) -> Data? {
        guard let context = CGContext(data: nil, width: side + 40, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        for i in 0 ..< 16 {
            context.setFillColor(CGColor(srgbRed: tone, green: Double(i % 4) / 4, blue: 1 - tone, alpha: 1))
            context.fill(CGRect(x: 0, y: i * side / 16, width: side + 40, height: side / 16))
        }
        let data = NSMutableData()
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The painted covers without Gemini: the files, what it is asked, and what it answers.
    private static func art(_ quiet: SongPreset, report: (Bool, String) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "muskey-preset-art-\(UUID().uuidString)")
        PresetArt.testFolder = folder
        defer {
            PresetArt.testFolder = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let jpeg = picture(0.8).flatMap(PresetArt.jpeg) ?? Data(), id = PresetArt.keep(jpeg) ?? ""
        report(PresetArt.has(id) && PresetArt.all == [id] && PresetArt.image(id, pixels: 200)?.width == 200 && PresetArt.keep(jpeg, expected: String(id.reversed())) == nil
            && PresetArt.keep(picture(0.2) ?? Data()) == nil && PresetArt.url("../../../etc/passwd-------") == nil && PresetArt.url("") == nil,
            "preset art       a picture is kept as a square JPEG under its hash, and nothing else is")

        var painted = quiet
        painted.art = SongPreset.Art(id: id, styles: ["northern jazz", "ambient map", "bedroom"], ideas: ["A heron asleep on one leg"], colours: "white")
        var list = SongPresetList()
        list.save(painted)
        let read = (try? JSONEncoder().encode(list)).flatMap { try? JSONDecoder().decode(SongPresetList.self, from: $0) }
        list.remove(painted.id)
        let bare = PresetCover.Look(quiet), look = PresetCover.Look(painted)
        report(read?[painted.id]?.art == painted.art && list[painted.id]?.art == nil && look.key != bare.key
            && PresetCover.draw(look, name: nil, pixels: 64)?.dataProvider?.data != PresetCover.draw(bare, name: nil, pixels: 64)?.dataProvider?.data,
            "preset art       a preset keeps its picture, which changes its cover, until it is deleted")
        PresetArt.tidy(keeping: list)
        let fresh = PresetArt.has(id)
        PresetArt.tidy(keeping: list, now: Date().addingTimeInterval(40 * 86400))
        report(fresh && !PresetArt.has(id), "preset art       a picture without a preset is deleted after a month")

        var random = SmartShuffle.Seeded(state: 3)
        let known = PresetPainter.known(quiet)
        let used = painted.art?.styles ?? []
        let sleeves = (0 ..< 200).map { _ in PresetPainter.pick(for: bare, name: quiet.name, known: known, traits: [:], after: used, besides: [], using: &random).sleeve }
        let loud = sleeves.filter { $0.energy > bare.energy + 0.5 }.count, kinds = Set(sleeves.map(\.id))
        report(kinds.isDisjoint(with: used) && kinds.count > 4 && loud == 0,
               String(format: "preset art       another kind of sleeve each time (%d), and no loud one for a quiet preset (%d of 200 at energy %.2f)", kinds.count, loud, bare.energy))
        // New cover on each of Muskey's presets in turn, many times over.
        var same = 0, media = 0, colours = 0
        for _ in 0 ..< 40 {
            var arts: [SongPreset.Art] = []
            for preset in SongPreset.starters {
                let pick = PresetPainter.request(preset, in: nil, besides: arts, using: &random).pick
                arts.append(SongPreset.Art(id: id, styles: [pick.sleeve.id], colours: pick.palette.family.rawValue))
            }
            same += arts.count - Set(arts.map(\.styles)).count
            media += Set(arts.compactMap { art in RecordSleeve.all.first { $0.id == art.styles.first }?.medium }).count
            colours += Set(arts.compactMap(\.colours)).count
        }
        report(same == 0 && media > 40 * 3 && colours > 40 * 4 && Set(RecordSleeve.all.map(\.id)).count == RecordSleeve.all.count,
               String(format: "preset art       six presets get six kinds of sleeve, in %.1f media and %.1f families of colours", Double(media) / 40, Double(colours) / 40))
        let pick = PresetPainter.Pick(sleeve: RecordSleeve.all[0], palette: RecordSleeve.all[0].palettes[0])
        let ask = PresetPainter.prompt(name: "Rainy\n“evenings”", feeling: PresetPainter.feeling(bare, known: known, traits: [.vocals: 0.1, .piano: 0.95]),
                                       pick: pick, ideas: painted.art?.ideas ?? [])
        let names = quiet.examples.flatMap { [$0.title, $0.artist] }.filter { $0.count > 3 }
        report(ask.contains("a record called “Rainy evenings”") && ask.contains("A heron asleep on one leg") && ask.contains("a piano") && ask.contains("Nobody sings")
            && ask.contains("Energy: ") && !names.contains(where: ask.contains) && ask.contains(pick.palette.text),
            "preset art       the request has the name, the sound, the colours and the earlier ideas, and no song")
        let alike = SongPreset.starters.first { $0.id == "muskey.slow-danceable" }!
        report(!PresetPainter.feeling(PresetCover.Look(alike), known: PresetPainter.known(alike), traits: [:]).contains { $0.hasPrefix("Mood") },
               "preset art       a preset of sad and happy songs asks for no mood")

        func answer(_ parts: String, end: String = "STOP") -> Data { Data("{\"candidates\":[{\"content\":{\"parts\":[\(parts)]},\"finishReason\":\"\(end)\"}]}".utf8) }
        let draft = Data("draft".utf8).base64EncodedString(), final = Data("final".utf8).base64EncodedString()
        let good = try? PresetPainter.read(answer("""
        {"text":"I will think about it","thought":true},{"inlineData":{"mimeType":"image/png","data":"\(draft)"},"thought":true},
        {"text":"**A kite caught in a lamp post.**\\n"},{"inlineData":{"mimeType":"image/png","data":"\(final)"}}
        """))
        var refusal = ""
        do { _ = try PresetPainter.read(answer("", end: "PROHIBITED_CONTENT")) } catch { refusal = (error as? any PresetPaintingFailure)?.logged ?? "" }
        report(good?.picture == Data("final".utf8) && good?.caption == "A kite caught in a lamp post." && refusal.contains("PROHIBITED_CONTENT"),
               "preset art       the picture and its caption are read past the drafts, and a refusal says why")
        func model(_ name: String, _ method: String = "generateContent") -> LanguageEndpoint.GeminiModels.Model { .init(name: "models/" + name, supportedGenerationMethods: [method]) }
        report(PresetPainter.newest([model("gemini-9-flash"), model("gemini-nano-banana-3"), model("gemini-nano-banana-4"), model("gemini-nano-banana-pro-5"), model("gemini-nano-banana-6", "predict")])
            == "gemini-nano-banana-4", "preset art       a model that is gone is replaced by the newest one that paints")
    }

    /// A preset in its editor: its name, its songs, and the songs that sound the closest to them.
    private static func draft(_ songs: [SoundLibrary.Song], _ library: SoundLibrary, _ example: (Int) -> SongPreset.Example, report: (Bool, String) -> Void) {
        var draft = PresetDraft()
        let empty = !draft.canSave
        report(draft.add(example(0)) && draft.preset.name == "Like “Song 0”" && draft.canSave && empty, "presets          the first song names a new preset, which can be saved then")
        let twice = draft.add(example(0))
        draft.preset.name = "  Late  "
        draft.add(example(1))
        report(!twice && draft.preset.examples.count == 2 && draft.saved.name == "Late", "presets          a song joins a preset once, and a typed name stays")
        draft.preset.name = " "
        report(!draft.canSave, "presets          a preset without a name can't be saved")

        // Song 11 is in the library twice, as the copy of a song that two albums have.
        let sounds = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.sound.text) })
        guard let doubled = SoundLibrary(songs + [SoundLibrary.Song(id: "copy", sound: songs[11].sound, bpm: songs[11].bpm)]) else { return }
        let quiet = PresetDraft(SongPreset(name: "Quiet", examples: [0, 1, 10].map(example)))
        let closest = quiet.closest(in: doubled, most: 40) { $0 == "copy" ? sounds["song-11"] : sounds[$0] }
        report(closest.count == 40 && Set(closest).isDisjoint(with: ["song-0", "song-1", "song-10"]) && !Set(["copy", "song-11"]).isSubset(of: closest),
               "presets          the closest songs leave out the preset's own and list a copy once")
    }

    /// Presets in the library of the Mac: the songs of hidden albums stay out of them, the keys pick and play one, and a song's
    /// menu adds to one. With a list of its own, so that the Mac's presets are never read or changed.
    @MainActor static func library(report: (Bool, String) -> Void) {
        let suite = "com.lowtechguys.Muskey.presets-selftest", marks = AlbumMarks.defaults
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defaults.removePersistentDomain(forName: suite)
        AlbumMarks.defaults = defaults
        defer {
            defaults.removePersistentDomain(forName: suite)
            AlbumMarks.defaults = marks
        }
        var random = SmartShuffle.Seeded(state: 5)
        let sounds = songs(400, using: &random)
        // Forty albums of ten songs. The last one is an artist's Singles, which its songs' tags don't name.
        let albums = (0 ..< 40).map { a in
            let artist = "Artist \(a)"
            let files = (0 ..< 10).map { n in
                MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(a)/\(n).m4a"), title: "Song \(a * 10 + n)", track: n + 1, disc: 1, duration: 200, keyName: ["Song \(a * 10 + n)", artist, nil])
            }
            return MacAlbum(id: a == 39 ? AlbumShelves.id(artist: artist, shelf: .singles) : MacAlbum.id(artist: artist, album: "Album"), title: "Album", artist: artist,
                            songs: files, untagged: false, added: .distantPast)
        }
        // The last song isn't measured.
        let measured = albums.flatMap(\.songs).enumerated().dropLast().map { i, song in
            WebLibrary.Measured(path: song.url.path, hash: nil, title: song.title, artist: song.artist ?? "", album: "Album", duration: 200, sound: sounds[i].sound.text, bpm: sounds[i].bpm,
                                key: ["Am", "F#m", "Eb", "C"][i % 4])
        }
        let presets = LibraryPresets(defaults: defaults)
        report(!presets.ready && presets.newestFirst.isEmpty, "presets          no presets before the library is analyzed")
        let hidden = LibraryPresets.songs(of: [albums[2].id, albums[39].id], in: albums)
        presets.preview(measured, hidden: hidden)
        let matched = presets.library.map { library in SongPreset.starters.flatMap { PresetMixer.matches($0, in: library) } } ?? []
        report(hidden.count == 20 && presets.library?.count == 380 && !matched.isEmpty && hidden.isDisjoint(with: matched),
               "presets          the songs of hidden albums and hidden Singles are never picked")
        let keyed = (0 ..< 4).map { presets.item(albums[0].songs[$0].url.path)?.key }
        report(keyed.map { $0?.tonic } == [9, 6, 3, 0] && keyed.map { $0?.minor } == [true, true, false, false],
               "presets          the keys in the songs' tags count in the order of a queue")
        let unlisted = albums[2].songs[0].url.path
        report(presets.example(unlisted) != nil && presets.item(unlisted)?.sound?.direction.count == SoundHeads.size,
               "presets          a song of a hidden album can still be an example, and its album is shuffled by how it sounds")

        let model = AlbumCabinetModel()
        model.presets = presets
        model.previewView(.presets)
        var played: [String] = [], notes: [String] = [], edited: PresetSheetModel?
        model.playPreset = { played.append($0.id) }
        model.onPresetNote = { notes.append($0) }
        model.onEditPreset = { edited = $0 }
        for (i, name) in ["Older", "Newer"].enumerated() {
            presets.change { $0.save(SongPreset(id: name, name: name, examples: [presets.example(albums[i].songs[0].url.path)!], now: Date(timeIntervalSince1970: Double(i + 1)))) }
        }
        let order = presets.newestFirst.map(\.id)
        report(Array(order.prefix(3)) == ["Newer", "Older", "muskey.sleep"] && order.count == SongPreset.starters.count + 2, "presets          the newest preset comes first, and Muskey's last")
        let nothing = model.handlePresetsKey(kVK_Return)
        for key in [kVK_RightArrow, kVK_RightArrow, kVK_Return, kVK_DownArrow, kVK_LeftArrow, kVK_Return] { _ = model.handlePresetsKey(key) }
        report(!nothing && played == ["Older", order[order.count - 2]] && !model.handlePresetsKey(kVK_ANSI_S), "presets          the arrows pick a preset and Return plays it")

        let songs = albums[1].songs
        model.add(Array(songs[0 ... 2]), to: presets.list["Older"]!)
        model.add([songs[1]], to: presets.list["Older"]!)
        model.add([songs[5]], to: presets.list["Older"]!)
        report(presets.list["Older"]?.examples.count == 5 && notes == ["Added 3 songs to “Older”", "Already in “Older”", "Added “Song 15” to “Older”"],
               "presets          Add to preset adds the songs picked, each of them once")
        model.add([songs[7], albums[39].songs[9]], to: presets.list["Older"]!)
        report(edited?.waiting.map(\.id) == [albums[39].songs[9].url.path] && edited?.draft.preset.examples.count == 6 && presets.list["Older"]?.examples.count == 5,
               "presets          a song without measures opens the preset, where it waits for them")
        model.newPreset(with: [songs[0]])
        edited?.query = "Song"
        var closed = 0
        edited?.close = { closed += 1 }
        for _ in 0 ..< 3 { edited?.escape() }
        report(edited?.query == "" && edited?.warned == true && closed == 1, "presets          Escape clears the search, warns about unsaved changes, then closes the editor")
        edited?.save()
        report(presets.newestFirst.first?.name == "Like “Song 10”", "presets          New preset from a song's menu is named after the song")
        model.pickedPreset = "Newer"
        model.deletePreset(presets.list["Newer"]!)
        report(!presets.newestFirst.contains { $0.id == "Newer" } && model.pickedPreset == nil, "presets          Delete preset takes it out of the library")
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
                print("\n\(preset.name)")
                for (path, song) in queue.compactMap({ path in presets.songs[path].map { (path, $0) } }) {
                    let item = presets.item(path)
                    let key = item?.key.map { "\(SmartShuffle.camelotNumber($0))\($0.minor ? "A" : "B")" } ?? "–", energy = (presets.library?.place(.energy, of: path) ?? 0) * 100
                    print("  " + key.padding(toLength: 4, withPad: " ", startingAt: 0) + String(format: "%4.0f BPM  energy %3.0f  ", item?.bpm ?? 0, energy)
                        + "\(song.artist) · \(song.title)")
                }
            }
            exit(presets.library == nil ? 1 : 0)
        }
    }
}

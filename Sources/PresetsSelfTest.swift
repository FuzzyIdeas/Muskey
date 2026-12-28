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
            var sound = SongSound(features: features, confidences: ["electric_guitar": i % 3 == 0 ? 0.6 : 0.01, "singing": i % 4 == 0 ? 0.01 : 0.7, "drum_kit": loud * 0.8],
                                  danceability: near(1 + loud, 0.1), onsets: near(1 + loud * 5, 0.3), brightness: near(900 + loud * 2500, 100),
                                  loudness: near(-20 + loud * 13, 0.5), range: 6)!
            // Bass, drums, other, vocals, guitar, piano and winds, as the separation model would hear them.
            sound.keep(stems: [Float(loud) * 0.7, Float(loud) * 0.8, 0.1, i % 4 == 0 ? 0 : 0.6, i % 3 == 0 ? 0.7 : 0, i % 5 == 0 ? 0.7 : 0, 0])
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
        let telling = PresetMixer.telling(quiet, in: library)
        report(telling.contains { $0.trait == .energy && $0.range.middle < 0.3 }, "presets          the four songs have their low energy in common")

        // Every artist plays one kind of song: quiet ones, loud ones or the ones between. A queue stays with a few of them that
        // sound alike.
        let pool = PresetMixer.pool(quiet, in: library)
        func artist(_ id: String) -> String { let i = Int(id.dropFirst(5))!; return "Artist \(i % 10)-\(i / 10 % 12)" }
        func item(_ id: String) -> (item: SmartShuffle.Item, title: String)? {
            guard let i = Int(id.dropFirst(5)) else { return nil }
            return (SmartShuffle.Item(id: id, artist: artist(id) + (i % 9 == 0 ? ", A Guest" : ""), album: "", sound: library.heard(id)), i % 70 == 0 ? "Encore (Live \(i))" : "Song \(i)")
        }
        let first = PresetMixer.queue(of: pool, song: item, using: &random)
        let second = PresetMixer.queue(of: pool, song: item, seldom: Set(first), using: &random)
        let artists = Dictionary(grouping: first, by: artist).mapValues(\.count)
        report(first.count == PresetMixer.length && Set(first).count == first.count && artists.count <= 10 && artists.values.max()! <= PresetMixer.mostByOne,
               "presets          a queue has \(first.count) songs by \(artists.count) artists, at most \(artists.values.max()!) by one")
        report(Set(first).intersection(second).count < PresetMixer.length * 2 / 3, "presets          the next queue shares \(Set(first).intersection(second).count) songs with it")
        report(first.count { item($0)!.title.hasPrefix("Encore") } <= 1, "presets          a song in several versions plays once")

        // Two artists that sound the same and one that doesn't: the odd one out hardly ever joins.
        func candidates(_ name: String, _ songs: Int, _ direction: [Float]) -> [PresetMixer.Candidate] {
            (0 ..< songs).map { PresetMixer.Candidate(id: "\(name) \($0)", names: .init(artist: name, title: "\(name) \($0)"), weight: 1, direction: direction) }
        }
        let crowd = (0 ..< 6).flatMap { candidates("Alike \($0)", 7, [1, 0.2]) } + (0 ..< 6).flatMap { candidates("Other \($0)", 7, [-0.2, 1]) }
        let casts = (0 ..< 50).map { _ in PresetMixer.cast(crowd, using: &random) }
        let mixed = casts.filter { Set($0.map { $0.prefix(5) }).count > 1 }.count
        report(mixed <= 2 && Set(casts.compactMap { $0.first?.prefix(5) }).count == 2, "presets          the artists of a queue sound alike (\(mixed) of 50 were mixed)")

        // What Noiseblend knows parts artists that sound the same, and one that it doesn't know goes by the sound.
        let answer = #"{"artists":[{"genres":["folk"],"playlists":3},{"genres":["folk"],"playlists":90},null,{"genres":["metal"],"playlists":90},{"genres":[],"playlists":1}],"pairs":[[0,1,0.4,0.02],[1,3,0,0.03],[1,9,1,1]]}"#
        let names = ["ada", "bo", "cy", "dee", "eve"], day0 = Date(timeIntervalSince1970: 1_000_000)
        let ties = ArtistTies.parse(Data(answer.utf8), names: names, at: day0) ?? ArtistTies(), index = ArtistTies.Index(ties)
        report(index.tie("ada", "bo") == 0.8 && index.tie("bo", "ada") == 0.8 && index.tie("ada", "dee") == 0 && index.tie("bo", "dee") == 0.1 && index.tie("ada", "cy") == nil
            && index.tie("ada", "eve") == nil && ArtistTies.parse(Data(answer.utf8), names: ["ada"], at: day0) == nil
            && (try? JSONDecoder().decode(ArtistTies.self, from: JSONEncoder().encode(ties))) == ties,
            "artist ties      genres and playlists relate two artists, and nothing is known of the others")
        report(ArtistTies.asked(["Bo feat. Cy", "Ada, Bo", "bo", "Various Artists", ""]) == ["ada", "bo"] && !ties.isDue(for: ["ada"], at: day0.addingTimeInterval(86400 * 20))
            && ties.isDue(for: ["ada", "new"], at: day0.addingTimeInterval(86400 * 2)) && !ties.isDue(for: ["new"], at: day0.addingTimeInterval(3600)) && ties.isDue(for: ["ada"], at: day0.addingTimeInterval(86400 * 31)),
            "artist ties      the first artists of the songs are asked about once a month, or a day later for new ones")
        let twins = (0 ..< 12).flatMap { candidates($0 < 6 ? "folk \($0)" : "metal \($0)", 7, [1, 0.2]) }
        let tied = (0 ..< 50).filter { _ in
            Set(PresetMixer.cast(twins, ties: { $0.prefix(4) == $1.prefix(4) ? 1 : 0 }, using: &random).map { $0.prefix(4) }).count > 1
        }.count
        report(tied <= 2, "artist ties      artists that sound the same but don't belong together stay apart (\(tied) of 50 were mixed)")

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
        verdicts(quiet, library, example, item: item, using: &random, report: report)
        taste(quiet, library, example, report: report)
        report(PresetCover.draw(PresetCover.Look(quiet), name: quiet.name, pixels: 200)?.width == 200 && PresetCover.Look(quiet).energy < 0.4,
               "presets          a cover drawn from the examples")
        instruments(songs, library, example, using: &random, report: report)
        art(quiet, report: report)
        draft(songs, library, example, report: report)
    }

    /// Likes and exclusions: what they change in a queue, and how they travel between devices.
    private static func verdicts(_ quiet: SongPreset, _ library: SoundLibrary, _ example: (Int) -> SongPreset.Example, item: (String) -> (item: SmartShuffle.Item, title: String)?,
                                 using random: inout SmartShuffle.Seeded, report: (Bool, String) -> Void) {
        let day = Date(timeIntervalSince1970: 1_000_000), before = PresetMixer.pool(quiet, in: library)
        let out = before.best.prefix(3).map { Int($0.dropFirst(5))! }
        var judged = quiet
        for i in out { judged.judge(example(i), .excluded, now: day) }
        let pool = PresetMixer.pool(judged, in: library), ids = Set(out.map { "song-\($0)" })
        var passed: Set<String> = []
        let closest = PresetMixer.closest(to: judged, in: library, passed: &passed) { id in Int(id.dropFirst(5)).map { example($0).sound } }
        var seen: Set<String> = []
        for _ in 0 ..< 20 { seen.formUnion(PresetMixer.queue(of: pool, song: item, using: &random)) }
        let stay = Set(pool.best).intersection(before.best).count
        report(ids.isDisjoint(with: pool.best + pool.more) && ids.isDisjoint(with: seen) && ids.isDisjoint(with: closest.songs) && !seen.isEmpty && !closest.songs.isEmpty,
               "blend verdicts   excluded songs are in none of 20 queues, nor among the closest songs (\(stay) of \(before.best.count) matches stay)")

        // One exclusion is about the song, two about the artist, and a like or an example speaks for the artist.
        func by(_ artist: String, _ i: Int) -> SongPreset.Example { SongPreset.Example(title: "Take \(i)", artist: artist, duration: 200, sound: example(i).sound) }
        var artists = SongPreset(name: "Artists")
        artists.judge(by("Ada, A Guest", 1), .excluded, now: day)
        let one = PresetMixer.favour(artists)
        artists.judge(by("Ada", 2), .excluded, now: day)
        artists.judge(by("Bo", 3), .liked, now: day)
        let two = PresetMixer.favour(artists)
        artists.judge(by("Ada", 4), .liked, now: day)
        report(one.isEmpty && two["ada"]! < 0.2 && two["bo"]! > 1 && PresetMixer.favour(artists)["ada"] == nil, "blend verdicts   an artist plays less from the second excluded song on")

        // An example that is excluded is none any more, and a plus lets it in again.
        var preset = quiet
        preset.judge(quiet.examples[0], .excluded, now: day)
        let left = preset.examples.count
        preset.add(quiet.examples[0])
        report(left == quiet.examples.count - 1 && preset.examples.count == quiet.examples.count && preset.songs(.excluded).isEmpty && preset.verdict(on: quiet.examples[0].sound) == nil,
               "blend verdicts   an excluded example leaves the songs, and comes back when it is added")

        // A like on one device, an exclusion on another and a new name on a third all stay, in whatever order they meet, and
        // also after a version that doesn't know them saved the preset.
        var phone = SongPresetList(), mac = SongPresetList(), old = SongPresetList()
        phone.save(quiet, now: day)
        mac.merge(phone)
        phone.judge(example(100), .liked, in: quiet.id, now: day.addingTimeInterval(30))
        mac.judge(example(101), .excluded, in: quiet.id, now: day.addingTimeInterval(10))
        var renamed = quiet
        renamed.name = "Quieter"
        old.save(renamed, now: day.addingTimeInterval(20))
        phone.judge(example(1), .liked, in: "muskey.calm", now: day)
        var one1 = phone, one2 = old
        one1.merge(mac); one1.merge(old)
        one2.merge(mac); one2.merge(phone)
        let read = (try? JSONEncoder().encode(one1)).flatMap { try? JSONDecoder().decode(SongPresetList.self, from: $0) }
        let end = one1[quiet.id]
        report(one1 == one2 && read == one1 && end?.name == "Quieter" && end?.songs(.liked).count == 1 && end?.songs(.excluded).count == 1
            && one1["muskey.calm"]?.songs(.liked).count == 1 && one1["muskey.calm"]?.ranges == SongPreset.starters.first { $0.id == "muskey.calm" }?.ranges,
            "blend verdicts   what was said on two devices meets, with a name from a third")
        one1.judge(example(101), nil, in: quiet.id, now: day.addingTimeInterval(40))
        one1.merge(one2)
        one2.merge(one1)
        // An editor that was open before the like saves without it.
        one2.save(renamed, now: day.addingTimeInterval(50))
        report(one2[quiet.id]?.songs(.excluded).isEmpty == true && one2[quiet.id]?.songs(.liked).count == 1, "blend verdicts   an exclusion that was taken back stays so, and an open editor loses no like")
        one2.remove(quiet.id, now: day.addingTimeInterval(60))
        one2.merge(one1)
        report(one2[quiet.id]?.removed == true && one2[quiet.id]?.verdicts.isEmpty == true, "blend verdicts   a deleted blend keeps nothing")
    }

    /// What the exclusions have in common, and what Gemini says about the names of the songs.
    private static func taste(_ quiet: SongPreset, _ library: SoundLibrary, _ example: (Int) -> SongPreset.Example, report: (Bool, String) -> Void) {
        let day = Date(timeIntervalSince1970: 1_000_000), pool = PresetMixer.pool(quiet, in: library), crowd = pool.best.prefix(60).map { library.index[$0]! }
        // The instrument that the matching songs differ in the most.
        let trait = SongTrait.instruments.max { a, b in
            func apart(_ trait: SongTrait) -> Double {
                let places = pool.best.map { library.place(trait, of: $0)! }, mean = places.reduce(0, +) / Double(places.count)
                return places.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            }
            return apart(a) < apart(b)
        }!
        func place(_ id: String) -> Double { library.place(trait, of: id)! }
        func judged(_ ids: [String], by artist: (Int) -> String) -> [SongTrait: PresetMixer.Lean] {
            var preset = SongPreset(name: "Judged")
            for (i, id) in ids.enumerated() {
                var song = example(Int(id.dropFirst(5))!)
                song.artist = artist(i)
                preset.judge(song, .excluded, now: day)
            }
            return PresetMixer.taste(preset, in: library, crowd: crowd)
        }
        let byAmount = pool.best.sorted { (place($0), $0) < (place($1), $1) }, least = Array(byAmount.prefix(5)), usual = stride(from: 5, to: byAmount.count, by: byAmount.count / 4).map { byAmount[$0] }
        let learned = judged(least) { "Artist \($0)" }[trait]
        report((learned?.strength ?? 0) > 0 && learned!.worth(1) > learned!.worth(0) && judged(usual) { "Artist \($0)" }[trait] == nil,
               "blend taste      five excluded songs with the least \(trait.name.lowercased()) say something about it, and \(usual.count) that differ don't")
        report(judged(least) { _ in "One Artist" }.isEmpty, "blend taste      the songs of one artist say nothing about a trait")

        // Gemini's answers: when it is asked, what they are worth, and what they change.
        var preset = quiet
        let ids = pool.best + pool.more, sounds = ids.map { SongSound.id(example(Int($0.dropFirst(5))!).sound) }, named = Dictionary(zip(ids, sounds)) { a, _ in a }
        var matches = NameMatches()
        let first = matches.due(preset, songs: sounds, now: day)
        matches.keep(Dictionary(sounds.enumerated().map { ($1, $0 % 2 == 0 ? 950 : 40) }) { a, _ in a }, for: preset.id, stamp: NameMatches.stamp(preset)!, at: day)
        let again = matches.due(preset, songs: sounds, now: day.addingTimeInterval(60))
        preset.judge(example(100), .excluded, now: day)
        let soon = matches.due(preset, songs: sounds, now: day.addingTimeInterval(60)), later = matches.due(preset, songs: sounds, now: day.addingTimeInterval(600))
        report(first?.songs.count == sounds.count && first?.wait == 0 && again == nil && soon?.wait == 240 && later?.wait == 0
            && NameMatches.stamp(SongPreset(name: "Only a name")) == nil && matches.due(SongPreset(name: "Only a name"), songs: sounds, now: day) == nil,
            "blend names      a blend is asked about once, and again after a change, five minutes later at the soonest")
        let worth = matches.worth(in: quiet.id), without = PresetMixer.pool(quiet, in: library, names: nil), with = PresetMixer.pool(quiet, in: library, names: { named[$0].flatMap { worth[$0] } })
        let liked = Set(ids.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)), before = Double(without.best.filter(liked.contains).count) / Double(without.best.count)
        let after = Double(with.best.filter(liked.contains).count) / Double(max(with.best.count, 1))
        report(without.best == pool.best && without.more == pool.more && after > before + 0.2 && worth.values.allSatisfy { abs($0) <= 1 },
               "blend names      the songs that fit by name come first (\(Int(before * 100))% and then \(Int(after * 100))% of the matches)")
        let request = NameMatches.request(preset, songs: [("Say \"Hi\"", "Ada"), ("Two", "Bo")]), input = request["input"] as? String ?? "", questions = request["questions"] as? [String: [String: String]] ?? [:]
        let reply = NameMatches.read(Data(#"{"answers":{"1":{"type":"noul","noul":0.25,"confidence":0.75},"0":{"noul":0.9}},"usage":{"total_input_tokens":120}}"#.utf8), count: 2)
        report(input.contains("threw out of it:\n{") && input.contains(preset.examples[0].title) && questions["0"]?["instructions"]?.hasSuffix(#"{"title": "Say \"Hi\"", "artist": "Ada"}"#) == true
            && JSONSerialization.isValidJSONObject(request) && reply?.answers == [900, 250] && reply?.tokens == 120 && NameMatches.read(Data(#"{"answers":{"0":{"noul":0.9}}}"#.utf8), count: 2) == nil,
            "blend names      the question names the songs, and an answer that lacks one doesn't count")
        var phone = NameMatches()
        phone.keep(["a": 100], for: quiet.id, stamp: "old", at: day.addingTimeInterval(-50))
        phone.merge(matches)
        let read = (try? JSONEncoder().encode(phone)).flatMap { try? JSONDecoder().decode(NameMatches.self, from: $0) }
        report(phone == matches && read == matches, "blend names      a device takes the newer answers of another")
    }

    /// The instruments of the songs, and what a preset wants of them.
    private static func instruments(_ songs: [SoundLibrary.Song], _ library: SoundLibrary, _ example: (Int) -> SongPreset.Example, using random: inout SmartShuffle.Seeded,
                                    report: (Bool, String) -> Void) {
        func amount(_ instrument: SongTrait, _ id: String) -> Double { Double(library.amounts(of: instrument)![library.index[id]!]) }
        var bare = songs[3].sound
        bare.stems = nil
        let full = songs[3].sound.text, plain = bare.text
        report(SongSound(text: full)?.stems == songs[3].sound.stems && SongSound(text: plain)?.text == plain && SongSound.mark(full) == SongSound.mark(plain) && full != plain
            && SongSound.hasStems(full) && !SongSound.hasStems(plain) && SongSound.fuller(plain, full) == full && SongSound.fuller(full, plain) == full
            && SongSound.fuller(plain, songs[4].sound.text) == plain && AnalysisTags.change(.init(sound: songs[3].sound), over: TagEdit.Tags(sound: plain)) != nil
            && AnalysisTags.change(.init(sound: bare), over: TagEdit.Tags(sound: full)) == nil,
            "instruments      a song keeps its instruments in its tags, and stays the same song before and after they are heard")
        let guess = SoundHeads.shared!.amounts(bare)
        report(guess.count == SongTrait.instruments.count && guess.allSatisfy { (0 ... 1).contains($0) } && amount(.electricGuitar, "song-3") > 0.6 && amount(.acousticGuitar, "song-3") < 0.1,
               "instruments      a song that wasn't separated has estimated amounts, and the classifier says which guitar it is")

        var preset = SongPreset(name: "Late")
        preset.only(.piano)
        let solo = preset.instruments
        preset.only(.piano)
        report(solo[.piano] == 1.5 && solo[.vocals] == 0 && solo.count == SongTrait.instruments.count && preset.instruments.isEmpty && !preset.hasWishes, "instruments      only the piano, and back")
        preset.only(.rap)
        let rap = preset.instruments
        preset.instruments = [.vocals: 0]
        let mute = PresetMixer.instruments(of: preset, in: library)[.rap]
        preset.toggle(.rap, at: mute ?? 1)
        report(rap[.vocals] == 1 && rap[.rap] == 1.5 && mute == 0 && preset.instruments[.vocals] == 1, "instruments      rap goes with the vocals")
        preset.instruments = [:]
        preset.set(.vocals, to: SongPreset.caught(-0.2))
        let quiet = PresetMixer.matches(preset, in: library)
        report(preset.hasWishes && quiet.count >= 40 && quiet.allSatisfy { amount(.vocals, $0) < 0.1 }, "instruments      no song with vocals while they are off (\(quiet.count) matches)")
        preset.set(.piano, to: 1.5)
        preset.set(.electricGuitar, to: 1.5)
        let either = PresetMixer.matches(preset, in: library)
        let piano = either.filter { amount(.piano, $0) > 0.5 && amount(.electricGuitar, $0) < 0.1 }.count, guitar = either.filter { amount(.electricGuitar, $0) > 0.5 && amount(.piano, $0) < 0.1 }.count
        report(either.allSatisfy { amount(.vocals, $0) < 0.1 && max(amount(.piano, $0), amount(.electricGuitar, $0)) > 0.5 } && piano > 5 && guitar > 5,
               "instruments      with the piano and the guitar raised, \(piano) songs have only the piano and \(guitar) only the guitar")
        preset.set(.drums, to: 0.4)
        let soft = PresetMixer.matches(preset, in: library)
        func mean(_ ids: [String]) -> Double { ids.reduce(0) { $0 + amount(.drums, $1) } / Double(max(ids.count, 1)) }
        report(mean(soft) < mean(either) * 0.8, String(format: "instruments      drums turned down: %.2f of them in the matches, %.2f before", mean(soft), mean(either)))

        // Four songs without vocals turn the vocals down, until somebody sets them by hand.
        var from = SongPreset(name: "From songs", examples: [0, 4, 8, 12].map(example))
        let found = PresetMixer.instruments(of: from, in: library)
        from.set(.vocals, to: 1)
        let set = PresetMixer.instruments(of: from, in: library)[.vocals], range = PresetMixer.ranges(of: from, in: library)[.vocals]
        from.reset(.vocals)
        report(found[.vocals]! < 0.7 && set == 1 && range == nil && PresetMixer.instruments(of: from, in: library)[.vocals] == found[.vocals] && found[.piano]! > 0.6,
               String(format: "instruments      songs without vocals turn them down to %.0f%%, and a value set by hand replaces that", found[.vocals]! * 100))
        report(SongPreset.caught(1.02) == 1 && SongPreset.caught(1.9) == 1.5 && SongPreset.caught(0.5) == 0.5, "instruments      a slide catches at 100%")

        // Sleep as a version without the circles saved it, with the vocals and the drums among its ranges.
        let old = Data(#"{"id":"muskey.sleep","name":"Sleep","ranges":{"energy":{"middle":0.04,"spread":0.08},"vocals":{"middle":0.1,"spread":0.2}},"made":0,"changed":5}"#.utf8)
        let sleep = try? JSONDecoder().decode(SongPreset.self, from: old), starter = SongPreset.starters.first { $0.id == "muskey.sleep" }!
        var loud = starter
        loud.instruments = [:]
        let kept = (try? JSONEncoder().encode(loud)).flatMap { try? JSONDecoder().decode(SongPreset.self, from: $0) }
        report(sleep?.instruments == starter.instruments && sleep?.ranges == starter.ranges && sleep?.changed == 5 && kept?.instruments == [:],
               "instruments      Sleep from an older version gets its circles, and circles that were reset stay so")

        // Songs in four groups by their instruments, alike in everything else.
        let items = (0 ..< 32).map { i in
            SmartShuffle.Item(id: "i\(i)", artist: "Artist \(i)", album: "",
                              sound: SoundLibrary.Heard(places: SongTrait.allCases.map { _ in 0.5 }, direction: [1, 0], amounts: SongTrait.instruments.indices.map { $0 == i % 4 ? 0.8 : 0.1 }))
        }
        var together = 0
        for _ in 0 ..< 20 {
            let order = SmartShuffle.order(items, using: &random).map { Int($0.dropFirst())! % 4 }
            together += zip(order, order.dropFirst()).filter { $0 == $1 }.count
        }
        report(together > 20 * 31 / 2, "instruments      a song with the same instruments follows in \(together * 100 / (20 * 31))% of steps, 23% by chance")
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
        func close(_ passed: inout Set<String>, most: Int) -> PresetMixer.Closest {
            PresetMixer.closest(to: quiet.preset, in: doubled, passed: &passed, most: most) { $0 == "copy" ? sounds["song-11"] : sounds[$0] }
        }
        var passed: Set<String> = []
        let closest = close(&passed, most: 40).songs
        report(closest.count == 40 && Set(closest).isDisjoint(with: ["song-0", "song-1", "song-10"]) && !Set(["copy", "song-11"]).isSubset(of: closest),
               "presets          the closest songs leave out the preset's own and list a copy once")
        // Refresh goes through all of the songs that match, and then starts over.
        let all = close(&passed, most: .max), first = close(&passed, most: 12)
        var shown: [String] = [], rounds = 0
        repeat {
            let next = close(&passed, most: 12)
            shown += next.songs
            passed.formUnion(next.songs.compactMap { sounds[$0 == "copy" ? "song-11" : $0].map { String(SongSound.mark($0)) } })
            rounds += 1
        } while shown.count < all.songs.count && rounds < 50
        report(first.more && !all.more && shown == all.songs && close(&passed, most: 12) == first && passed.isEmpty,
               "presets          Refresh shows every song that matches once, then starts over (\(all.songs.count) songs)")
        let long = SongPreview.part(of: 240), short = SongPreview.part(of: 21), middling = SongPreview.part(of: 46)
        report(long.start == 80 && long.seconds == 30 && short.start == 0 && short.seconds == 21 && middling.start + middling.seconds <= 46,
               "presets          a preview starts at a third of a song and stays inside it")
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
               "presets          Add to blend adds the songs picked, each of them once")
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
            let ear = StemSampler.installed ? InstrumentEar { false } : nil
            // Stop in the middle of the first song leaves its file alone, and the song waits for the next time.
            if ear != nil, let url = files.first, let hash = ContentHash.of(url) {
                for wait in [0.05, 0.6, 1.2] {
                    let work = Task { await WebLibrary.shared.measure(url, instruments: ear) { $0.map { _ in nil } } }
                    try? await Task.sleep(for: .seconds(wait))
                    work.cancel()
                    let started = Date(), done = await work.value, left = done == nil && ContentHash.of(url) == hash
                    if !left { failures += 1 }
                    print(String(format: "stopped after %.2f s: %@, %.2f s until it ended", wait, left ? "file untouched, tried again later" : "CHANGED or recorded as \(String(describing: done))",
                                 Date().timeIntervalSince(started)))
                }
            }
            for url in files {
                func dates() -> (Date?, Date?, Int) {
                    let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey, .fileSizeKey])
                    return (values?.creationDate, values?.addedToDirectoryDate, values?.fileSize ?? 0)
                }
                let before = dates(), old = try? await TagEdit.read(url), started = Date()
                let done = await WebLibrary.shared.measure(url, instruments: ear) { $0.map { _ in nil } }
                let time = Date().timeIntervalSince(started), after = dates(), new = try? await TagEdit.read(url)
                let kept = old.map { old in new.map { $0.title == old.title && $0.artist == old.artist && $0.album == old.album && $0.track == old.track } ?? false } ?? false
                let sameAge = before.0.flatMap { a in after.0.map { abs($0.timeIntervalSince(a)) < 1 } } ?? false
                if done != true || !kept || !sameAge { failures += 1 }
                print(String(format: "%@ %.1f s, tag %d characters, file %+d bytes, names %@, date made %@, %@", done == true ? "measured" : done == false ? "skipped " : "refused ", time,
                             new?.sound?.count ?? 0, after.2 - before.2, kept ? "kept" : "CHANGED", sameAge ? "kept" : "CHANGED", url.lastPathComponent))
                if let sound = SongSound(text: new?.sound), let heads = SoundHeads.shared {
                    var bare = sound
                    bare.stems = nil
                    print("  heard     \(sound.stems == nil ? "nothing" : amounts(heads.amounts(sound)))\n  estimated \(amounts(heads.amounts(bare)))")
                }
            }
            let again = Date()
            for url in files { _ = await WebLibrary.shared.measure(url, instruments: ear) { $0.map { _ in nil } } }
            print(String(format: "%d files, a second run took %.2f s", files.count, Date().timeIntervalSince(again)))
            // What a device gets: the measures, and an empty one for each song that can't be measured, which nobody counts.
            let index = FolderIndex(roots: [0], folders: [FolderIndex.Folder(path: root.path, id: "f0", name: root.lastPathComponent, parent: nil)],
                                    songs: files.enumerated().map { i, url in
                                        FolderIndex.Song(url: url, id: "s\(i)", name: url.lastPathComponent, search: url.lastPathComponent.lowercased(), added: .distantPast, folder: 0)
                                    }, newest: [], songIDs: [:], folderIDs: [:], full: false)
            let count = await WebLibrary.shared.unmeasured(index), sent = await WebLibrary.shared.sounds(index, since: nil)
            print("\(count.total - count.left.count) of \(count.total) songs measured, \(sent.songs?.values.count { $0.isEmpty } ?? 0) sent as not measurable")
            await WebLibrary.shared.saveNow()
            exit(failures)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(7200))
        exit(2)
    }

    private static func amounts(_ amounts: [Float]) -> String {
        zip(SongTrait.instruments, amounts).map { "\($0.short.lowercased()) \(Int(($1 * 100).rounded()))" }.joined(separator: ", ")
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
                    if let heard = item?.sound { print("       " + amounts(heard.amounts)) }
                }
            }
            exit(presets.library == nil ? 1 : 0)
        }
    }
}

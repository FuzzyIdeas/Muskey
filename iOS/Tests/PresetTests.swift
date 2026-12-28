import CarPlay
import XCTest
@testable import Muskey

/// The presets on the iPhone: which songs count as measured, the queue of a preset, Shuffle inside it, and the lists that
/// devices exchange.
@MainActor
final class PresetTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "presets-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func song(_ i: Int) -> Song {
        Song(id: "local:Artist \(i % 17)/Song \(i).m4a", source: .local(path: "Artist \(i % 17)/Song \(i).m4a"), title: "Song \(i)", artist: "Artist \(i % 17)",
             album: "Album \(i % 17)", trackNumber: i, discNumber: 1, duration: 200, size: 1_000_000, contentHash: "h\(i)")
    }

    private func measuredModel(_ count: Int = 120) async -> AppModel {
        let model = MockServices.model(scenario: "empty")
        model.library.localSongs = (0 ..< count).map(song)
        for song in model.library.localSongs { model.sounds.keep(try! XCTUnwrap(MockServices.sound(of: song)).text, for: song) }
        await model.sounds.refresh()
        return model
    }

    func testPresetsShowOnceEnoughSongsAreMeasured() async {
        let few = await measuredModel(10)
        XCTAssertTrue(few.shownPresets.isEmpty)
        let model = await measuredModel()
        XCTAssertEqual(model.sounds.measured, 120)
        XCTAssertEqual(model.shownPresets.count, SongPreset.starters.count)
    }

    func testSearchBySound() async throws {
        let model = await measuredModel()
        for i in model.library.localSongs.indices {
            model.library.localSongs[i].bpm = Double(60 + i)
            model.library.localSongs[i].key = i % 2 == 0 ? "Am" : "C"
        }
        func titles(_ query: String) -> [String] { model.find(query).compactMap { if case let .song(song) = $0.hit { song.title } else { nil } } }
        XCTAssertEqual(Set(titles("100 bpm")), Set((37 ... 43).map { "Song \($0)" }))
        XCTAssertEqual(titles("100 bpm").first, "Song 40", "the closest tempo comes first")
        XCTAssertEqual(titles("Am").count, 60)
        let drums = model.find("drums")
        XCTAssertFalse(drums.isEmpty)
        XCTAssertTrue(drums.allSatisfy { $0.values.first?.hasPrefix("Drums ") == true })
        XCTAssertTrue(model.library.jump("drums").isEmpty, "Siri looks for names only")
        // A song that plays two semitones up is in the key that its row shows.
        let moved = model.library.localSongs[0]
        model.player.memory.save(SongMemory(semitones: 2), for: moved)
        XCTAssertFalse(titles("Am").contains(moved.title))
        XCTAssertTrue(titles("Bm").contains(moved.title))
    }

    func testAPresetPlaysItsQueueAndShuffleMakesANewOne() async throws {
        let model = await measuredModel()
        let preset = try XCTUnwrap(model.shownPresets.first)
        let songs = model.newQueue(of: preset)
        XCTAssertEqual(songs.count, PresetMixer.length)
        XCTAssertEqual(Set(songs.map(\.id)).count, songs.count)
        model.player.nextPreset(songs)
        await model.player.play(songs[0], context: .preset(id: preset.id))
        XCTAssertEqual(model.player.contextSongs.map(\.id), songs.map(\.id))
        XCTAssertEqual(model.playingPreset, preset.id)
        XCTAssertTrue(model.player.hasNext)
        // Shuffle keeps the song that plays, and the others are a new queue.
        XCTAssertTrue(model.player.reshuffle())
        let next = model.player.contextSongs
        XCTAssertEqual(next.first?.id, songs[0].id)
        XCTAssertNotEqual(next.map(\.id), songs.map(\.id))
        XCTAssertLessThan(Set(next.map(\.id)).intersection(songs.map(\.id)).count, PresetMixer.length)
        // Another list ends the preset.
        await model.player.play(songs[1], context: .album(id: songs[1].albumID))
        XCTAssertNil(model.playingPreset)
    }

    /// The key and the tempo that a song plays in count for what follows it: its shift, its speed and its half or double time.
    func testTheShuffleKnowsTheKeyThatASongPlaysIn() async throws {
        let model = await measuredModel(40)
        var tune = model.library.localSongs[0]
        tune.key = "Am"
        tune.bpm = 80
        XCTAssertEqual(model.shuffleItem(tune).key?.tonic, 9)
        model.player.memory.save(SongMemory(semitones: -3, speed: 1.25, bpmScale: 2), for: tune)
        defer { model.player.memory.save(SongMemory(), for: tune) }
        let item = model.shuffleItem(tune)
        XCTAssertEqual(item.key?.tonic, 6)
        XCTAssertEqual(item.key?.minor, true)
        XCTAssertEqual(try XCTUnwrap(item.bpm), 200, accuracy: 0.01)
        // With Keep tempo, every song plays at one speed.
        model.player.toggleKeepTempo()
        XCTAssertEqual(try XCTUnwrap(model.shuffleItem(tune).bpm), 160, accuracy: 0.01)
        model.player.toggleKeepTempo()
        XCTAssertEqual(item.sound?.places.count, SongTrait.allCases.count)
    }

    // MARK: Painted covers

    private func jpeg(_ tone: CGFloat) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).image { context in
            UIColor(hue: tone, saturation: 0.6, brightness: 0.7, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
        }
        return try XCTUnwrap(PresetArt.jpeg(XCTUnwrap(image.pngData())))
    }

    /// The device and its Mac end with the same pictures, whichever of them painted.
    func testPicturesGoBothWays() async throws {
        PresetArt.testFolder = folder.appending(path: "art")
        defer { PresetArt.testFolder = nil }
        let model = await measuredModel(40), mac = try XCTUnwrap(model.mac as? MockMac)
        let here = try jpeg(0.1), there = try jpeg(0.6)
        let sent = try XCTUnwrap(PresetArt.keep(here)), wanted = PresetArt.id(of: there)
        mac.presetPictures = [wanted: there]
        var calm = try XCTUnwrap(model.presets["muskey.calm"]), sleep = try XCTUnwrap(model.presets["muskey.sleep"])
        calm.art = SongPreset.Art(id: sent)
        sleep.art = SongPreset.Art(id: wanted)
        XCTAssertNil(PresetCover.Look(sleep).art, "the cover has its grooves alone until the picture is here")
        model.presets.save(calm)
        model.presets.save(sleep)
        await model.syncPresetArt()
        XCTAssertEqual(mac.presetPictures[sent], here)
        XCTAssertEqual(PresetArt.data(wanted), there)
        XCTAssertEqual(PresetCover.Look(sleep).art, wanted)
    }

    /// New cover without a key here: the Mac paints. A cover that is painted during Save goes to the saved preset, and one
    /// that fails says why.
    func testTheMacPaintsForADeviceWithoutAKey() async throws {
        PresetArt.testFolder = folder.appending(path: "art")
        defer { PresetArt.testFolder = nil }
        let model = await measuredModel(40), mac = try XCTUnwrap(model.mac as? MockMac), painting = PresetPainting.shared
        #if !APPSTORE
            try XCTSkipIf(LanguageEndpointStore.current() != nil, "this simulator has a key")
        #endif
        await model.syncPresetArt()
        XCTAssertFalse(model.canPaintCovers)
        mac.paints = try jpeg(0.3)
        await model.syncPresetArt()
        XCTAssertTrue(model.canPaintCovers)

        func finished(_ id: String) async throws {
            for _ in 0 ..< 100 where painting.running.contains(id) { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(painting.running.contains(id))
        }
        let calm = try XCTUnwrap(model.presets["muskey.calm"])
        var draft: SongPreset.Art?
        model.paintCover(calm) { draft = $0 }
        XCTAssertTrue(painting.running.contains(calm.id))
        painting.hand(calm.id) { model.presets.take($0, for: calm.id) }
        try await finished(calm.id)
        XCTAssertNil(draft)
        XCTAssertEqual(model.presets[calm.id]?.art?.ideas, ["A heron asleep on one leg"])
        XCTAssertTrue(try PresetArt.has(XCTUnwrap(model.presets[calm.id]?.art?.id)))

        mac.paints = nil
        model.paintCover(calm) { _ in XCTFail("no picture came") }
        try await finished(calm.id)
        XCTAssertEqual(painting.failures[calm.id], "Key refused")
        painting.forget(calm.id)
        XCTAssertNil(painting.failures[calm.id])
    }

    /// What Gemini told the Mac about the names of the songs decides which of the matching songs play here. A Mac that asks
    /// spares this device the question.
    func testTheMacsAnswersAboutNamesChangeTheQueue() async throws {
        let model = await measuredModel(), mac = try XCTUnwrap(model.mac as? MockMac), store = NameMatchStore.shared, kept = store.matches
        defer { store.change { $0 = kept } }
        store.change { $0 = NameMatches() }
        let preset = try XCTUnwrap(model.presets["muskey.calm"]), library = try XCTUnwrap(model.sounds.library)
        XCTAssertNil(model.names(for: preset.id))
        let pool = PresetMixer.pool(preset, in: library), ids = pool.best + pool.more
        let sounds = try ids.map { id in try SongSound.id(XCTUnwrap(model.library.song(id: id).flatMap(model.sounds.sound))) }
        let fits = Set(ids.enumerated().filter { $0.offset % 2 == 1 }.map(\.element))
        var matches = NameMatches()
        matches.keep(Dictionary(zip(sounds, ids.map { fits.contains($0) ? 970 : 20 })) { a, _ in a }, for: preset.id, stamp: "any", at: Date())
        mac.names = NameMatches.Listing(asks: true, matches: matches)
        await model.syncNames()
        XCTAssertEqual(model.presets.macMatches, true)
        XCTAssertEqual(store.matches, matches)
        let ranked = PresetMixer.pool(preset, in: library, names: model.names(for: preset.id))
        // The library of the tests is small, so most songs stay, and the ones that fit come first.
        let first = ranked.best.prefix(ranked.best.count / 3)
        XCTAssertGreaterThan(Double(first.filter(fits.contains).count) / Double(first.count), 0.9)
        XCTAssertFalse(model.newQueue(of: preset).isEmpty)
    }

    /// The songs of a preset lead into each other, and a new queue follows the song that plays.
    func testAPresetQueueLeadsFromSongToSong() async throws {
        let model = await measuredModel()
        let keys = ["Am", "Em", "Bm", "F#m", "C#m", "G#m", "Ebm", "Bbm", "Fm", "Cm", "Gm", "Dm"]
        model.library.localSongs = model.library.localSongs.enumerated().map { i, song in
            var song = song
            song.key = keys[(i * 5) % 12]
            song.bpm = 70 + Double((i * 31) % 80)
            return song
        }
        await model.sounds.refresh()
        let preset = try XCTUnwrap(model.shownPresets.first), playing = model.library.localSongs[3]
        func mixes(_ a: Song, _ b: Song) -> Bool {
            guard let x = a.shuffleItem.key, let y = b.shuffleItem.key else { return false }
            return SmartShuffle.camelotDistance(x, y) <= 1
        }
        var mixed = 0, steps = 0, followed = 0
        for _ in 0 ..< 6 {
            let songs = model.newQueue(of: preset, after: playing)
            XCTAssertEqual(songs.count, PresetMixer.length)
            XCTAssertFalse(songs.contains { $0.id == playing.id })
            mixed += zip(songs, songs.dropFirst()).filter(mixes).count
            steps += songs.count - 1
            if mixes(playing, songs[0]) { followed += 1 }
        }
        // Three of twelve keys mix with a key, so a quarter of the steps would by chance.
        XCTAssertGreaterThan(Double(mixed) / Double(steps), 0.5)
        XCTAssertGreaterThanOrEqual(followed, 3)
    }

    /// The songs that were here when somebody stopped an Analyze wait for the next Analyze library, and the ones that come
    /// later count as new.
    func testAStoppedAnalyzeLeavesOnlyLaterSongsForAnalyzeNewSongs() async {
        let key = "analyzeLibraryStopped", before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let model = await measuredModel(30)
        var old = song(200), new = song(201)
        old.added = Date(timeIntervalSinceNow: -3600)
        new.added = Date(timeIntervalSinceNow: 3600)
        model.library.localSongs += [old]
        XCTAssertEqual(model.newSongsToAnalyze.map(\.id), [old.id])
        model.stopAnalyzing()
        XCTAssertTrue(model.newSongsToAnalyze.isEmpty)
        model.library.localSongs += [new]
        XCTAssertEqual(model.newSongsToAnalyze.map(\.id), [new.id])
    }

    /// A scratch plays a new queue of the preset that plays, of the one in front in the cabinet, or else a random album.
    func testAScratchMakesANewQueueOfThePreset() async throws {
        let model = await measuredModel()
        let preset = try XCTUnwrap(model.shownPresets.first), other = try XCTUnwrap(model.shownPresets.last)
        model.face = .songs
        XCTAssertTrue(model.playPreset(preset.id))
        try await wait { model.playingPreset == preset.id }
        let first = model.player.contextSongs.map(\.id)
        model.playRandomAlbum()
        try await wait { model.player.contextSongs.map(\.id) != first }
        XCTAssertEqual(model.playingPreset, preset.id)
        XCTAssertEqual(model.player.contextSongs.count, PresetMixer.length)
        model.face = .songs
        model.playRandomAlbum(over: other.id)
        try await wait { model.playingPreset == other.id }
        // An album that plays with no preset in front leaves the scratch to the albums.
        await model.player.play(model.library.localSongs[0], context: .album(id: model.library.localSongs[0].albumID))
        model.face = .songs
        model.playRandomAlbum()
        try await wait { model.player.song?.id != model.library.localSongs[0].id }
        XCTAssertNil(model.playingPreset)
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    /// CarPlay's Home has a Presets tile after its four others, and a cover on that screen plays its preset.
    func testCarPlayShowsThePresets() async throws {
        let model = await measuredModel()
        let navigation = OffscreenCarPlayNavigation()
        let controller = CarPlayController(model: model, navigation: navigation)
        defer { controller.invalidate() }
        controller.start()
        let home = try XCTUnwrap(controller.home.sections[0].items.first as? CPListImageRowItem)
        home.listImageRowHandler?(home, 4) {}
        let presets = try XCTUnwrap(controller.presetsTemplate)
        XCTAssertTrue(navigation.topTemplate === presets)
        let row = try XCTUnwrap(presets.sections[0].items.first as? CPListImageRowItem)
        row.listImageRowHandler?(row, 0) {}
        try await wait { model.playingPreset == model.shownPresets.last?.id }
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
    }

    // MARK: Like and Dislike

    /// Plays a new queue of a preset from its first song.
    private func playing(_ model: AppModel, _ id: String) async throws -> [Song] {
        let songs = model.newQueue(of: try XCTUnwrap(model.presets[id]))
        model.player.nextPreset(songs)
        await model.player.play(try XCTUnwrap(songs.first), context: .preset(id: id))
        return songs
    }

    func testDislikeSkipsTheSongAndKeepsItOut() async throws {
        let model = await measuredModel(), player = model.player, id = "muskey.calm"
        var shared = 0
        model.presets.changedHere = { shared += 1 }
        let songs = try await playing(model, id)
        await player.next()
        XCTAssertEqual(player.song?.id, songs[1].id)
        XCTAssertTrue(player.canJudge)
        XCTAssertNil(player.verdict)

        player.judge(.excluded)
        XCTAssertEqual(shared, 1, "the Mac gets it")
        XCTAssertEqual(model.presets[id]?.changed, 0, "it isn't a change of the preset, which would win over a new name")
        try await wait { player.song?.id != songs[1].id }
        XCTAssertNil(player.verdict)
        // The songs that played stay in front, and the new ones have none of them.
        let list = player.contextSongs.map(\.id)
        XCTAssertEqual(Array(list.prefix(2)), songs.prefix(2).map(\.id))
        XCTAssertEqual(player.song?.id, list[2])
        XCTAssertEqual(Set(list).count, list.count)
        XCTAssertEqual(list.count, PresetMixer.length + 2)
        for _ in 0 ..< 20 { XCTAssertFalse(model.newQueue(of: try XCTUnwrap(model.presets[id])).contains { $0.id == songs[1].id }) }
        var passed: Set<String> = []
        let closest = PresetMixer.closest(to: try XCTUnwrap(model.presets[id]), in: try XCTUnwrap(model.sounds.library), passed: &passed) { id in
            model.library.song(id: id).flatMap(model.sounds.sound)
        }
        XCTAssertFalse(closest.songs.contains(songs[1].id))

        // Previous goes back to it, and Dislike takes the exclusion back there without a skip.
        await player.previous()
        XCTAssertEqual(player.song?.id, songs[1].id)
        XCTAssertEqual(player.verdict, .excluded)
        player.excludedAt = nil
        player.judge(.excluded)
        XCTAssertNil(player.verdict)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(player.song?.id, songs[1].id)
        XCTAssertEqual(player.contextSongs.map(\.id), list)
        XCTAssertNil(model.presets[id]?.verdicts.values.first?.song)
    }

    /// The song stays for a moment while its record flies off, and a second press then doesn't take the exclusion back.
    func testAQuickSecondDislikeDoesNothing() async throws {
        let model = await measuredModel(), player = model.player, id = "muskey.calm"
        let songs = try await playing(model, id)
        var skips: [@MainActor () async -> Void] = []
        player.judge(.excluded) { skips.append($0) }
        player.judge(.excluded) { skips.append($0) }
        XCTAssertEqual(skips.count, 1)
        XCTAssertEqual(player.verdict, .excluded)
        await skips[0]()
        XCTAssertNotEqual(player.song?.id, songs[0].id)
    }

    func testLikeIsATogglePerPreset() async throws {
        let model = await measuredModel(), player = model.player, id = "muskey.calm"
        let songs = try await playing(model, id), list = player.contextSongs.map(\.id)
        player.judge(.liked)
        XCTAssertEqual(player.verdict, .liked)
        XCTAssertEqual(model.presets[id]?.songs(.liked).map(\.title), [songs[0].title])
        XCTAssertEqual(player.song?.id, songs[0].id)
        XCTAssertEqual(player.contextSongs.map(\.id), list, "a like leaves the queue alone")
        XCTAssertNil(model.presets["muskey.sleep"]?.verdict(on: try XCTUnwrap(model.sounds.sound(of: songs[0]))))
        player.judge(.liked)
        XCTAssertNil(player.verdict)
        // Another list has nothing to like the song for.
        await player.play(songs[0], context: .album(id: songs[0].albumID))
        XCTAssertFalse(player.canJudge)
        player.judge(.liked)
        XCTAssertTrue(model.presets[id]?.songs(.liked).isEmpty == true)
    }

    /// The engine has the next song queued near the end of a song, and a Dislike replaces it.
    func testDislikeReplacesTheSongQueuedForAGaplessStart() async throws {
        let model = await measuredModel(), player = model.player, id = "muskey.calm"
        let songs = try await playing(model, id)
        player.judge(.excluded) { _ in }
        let list = player.contextSongs.map(\.id)
        XCTAssertEqual(list[0], songs[0].id)
        XCTAssertEqual(list.count, PresetMixer.length + 1)
        try XCTUnwrap((player.engine as? MockEngine)?.onEnd)()
        try await wait { player.song?.id != songs[0].id }
        XCTAssertEqual(player.song?.id, list[1], "the song that follows is the first of the new queue")
    }

    /// An editor that was open while a song was excluded keeps that with its Save, and a song that is added again plays again.
    func testTheEditorKeepsWhatWasSaidMeanwhile() async throws {
        let model = await measuredModel(), id = "muskey.calm"
        var draft = try XCTUnwrap(model.presets[id])
        let song = try XCTUnwrap(model.example(model.library.localSongs[3])), other = try XCTUnwrap(model.example(model.library.localSongs[4]))
        model.presets.judge(song, .excluded, in: id)
        draft.name = "Calmer"
        draft.judge(other, .liked)
        model.presets.save(draft)
        let saved = try XCTUnwrap(model.presets[id])
        XCTAssertEqual(saved.name, "Calmer")
        XCTAssertEqual(saved.songs(.excluded).map(\.title), [song.title])
        XCTAssertEqual(saved.songs(.liked).map(\.title), [other.title])
        var again = saved
        again.add(song)
        XCTAssertEqual(again.examples.map(\.title), [song.title])
        XCTAssertTrue(again.songs(.excluded).isEmpty)
    }

    /// In a preset, CarPlay has Like and Dislike in the places of Shuffle and Repeat song.
    func testCarPlayLikesAndDislikes() async throws {
        let model = await measuredModel(), id = "muskey.calm"
        let controller = CarPlayController(model: model, navigation: OffscreenCarPlayNavigation())
        defer { controller.invalidate() }
        controller.start()
        func labels() -> [String] { controller.nowPlaying.nowPlayingButtons.map { ($0 as? CPNowPlayingImageButton)?.image?.accessibilityLabel ?? "" } }
        func selected(_ action: CarPlayAction) -> Bool? {
            CarPlayAction.shown(for: model.player).firstIndex(of: action).map { controller.nowPlaying.nowPlayingButtons[$0].isSelected }
        }
        let songs = try await playing(model, id)
        controller.playerChanged()
        XCTAssertEqual(labels(), CarPlayAction.shown.map { $0 == .shuffle ? "Dislike" : $0 == .repeatSong ? "Like" : $0.label })
        model.player.repeatSong = true
        XCTAssertTrue(CarPlayAction.shown(for: model.player).contains(.repeatSong))
        model.player.repeatSong = false
        controller.playerChanged()
        XCTAssertEqual(selected(.like), false)
        controller.perform(.like)
        XCTAssertEqual(selected(.like), true)
        controller.perform(.dislike)
        try await wait { model.player.song?.id != songs[0].id }
        controller.playerChanged()
        XCTAssertEqual(selected(.like), false)
        XCTAssertEqual(selected(.dislike), false)
        XCTAssertEqual(model.presets[id]?.songs(.excluded).map(\.title), [songs[0].title])
        // A like that comes from another device lights the button.
        let now = try XCTUnwrap(model.player.song)
        model.presets.judge(try XCTUnwrap(model.example(now)), .liked, in: id)
        try await wait { selected(.like) == true }
        await model.player.play(songs[1], context: .album(id: songs[1].albumID))
        controller.playerChanged()
        XCTAssertEqual(labels(), CarPlayAction.shown.map(\.label))
    }

    func testAPresetFromExamplesPicksSongsLikeThem() async throws {
        let model = await measuredModel(300)
        let library = try XCTUnwrap(model.sounds.library)
        let loud = model.library.localSongs.filter { library.place(.energy, of: $0.id)! > 0.9 }.prefix(4)
        let preset = SongPreset(name: "Loud", examples: loud.compactMap(model.example))
        XCTAssertEqual(preset.examples.count, 4)
        model.presets.save(preset)
        let energies = model.newQueue(of: preset).compactMap { library.place(.energy, of: $0.id) }
        XCTAssertGreaterThan(energies.reduce(0, +) / Double(energies.count), 0.75)
        XCTAssertEqual(model.presets.list.shown.last?.name, "Loud")
    }

    func testHiddenSongsAreLeftOut() async throws {
        let model = await measuredModel()
        let hidden = model.library.localSongs[3]
        model.library.hidden = HiddenSet([HiddenItem(kind: .song, key: hidden.id, name: hidden.title, detail: hidden.artist)])
        await model.sounds.refresh()
        XCTAssertNil(model.sounds.library?.index[hidden.id])
        XCTAssertEqual(model.sounds.measured, 119)
    }

    func testSongsThatCannotBeMeasuredAreNotCounted() async {
        let model = await measuredModel()
        var short = song(120), silent = song(121), waiting = song(122)
        short.duration = 8
        silent.source = .mac(macID: "studio", songID: "Silence.m4a")
        silent.id = "mac:studio:Silence.m4a"
        waiting.title = "Waiting"
        model.library.localSongs += [short, silent, waiting]
        // The Mac answers with an empty measure for a song that it found silent.
        model.sounds.take(SongSounds.MacSounds(version: "v1", songs: ["Silence.m4a": ""]), from: "studio")
        await model.sounds.refresh()
        XCTAssertEqual(model.sounds.measured, 120)
        XCTAssertEqual(model.sounds.total, 121)
        XCTAssertFalse(model.wantsSound(short))
        XCTAssertFalse(model.wantsSound(silent))
        XCTAssertTrue(model.wantsSound(waiting))
    }

    func testAPreviewPausesTheSongAndGivesItBack() async throws {
        let model = await measuredModel()
        model.preparePreviews()
        let songs = model.library.localSongs
        await model.player.play(songs[0], context: .artist(name: songs[0].artist))
        XCTAssertTrue(model.player.isPlaying)
        func heard() async { for _ in 0 ..< 100 where model.preview.startedAt == nil { try? await Task.sleep(for: .milliseconds(20)) } }

        model.togglePreview(songs[1])
        await heard()
        XCTAssertEqual(model.preview.id, songs[1].id)
        XCTAssertFalse(model.player.isPlaying)
        // Another song takes its place, and the player stays paused.
        model.togglePreview(songs[2])
        await heard()
        XCTAssertEqual(model.preview.id, songs[2].id)
        XCTAssertFalse(model.player.isPlaying)
        model.togglePreview(songs[2])
        XCTAssertFalse(model.preview.isActive)
        XCTAssertTrue(model.player.isPlaying)
        XCTAssertEqual(model.player.song?.id, songs[0].id)

        // A paused song stays paused after a preview, and a player that starts meanwhile ends it.
        model.player.pause()
        model.togglePreview(songs[1])
        await heard()
        model.preview.stop()
        XCTAssertFalse(model.player.isPlaying)
        model.endPreviewOncePlaying()
        model.togglePreview(songs[1])
        await heard()
        model.player.playOn()
        model.endPreviewOncePlaying()
        XCTAssertFalse(model.preview.isActive)
        XCTAssertTrue(model.player.isPlaying)
    }

    func testASongOfAMacThatIsAwayHasNoPreview() async {
        let model = await measuredModel()
        var away = song(200)
        away.id = "mac:gone:a.m4a"
        away.source = .mac(macID: "gone", songID: "a.m4a")
        model.togglePreview(away)
        for _ in 0 ..< 100 where model.preview.failure == nil { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.preview.failure?.text, "Not reachable")
        XCTAssertFalse(model.preview.isActive)
    }

    func testMeasuresFollowAnEditOfTheTags() async {
        let model = await measuredModel()
        let old = model.library.localSongs[0]
        var new = old
        new.id = "local:Moved/Song 0.m4a"
        new.source = .local(path: "Moved/Song 0.m4a")
        let sound = model.sounds.sound(of: old)
        model.sounds.rekey(from: old, to: new)
        XCTAssertEqual(model.sounds.sound(of: new), sound)
        XCTAssertNil(model.sounds.sound(of: old))
    }

    func testMeasuresOfAMacAreKeptBetweenLaunches() async {
        let sounds = SongSounds(folder: folder)
        let model = MockServices.model(scenario: "empty")
        sounds.model = model
        let song = Song(id: "mac:studio:a/b.m4a", source: .mac(macID: "studio", songID: "a/b.m4a"), title: "B", artist: "A", album: "C", trackNumber: 1, discNumber: 1,
                        duration: 200, size: 5, contentHash: nil)
        sounds.take(SongSounds.MacSounds(version: "v1", songs: ["a/b.m4a": "measure"]), from: "studio")
        let again = SongSounds(folder: folder)
        again.model = model
        XCTAssertEqual(again.sound(of: song), "measure")
        XCTAssertEqual(again.version(of: "studio"), "v1")
        // A song that can't be measured is left alone by the next Analyze.
        again.keep("", for: self.song(1))
        XCTAssertTrue(again.failed(self.song(1)))
        XCTAssertNil(again.sound(of: self.song(1)))
    }

    /// The example of a preset can be a song that was deleted since, or that this device never had.
    func testADeviceTakesThePresetsOfAnother() async {
        let model = await measuredModel()
        var list = SongPresetList()
        list.save(SongPreset(name: "From the Mac", examples: [SongPreset.Example(title: "Gone", artist: "Nobody", duration: 100,
                                                                                 sound: MockServices.sound(of: song(7))!.text)]))
        list.remove("muskey.sleep")
        model.presets.take(list)
        XCTAssertTrue(model.shownPresets.contains { $0.name == "From the Mac" })
        XCTAssertFalse(model.shownPresets.contains { $0.id == "muskey.sleep" })
        XCTAssertEqual(model.newQueue(of: model.shownPresets.last!).count, PresetMixer.length)
    }

    func testAnalyzeMeasuresASongThatHasItsKey() async {
        let model = MockServices.model(scenario: "empty")
        var song = song(1)
        song.key = "Am"
        model.library.macSongs = []
        XCTAssertNil(KeyPlanner.source(of: song, facts: .init(file: URL(fileURLWithPath: "/a"))))
        XCTAssertEqual(KeyPlanner.source(of: song, facts: .init(file: URL(fileURLWithPath: "/a"), wantsSound: true)), .file(URL(fileURLWithPath: "/a")))
        XCTAssertEqual(KeyPlanner.source(of: song, facts: .init(file: URL(fileURLWithPath: "/a"), wantsSound: true, macMeasures: true)), .mac)
        XCTAssertNil(KeyPlanner.source(of: song, facts: .init(wantsSound: true)))
        let progress = KeyPlanner.progress(of: [song], tried: { _ in false }, wantsSound: { _ in true }, open: { _ in true })
        XCTAssertEqual(progress.done, 0)
        XCTAssertEqual(progress.total, 1)
    }
}

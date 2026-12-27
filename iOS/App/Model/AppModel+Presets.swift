import Foundation

/// The presets of the library (`SongPresetList`), shared with the Macs, iPhones, iPads and Apple TVs that show it.
@MainActor @Observable
final class PresetStore {
    private(set) var list: SongPresetList
    @ObservationIgnored private let defaults: UserDefaults
    /// A preset was made, changed or deleted here, which the Mac gets.
    @ObservationIgnored var changedHere: (@MainActor () -> Void)?
    /// The songs of the last queue of each preset, which the next one mostly leaves out.
    @ObservationIgnored var lastQueue: [String: [String]] = [:]

    private static let key = "songPresets"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        list = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(SongPresetList.self, from: $0) } ?? SongPresetList()
    }

    subscript(_ id: String) -> SongPreset? { list[id] }

    func save(_ preset: SongPreset) {
        list.save(preset)
        store()
        changedHere?()
    }

    func remove(_ id: String) {
        list.remove(id)
        store()
        changedHere?()
    }

    func take(_ other: SongPresetList) {
        var merged = list
        guard merged.merge(other), merged != list else { return }
        list = merged
        store()
    }

    private func store() {
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.key)
    }
}

extension AppModel {
    /// The presets to show, with Muskey's first: none until enough songs are measured.
    var shownPresets: [SongPreset] { sounds.ready ? presets.list.shown : [] }

    /// A new queue of songs that match the preset, where each song leads into the next one. Different every time. It follows
    /// the song `after`, when one plays on.
    func newQueue(of preset: SongPreset, after: Song? = nil) -> [Song] {
        guard let measured = sounds.library, sounds.ready else { return [] }
        let matches = PresetMixer.matches(preset, in: measured) { id in self.library.song(id: id).map(self.canPlay) == true }
        var random = SystemRandomNumberGenerator()
        let seldom = Set(presets.lastQueue[preset.id] ?? []).union(library.recentIDs.prefix(PresetMixer.length))
        let queue = PresetMixer.queue(of: matches, song: { id in self.library.song(id: id).map { (self.shuffleItem($0), $0.title) } }, seldom: seldom,
                                      after: after.map(shuffleItem), using: &random)
        presets.lastQueue[preset.id] = queue
        return queue.compactMap { library.song(id: $0) }
    }

    /// Plays a new queue of a preset. False when no song of it can play now.
    @discardableResult
    func playPreset(_ id: String) -> Bool {
        guard studio?.state != .recording, studio?.state != .preRoll, let preset = presets[id] else { return false }
        let songs = newQueue(of: preset)
        guard let first = songs.first else { return false }
        Task { @MainActor in
            player.nextPreset(songs)
            await player.play(first, context: .preset(id: id))
        }
        return true
    }

    /// The song as an example of a preset, once it is measured.
    func example(_ song: Song) -> SongPreset.Example? {
        sounds.sound(of: song).map {
            SongPreset.Example(title: song.title, artist: song.artist, album: song.album.isEmpty ? nil : song.album, duration: song.duration, sound: $0, bpm: song.bpm)
        }
    }

    /// What the smart shuffle orders a song by, with how it sounds, in the key and at the tempo that it plays in.
    func shuffleItem(_ song: Song) -> SmartShuffle.Item {
        var item = song.shuffleItem
        item.sound = sounds.library?.heard(song.id)
        if let memory = player.memory[song] {
            item.key = item.key.map { ((($0.tonic + memory.semitones) % 12 + 12) % 12, $0.minor) }
            // Keep tempo gives every song one speed, in place of its remembered one.
            item.bpm = item.bpm.map { $0 * (player.keptSpeed == nil ? memory.speed : 1) * (memory.bpmScale ?? 1) }
        }
        // Keep key brings every song to one key.
        if player.keptKey != nil { item.key = nil }
        return item
    }

    // MARK: Macs

    /// Sends the presets to the current Mac and takes the Mac's back, as the top shelf goes (`syncShelves`), and asks for
    /// the measures of the Mac's songs that changed.
    func syncPresets() async {
        guard !library.transient, let mac, let current = mac.current else { return }
        if let answer = try? await mac.exchangePresets(presets.list) { presets.take(answer) }
        if let answer = try? await mac.sounds(since: sounds.version(of: current.id)) { sounds.take(answer, from: current.id) }
    }

    func sharePresets() {
        guard !library.transient, let mac, mac.current != nil else { return }
        Task { @MainActor in
            if let answer = try? await mac.exchangePresets(presets.list) { presets.take(answer) }
        }
    }
}

// MARK: Analyze library

extension AppModel {
    /// A song that Analyze can still measure: not measured, and not found too short or silent.
    func wantsSound(_ song: Song) -> Bool {
        !song.isStream && song.duration >= SongListener.shortest && sounds.sound(of: song) == nil && !sounds.failed(song)
    }

    /// Analyze library in Settings. The songs of a synced library are measured by the Mac, whose files get the measures
    /// and bring them here with the next sync. Without a Mac that answers, this device measures its songs.
    func analyzeLibrary() {
        let own = ownSongsToAnalyze
        let work = libraryMac
        let asks = (!own.isEmpty && !SongListener.installed) || work?.model == false
        guard asks else { return startAnalyze(own, on: work?.mac) }
        modelRequest = ModelRequest(kind: .sound, accept: { [weak self] in self?.startAnalyze(own, on: work?.mac) })
    }

    /// The Mac that measures its library when asked, and whether it has the model.
    private var libraryMac: (mac: MacInfo, model: Bool)? {
        guard let mac, let current = mac.syncMac ?? mac.current, macAnswers(current.id), let model = mac.soundModel(of: current) else { return nil }
        return (current, model)
    }

    /// The songs that this device measures itself.
    private var ownSongsToAnalyze: [Song] {
        // The files of a synced library are written by one device, the Mac, or a sync would find two versions of them.
        if mac?.syncMac != nil, libraryMac != nil { return [] }
        return library.localSongs.filter { (wantsSound($0) || $0.key == nil && keys.source(of: $0) != nil) && !library.hides($0) }
    }

    private func startAnalyze(_ songs: [Song], on info: MacInfo?) {
        UserDefaults.standard.set(true, forKey: "analyzedLibrary")
        UserDefaults.standard.removeObject(forKey: Self.analysisStoppedKey)
        if let info, let mac {
            macAnalysis = MacWire.Analyze(installed: true, modelSize: nil, running: true, done: macAnalysis?.done ?? 0, total: macAnalysis?.total ?? 0)
            Task { @MainActor in
                macAnalysis = try? await mac.analyzeLibrary("start", on: info)
                followMacAnalysis(info)
            }
        }
        guard !songs.isEmpty else { return }
        Task { @MainActor in
            if !SongListener.installed {
                analysisModelComing = true
                defer { analysisModelComing = false }
                guard (try? await models?.download(.sound)) != nil else { return }
            }
            keys.analyze(songs)
        }
    }

    /// Keeps the Mac's progress up to date while it measures its library.
    private func followMacAnalysis(_ info: MacInfo) {
        guard macAnalysisTask == nil, macAnalysis?.running == true, let mac else { return }
        macAnalysisTask = Task { @MainActor [weak self] in
            var misses = 0
            while !Task.isCancelled, misses < 5 {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                guard let now = try? await mac.analyzeLibrary(nil, on: info) else {
                    misses += 1
                    continue
                }
                misses = 0
                if macAnalysis != now { macAnalysis = now }
                if !now.running { break }
            }
            guard let self else { return }
            macAnalysisTask = nil
            if misses > 0 { macAnalysis = nil }
            await syncPresets()
        }
    }

    /// Reads how far the Mac got, when Settings opens.
    func checkMacAnalysis() async {
        guard let mac, let current = mac.syncMac ?? mac.current, macAnswers(current.id) else {
            macAnalysis = nil
            return
        }
        macAnalysis = try? await mac.analyzeLibrary(nil, on: current)
        followMacAnalysis(current)
    }

    var analyzingLibrary: Bool { macAnalysis?.running == true || analysisModelComing || keys.isRunning(library.localSongs) }

    /// When somebody stopped Analyze library here. Only the songs that came after it count as new.
    private static let analysisStoppedKey = "analyzeLibraryStopped"

    /// The pill's Stop: every song that waits leaves the queue, and Analyze new songs doesn't start them again.
    func stopAnalyzing() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.analysisStoppedKey)
        keys.stopAll()
    }

    func stopAnalyzingLibrary() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.analysisStoppedKey)
        keys.stop(library.localSongs)
        if analysisModelComing { models?.remove(.sound) }
        guard macAnalysis?.running == true, let mac, let current = mac.syncMac ?? mac.current else { return }
        Task { @MainActor in macAnalysis = try? await mac.analyzeLibrary("stop", on: current) }
    }

    /// Analyze in a list of songs. The question about the model comes once: after a Cancel, Analyze finds the keys, and
    /// Analyze library or a preset asks about the model again.
    func analyze(_ songs: [Song], asksAgain: Bool = false) {
        let here = songs.contains { wantsSound($0) && !measuresOnMac($0) && fileOnPhone(of: $0) != nil }
        guard here, !SongListener.installed, models != nil, modelRequest == nil, asksAgain || !settings.soundModelDeclined else { return keys.analyze(songs) }
        modelRequest = ModelRequest(kind: .sound, accept: { [weak self] in
            Task { @MainActor in
                // The keys don't wait for the model.
                self?.keys.analyze(songs.filter { $0.key == nil })
                guard (try? await self?.models?.download(.sound)) != nil else { return }
                self?.keys.analyze(songs)
            }
        }, decline: { [weak self] in
            self?.settings.soundModelDeclined = true
            self?.keys.analyze(songs)
        })
    }

    /// A Mac that answers has the song and the model.
    func measuresOnMac(_ song: Song) -> Bool { mac?.measures(song) == true }

    /// The songs that Analyze new songs starts with: the ones that nobody measured, without the ones that were here when
    /// somebody stopped an Analyze.
    var newSongsToAnalyze: [Song] {
        let stopped = UserDefaults.standard.double(forKey: Self.analysisStoppedKey)
        return library.localSongs.filter { wantsSound($0) && !library.hides($0) && ($0.added?.timeIntervalSince1970 ?? 0) >= stopped }
    }

    /// Analyze new songs, a minute after they came: only on a device whose library no Mac measures, and only once
    /// somebody analyzed the library here.
    func analyzeNewSongs() {
        guard settings.analyzeNewSongs, SongListener.installed, mac?.syncMac == nil, UserDefaults.standard.bool(forKey: "analyzedLibrary"),
              autoAnalysis == nil else { return }
        autoAnalysis = Task { @MainActor [weak self] in
            defer { self?.autoAnalysis = nil }
            // A download has its tags by then.
            try? await Task.sleep(for: .seconds(60))
            guard let self, settings.analyzeNewSongs, !ProcessInfo.processInfo.isLowPowerModeEnabled,
                  [.nominal, .fair].contains(ProcessInfo.processInfo.thermalState) else { return }
            let songs = newSongsToAnalyze
            if !songs.isEmpty { keys.analyze(songs) }
        }
    }
}

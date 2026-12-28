import AppKit
import SwiftUI

/// `--presets-render DIR`: Presets in the library window and the preset editor with made-up songs, in light and dark,
/// without starting the app and without a window on screen: the covers with one that plays, one that is picked and one under
/// the pointer, a library that isn't analyzed, the title row of the other views with every tab, and the editor with songs,
/// with a search, with songs that wait to be measured, and empty.
@MainActor func renderPresetPreviews(to dir: String) {
    let suite = "com.lowtechguys.Muskey.presets-render"
    guard let defaults = UserDefaults(suiteName: suite) else { return }
    // Lists of their own, so that a render never reads or changes the Mac's.
    AlbumMarks.defaults = defaults
    defer { defaults.removePersistentDomain(forName: suite) }
    let only = TestFlags.value("--render-only")
    MuskeyApplication.shared.setActivationPolicy(.prohibited)

    func write(_ view: some View, _ name: String, _ scheme: ColorScheme, size: CGSize, live: Bool = false) {
        let file = "\(name)-\(scheme == .dark ? "dark" : "light")"
        if let only, !file.contains(only) { return }
        let url = URL(fileURLWithPath: dir).appending(path: "\(file).png")
        // Drawn in a window that never shows, since the buttons and the spinners of the system are AppKit's.
        renderOffscreen(view.background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.9))
            .environment(\.colorScheme, scheme).environment(\.renderingPreview, !live), size: size, scheme: scheme, to: url)
        print(url.path)
    }

    let names = [("Night Ferry", "The Lanterns"), ("Low Tide", "Mira Vale"), ("Paper Moon", "June Harlow"), ("Glass Weather", "Polar Arcade"),
                 ("Slow Signal", "Odd Harbour"), ("Copper Sky", "Kite Theory"), ("Tin Roof", "Elm & Ash"), ("Blue Hours", "Lune"),
                 ("Second Spring", "Cora Bell"), ("Neon Fields", "Kite Theory"), ("Open Water", "Tall Pines"), ("Far Shore", "The Coastals"),
                 ("Little Comets", "Pip Harlow"), ("Dust and Gold", "Rue Marlow"), ("City of Bells", "Atlas Choir"), ("Moth Light", "Lune")]
    var random = SmartShuffle.Seeded(state: 4)
    let sounds = PresetsSelfTest.songs(names.count * 10, using: &random)
    let albums = names.enumerated().map { a, name in
        let songs = (0 ..< 10).map { n in
            MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(name.1)/\(name.0)/\(n).m4a"), title: n == 0 ? name.0 : "\(name.0) \(n + 1)", track: n + 1, disc: 1,
                          duration: 200, keyName: [name.0, name.1, name.0])
        }
        return MacAlbum(id: MacAlbum.id(artist: name.1, album: name.0), title: name.0, artist: name.1, songs: songs, untagged: false,
                        added: Date(timeIntervalSince1970: 1_700_000_000 + Double(a) * 86400))
    }
    let measured = albums.enumerated().flatMap { a, album in
        album.songs.enumerated().map { n, song in
            let sound = sounds[a * 10 + n]
            return WebLibrary.Measured(path: song.url.path, hash: nil, title: song.title, artist: album.artist, album: album.title, duration: 200,
                                       sound: sound.sound.text, bpm: sound.bpm, key: ["Am", "C", "F#m", "Eb"][n % 4])
        }
    }

    func library(analyzed: Bool = true, hidden: Int = 0) -> (hud: HUDModel, presets: LibraryPresets) {
        defaults.removePersistentDomain(forName: suite)
        let hud = HUDModel(), presets = LibraryPresets(defaults: defaults)
        #if DEBUG
            if let painted = PresetArt.testList() { _ = presets.merge(painted) }
        #endif
        // The last album isn't measured, for the rows that say so.
        presets.preview(analyzed ? measured.filter { $0.album != "Moth Light" } : [])
        let model = hud.library
        model.presets = presets
        model.previewView(.presets)
        model.previewHidden(Dictionary(uniqueKeysWithValues: albums.suffix(hidden).map { ($0.id, 1) }))
        model.preview(albums: albums, status: .ready)
        for (i, album) in albums.enumerated() { model.covers.set(CoverPlates.plate(i % 3), for: album.id) }
        return (hud, presets)
    }
    func examples(_ songs: [Int], _ presets: LibraryPresets) -> [SongPreset.Example] { songs.compactMap { presets.example(measured[$0].path) } }

    let window = CGSize(width: LibraryWindow.width, height: LibraryWindow.shelfHeight)
    let sheet = CGSize(width: PresetSheet.size.width + PresetSheet.margin * 2, height: PresetSheet.size.height + PresetSheet.margin * 2)
    for scheme in [ColorScheme.light, .dark] {
        do {
            let (hud, presets) = library(hidden: 2)
            let made = [("Like “Night Ferry”", [0, 1, 11, 20]), ("Rainy evening in the kitchen", [40, 51, 62]), ("Running", [9, 19, 29, 39, 49])]
            for (i, preset) in made.enumerated() {
                presets.change { $0.save(SongPreset(id: "made-\(i)", name: preset.0, examples: examples(preset.1, presets), now: Date(timeIntervalSince1970: Double(1000 + i)))) }
            }
            for preset in presets.shown { PresetPictures.shared.prepare(preset, pixels: PresetCoverView.pixels(CabinetGrid.cover)) }
            hud.library.playingPreset = "made-0"
            hud.library.pickedPreset = "made-1"
            PresetGrid.previewHover = "made-2"
            write(LibraryWindowView(model: hud), "presets-grid", scheme, size: window)
            PresetGrid.previewHover = nil
            // The title row of each tab, with every tab and a count on Downloads, where the tabs have to stay in place.
            // Recordings would read the real ones.
            DownloadsList.shared.preview(count: 12)
            for view in LibraryView.allCases where view != .recordings {
                hud.library.previewView(view)
                hud.library.layout = .grid
                write(LibraryWindowView(model: hud), "presets-tabs-\(view.rawValue)", scheme, size: window)
                write(LibraryWindowView(model: hud).environment(\.cornerLabelsShown, true), "presets-tabs-\(view.rawValue)-labels", scheme, size: window)
            }
            DownloadsList.shared.preview(count: 0)
        }
        do {
            let (hud, _) = library(analyzed: false)
            LibraryAnalyzer.shared.preview(LibraryAnalyzer.Progress(done: 12, total: 840))
            write(LibraryWindowView(model: hud), "presets-not-analyzed", scheme, size: window)
            let draft = PresetSheetModel(PresetDraft(), adding: [albums[0].songs[0].url.path], presets: hud.library.presets, cabinet: hud.library)
            write(PresetSheetView(model: draft), "preset-editor-not-analyzed", scheme, size: sheet)
        }
        do {
            let (hud, presets) = library()
            let searchable = JumpLibrary.build(albums: albums, pending: 0, plays: [:], played: Dictionary(uniqueKeysWithValues: albums.prefix(9).enumerated().map {
                ($1.songs[$0].url.path, Date(timeIntervalSince1970: Double($0)))
            }))
            for (name, query) in [("empty", ""), ("instrument", "slow piano"), ("tempo", "90-120 bpm"), ("key", "Am")] {
                let jump = JumpModel()
                jump.sounds = { $0.sounds(presets) }
                jump.setCovers(Dictionary(uniqueKeysWithValues: albums.enumerated().map { ($1.id, CoverPlates.plate($0 % 3)) }))
                jump.set(searchable, status: .ready)
                jump.query = query
                write(JumpView(model: jump), "search-sound-\(name)", scheme, size: JumpPanel.size)
            }
            func editor(_ draft: PresetDraft, adding: [String] = [], query: String = "") -> PresetSheetModel {
                let model = PresetSheetModel(draft, adding: adding, presets: presets, cabinet: hud.library)
                // The editor reads the plays of the Mac's songs first, which made-up songs don't have.
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                model.set(searchable, all: albums)
                model.query = query
                PresetPictures.shared.prepare(model.draft.preset, pixels: PresetCoverView.pixels(PresetSheetView.cover))
                return model
            }
            let made = PresetDraft(SongPreset(id: "edited", name: "Like “Night Ferry”", examples: examples([0, 1, 11, 20], presets)))
            write(PresetSheetView(model: editor(made)), "preset-editor", scheme, size: sheet)
            write(PresetSheetView(model: editor(made)), "preset-editor-live", scheme, size: sheet, live: true)
            var judged = made
            for (n, song) in examples([3, 45, 72], presets).enumerated() { judged.preset.judge(song, .excluded, now: Date(timeIntervalSince1970: Double(n))) }
            for (n, song) in examples([0, 13, 24], presets).enumerated() { judged.preset.judge(song, .liked, now: Date(timeIntervalSince1970: Double(n))) }
            write(PresetSheetView(model: editor(judged)), "preset-editor-judged", scheme, size: sheet)
            write(PresetSheetView(model: editor(judged, query: "night fer")), "preset-editor-judged-search", scheme, size: sheet)
            var set = made
            set.preset.instruments = [.vocals: 0, .drums: 0.35, .piano: 1.5, .acousticGuitar: 1.3]
            let sliding = editor(set)
            sliding.scroll.region = .instrument(.acousticGuitar)
            sliding.scroll.lift = 0.6
            write(PresetSheetView(model: sliding), "preset-editor-instruments", scheme, size: sheet)
            write(PresetSheetView(model: editor(made, query: "night fer")), "preset-editor-search", scheme, size: sheet)
            write(PresetSheetView(model: editor(PresetDraft(), adding: [albums[2].songs[0], albums[15].songs[3]].map(\.url.path), query: "moth")),
                  "preset-editor-waiting", scheme, size: sheet)
            write(PresetSheetView(model: editor(PresetDraft())), "preset-editor-new", scheme, size: sheet)
            if let sleep = presets.list["muskey.sleep"] {
                var judged = PresetDraft(sleep)
                for (n, song) in examples([3, 45], presets).enumerated() { judged.preset.judge(song, .excluded, now: Date(timeIntervalSince1970: Double(n))) }
                for (n, song) in examples([13, 24], presets).enumerated() { judged.preset.judge(song, .liked, now: Date(timeIntervalSince1970: Double(n))) }
                write(PresetSheetView(model: editor(judged)), "preset-editor-sleep-judged", scheme, size: sheet)
                write(PresetSheetView(model: editor(PresetDraft(sleep))), "preset-editor-sleep", scheme, size: sheet)
                PresetPainting.shared.preview(running: [sleep.id])
                write(PresetSheetView(model: editor(PresetDraft(sleep))), "preset-editor-painting", scheme, size: sheet)
                PresetPainting.shared.preview(running: [], failures: [sleep.id: "Not reachable"])
                write(PresetSheetView(model: editor(PresetDraft(sleep))), "preset-editor-failed", scheme, size: sheet)
                PresetPainting.shared.preview(running: [])
            }
        }
    }
}

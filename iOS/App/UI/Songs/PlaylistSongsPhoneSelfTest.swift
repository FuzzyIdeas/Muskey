#if !APPSTORE
    import AVFoundation
    import Foundation

    /// `--playlist-songs-selftest`: Take Out of Playlist and Add to Playlist on the iPhone's own files, through the same
    /// calls as the song menu, on songs that it writes into a folder of its own inside the Muskey folder. It checks where
    /// each song taken out lands, that the playlist stays a playlist, and the copy that Add to Playlist writes, then
    /// removes the folder. Noiseblend isn't asked. Each check is a line in Library/Caches/playlist-songs-selftest.log,
    /// which ends with a `DONE` line.
    @MainActor
    enum PlaylistSongsPhoneSelfTest {
        static let link = "https://www.youtube.com/playlist?list=PLmuskeyphoneselftest"
        static let folder = "Playlist self-test"

        static func startIfAsked() {
            guard ProcessInfo.processInfo.arguments.contains("--playlist-songs-selftest") else { return }
            // Only in this process: the switch of the Noiseblend integration reads off.
            var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments[OnlineLinks.allowedKey] = false
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            try? FileManager.default.removeItem(at: logURL)
            Task { @MainActor in
                guard await waitUntil(10, { AppModel.shared != nil }), let model = AppModel.shared else { return log("FAIL no model") }
                // The songs face keeps its state once it shows; a launch that opens on something else gets one here.
                _ = await waitUntil(10) { SongsState.kept != nil }
                let state = SongsState.kept ?? SongsState(model: model)
                let root = Library.folder.appending(path: folder)
                do {
                    try await run(state, model.library, root)
                } catch {
                    log("FAIL self-test stopped: \(error)")
                }
                try? FileManager.default.removeItem(at: root)
                await model.library.scanLocal()
                log("DONE \(failures) failed")
            }
        }

        private static var failures = 0

        private static func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            log((ok ? "PASS " : "FAIL ") + what)
        }

        private static func run(_ state: SongsState, _ library: Library, _ root: URL) async throws {
            try? FileManager.default.removeItem(at: root)
            // Road Mix by Kite, made from a playlist, with songs of three artists.
            let mix = [("Open Road", "June Harlow"), ("Harbour", "Mira Vale"), ("Night Ferry (Live)", "Fen Ashby"), ("Paper Lanterns", "Fen Ashby")]
            for (i, (title, artist)) in mix.enumerated() {
                try await song(root, "Road Mix/0\(i + 1) \(title).m4a", TagEdit.Change(
                    title: title, artist: artist, albumArtist: "Kite", album: "Road Mix", track: i + 1, trackCount: mix.count,
                    link: "https://www.youtube.com/watch?v=phonemix00\(i + 1)", albumLink: link
                ))
            }
            // Mira Vale's album Open Water, which has Harbour too, and a single of Ola Brandt.
            for (i, title) in ["Low Tide", "Harbour", "Glass Coast", "Slow Signal"].enumerated() {
                try await song(root, "Open Water/0\(i + 1) \(title).m4a",
                               TagEdit.Change(title: title, artist: "Mira Vale", album: "Open Water", track: i + 1, trackCount: 4))
            }
            try await song(root, "Coast Road.m4a", TagEdit.Change(title: "Coast Road", artist: "Ola Brandt"))
            // For Move to Playlist: another single, and a second copy of Open Road outside the playlist, as a song that
            // was downloaded twice.
            try await song(root, "Harbour Lights.m4a", TagEdit.Change(title: "Harbour Lights", artist: "Ola Brandt"))
            try await song(root, "June Harlow - Open Road.m4a", TagEdit.Change(title: "Open Road", artist: "June Harlow",
                                                                                link: "https://www.youtube.com/watch?v=phonemix001"))
            await library.scanLocal()

            guard let playlist = library.playlistAlbums.first(where: { $0.sourceLink == link }) else {
                return check(false, "the album made from a playlist link counts as a playlist")
            }
            check(playlist.title == "Road Mix" && playlist.songs.count == 4, "the album made from a playlist link counts as a playlist (\(playlist.songs.count) songs)")
            guard let coast = library.localSongs.first(where: { $0.title == "Coast Road" && $0.artist == "Ola Brandt" }) else {
                return check(false, "the single of Ola Brandt is listed")
            }
            let offered = state.playlists(for: [coast]).map(\.id)
            check(offered.contains(playlist.id), "Add to Playlist offers Road Mix for a song of the iPhone")
            let openWater = library.localSongs.filter { $0.album == "Open Water" }.count

            // Take out Harbour, Night Ferry (Live) and Paper Lanterns.
            let picked = playlist.songs.filter { $0.title != "Open Road" }
            state.takeOut(picked, of: playlist)
            let finished = await waitUntil(30) { state.moving.isEmpty }
            check(finished, "take out: finishes")
            check(state.toast?.text == PlaylistSongs.done(3, name: nil, action: .takeOut, playlist: "Road Mix"),
                  "take out: the pill says “\(state.toast?.text ?? "nothing")”")
            let mixFolder = root.appending(path: "Road Mix")
            check(!FileManager.default.fileExists(atPath: mixFolder.appending(path: "02 Harbour.m4a").path),
                  "take out: the playlist copy of a song that Open Water has too is gone")
            check(library.localSongs.filter { $0.album == "Open Water" }.count == openWater, "take out: Open Water keeps its \(openWater) songs")
            let after = library.playlistAlbums.first { $0.sourceLink == link }
            check(after?.songs.map(\.title) == ["Open Road"], "take out: the playlist keeps its other song and stays a playlist (\(after?.songs.map(\.title) ?? []))")
            let live = library.album(id: AlbumShelves.id(artist: "Fen Ashby", shelf: .live))
            check(live?.songs.map(\.title) == ["Night Ferry (Live)"], "take out: a live title goes to its artist's Live (\(live?.songs.map(\.title) ?? []))")
            let singles = library.album(id: AlbumShelves.id(artist: "Fen Ashby", shelf: .singles))
            check(singles?.songs.map(\.title) == ["Paper Lanterns"], "take out: a song goes to its artist's Singles (\(singles?.songs.map(\.title) ?? []))")
            let tags = try? await TagEdit.read(mixFolder.appending(path: "03 Night Ferry (Live).m4a"))
            check(tags?.album == nil && tags?.albumArtist == nil && tags?.albumLink == nil && tags?.track == nil && tags?.artist == "Fen Ashby",
                  "take out: the song loses the album, its artist, number and link, and keeps its own artist")
            let kept = try? await TagEdit.read(mixFolder.appending(path: "01 Open Road.m4a"))
            check(kept?.shelf == .album && kept?.album == "Road Mix", "take out: the song left in the playlist gets the Album mark")

            // Add the single of Ola Brandt to Road Mix, twice.
            guard let target = library.playlistAlbums.first(where: { $0.sourceLink == link }) else { return check(false, "add: the playlist is still listed") }
            state.add([coast], to: target)
            _ = await waitUntil(30) { state.moving.isEmpty }
            check(state.toast?.text == PlaylistSongs.done(1, name: "Coast Road", action: .add, playlist: "Road Mix"),
                  "add: the pill says “\(state.toast?.text ?? "nothing")”")
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: mixFolder.path)) ?? []).sorted()
            check(names.contains("02 Coast Road.m4a"), "add: the copy goes after the playlist's last song, in its folder (\(names))")
            check(FileManager.default.fileExists(atPath: root.appending(path: "Coast Road.m4a").path), "add: the song stays where it was")
            let grown = library.playlistAlbums.first { $0.sourceLink == link }
            check(grown?.songs.map(\.title) == ["Open Road", "Coast Road"], "add: the playlist lists the song (\(grown?.songs.map(\.title) ?? []))")
            let theirs = library.album(id: AlbumShelves.id(artist: "Ola Brandt", shelf: .singles))
            check(theirs?.songs.map(\.title).contains("Coast Road") == true, "add: the song still shows in its artist's Singles")
            if let grown {
                state.add([coast], to: grown)
                _ = await waitUntil(30) { state.moving.isEmpty }
                check(state.toast?.text == "Already in \(PlaylistSongs.quotedSong("Road Mix"))", "add: a song that the playlist has is skipped (“\(state.toast?.text ?? "nothing")”)")
            }
            // A song taken out keeps its file in the playlist's folder, and it can still be added back.
            if let lanterns = library.localSongs.first(where: { $0.title == "Paper Lanterns" }), let again = library.playlistAlbums.first(where: { $0.sourceLink == link }) {
                state.add([lanterns], to: again)
                _ = await waitUntil(30) { state.moving.isEmpty }
                check(state.toast?.text == PlaylistSongs.done(1, name: "Paper Lanterns", action: .add, playlist: "Road Mix"),
                      "add: a song taken out of the playlist can be added back (“\(state.toast?.text ?? "nothing")”)")
                let back = library.playlistAlbums.first { $0.sourceLink == link }
                check(back?.songs.map(\.title) == ["Open Road", "Coast Road", "Paper Lanterns"], "add: the playlist lists it again (\(back?.songs.map(\.title) ?? []))")
            }

            // Move Harbour Lights and the second Open Road into Road Mix.
            let strays = library.localSongs.filter { song in
                guard case let .local(path) = song.source else { return false }
                return path == "\(folder)/Harbour Lights.m4a" || path == "\(folder)/June Harlow - Open Road.m4a"
            }
            check(strays.count == 2, "move: the two songs are listed (\(strays.map(\.title)))")
            if let into = library.playlistAlbums.first(where: { $0.sourceLink == link }) {
                state.move(strays, to: into)
                _ = await waitUntil(30) { state.moving.isEmpty }
                check(state.toast?.text == PlaylistSongs.done(2, name: nil, action: .move, playlist: "Road Mix"), "move: the pill says “\(state.toast?.text ?? "nothing")”")
                check(!FileManager.default.fileExists(atPath: root.appending(path: "Harbour Lights.m4a").path)
                    && !FileManager.default.fileExists(atPath: root.appending(path: "June Harlow - Open Road.m4a").path), "move: the originals are gone")
                let moved = library.playlistAlbums.first { $0.sourceLink == link }
                check(moved?.songs.map(\.title) == ["Open Road", "Coast Road", "Paper Lanterns", "Harbour Lights"],
                      "move: the playlist lists the new song once and Open Road once (\(moved?.songs.map(\.title) ?? []))")
                let brandt = library.album(id: AlbumShelves.id(artist: "Ola Brandt", shelf: .singles))
                check(brandt?.songs.map(\.title) == ["Coast Road"], "move: the moved single leaves its artist's Singles (\(brandt?.songs.map(\.title) ?? []))")
            }
        }

        /// A two-second song at `path` inside `root`, with `change` written into it.
        private static func song(_ root: URL, _ path: String, _ change: TagEdit.Change) async throws {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
            do {
                let file = try AVAudioFile(forWriting: url, settings: settings)
                let frames = AVAudioFrameCount(2 * 44100)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return }
                buffer.frameLength = frames
                // A tone whose pitch differs for each path, so no two songs share their audio.
                let hz = 220 + Float(path.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 4001 } % 400)
                for channel in 0 ..< Int(file.processingFormat.channelCount) {
                    for frame in 0 ..< Int(frames) {
                        buffer.floatChannelData?[channel][frame] = 0.2 * sin(2 * .pi * hz * Float(frame) / 44100)
                    }
                }
                try file.write(from: buffer)
            }
            let result = await TagEdit.apply([TagEdit.Edit(url: url, change: change)], move: false)
            if let failed = result.failed.first { throw failed.failure }
        }

        private static func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return condition()
        }

        static var logURL: URL {
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("playlist-songs-selftest.log")
        }

        private static func log(_ line: String) {
            print(line)
            let text = line + "\n"
            if let handle = try? FileHandle(forWritingTo: logURL) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                try? Data(text.utf8).write(to: logURL)
            }
        }
    }
#endif

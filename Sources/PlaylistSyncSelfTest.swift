import AVFoundation
import Foundation

/// `--playlist-sync-selftest`: a synced playlist album with a stand-in for yt-dlp, whose playlist grows between syncs.
/// The songs added to the playlist come into the album numbered after its last song, a song that the library has in
/// another album comes as a clone of that copy, a song deleted from the album stays away, and a song added at the top
/// of the playlist comes too. Everything goes into a temporary folder.
enum PlaylistSyncSelfTest {
    static func run() -> Never {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[OnlineLinks.allowedKey] = false
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        Task { @MainActor in
            var failures: Int32 = 0
            func report(_ ok: Bool, _ line: String) {
                if !ok { failures += 1 }
                print((ok ? "PASS  " : "FAIL  ") + line)
            }
            let root = FileManager.default.temporaryDirectory.appending(path: "muskey-playlist-sync-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            guard prepare(root) else {
                print("FAIL  the stand-in for yt-dlp couldn't be written")
                exit(1)
            }
            await sync(root, report: report)
            try? FileManager.default.removeItem(at: root)
            exit(failures)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(180))
        print("FAIL  the self-test took longer than 3 minutes")
        exit(2)
    }

    static let ids = ["syncaaaaaa1", "syncbbbbbb2", "synccccccc3", "syncdddddd4", "synceeeeee5", "syncffffff6", "syncgggggg7", "synchhhhhh8"]
    static let titles = ["Song One", "Song Two", "Song Three", "Track Four", "Song Five", "Song Six", "Song Seven", "Song Eight"]

    @MainActor private static func prepare(_ root: URL) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        // A different tone for each video, so no song reads as another one's recording.
        for (index, id) in ids.enumerated() where !writeSong(root.appending(path: "song-\(id).m4a"), pitch: 300 + Double(index) * 70) { return false }
        let script = root.appending(path: "yt-dlp")
        let text = fakeDownloader.replacingOccurrences(of: "__ROOT__", with: root.path)
        guard (try? text.write(to: script, atomically: true, encoding: .utf8)) != nil,
              (try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)) != nil
        else { return false }
        Downloader.override = script
        AlbumAdder.testWorks = root.appending(path: "works")
        LinkCache.testFolder = root.appending(path: "links")
        PlaylistSyncer.testFile = root.appending(path: "playlist-sync.json")
        PlaylistSyncer.testRoot = root.appending(path: "synced")
        return true
    }

    private static func writeSong(_ url: URL, pitch: Double) -> Bool {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let frames = AVAudioFrameCount(44100 * 6)
        guard let file = try? AVAudioFile(forWriting: url, settings: settings),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)
        else { return false }
        buffer.frameLength = frames
        for channel in 0 ..< Int(file.processingFormat.channelCount) {
            for frame in 0 ..< Int(frames) {
                buffer.floatChannelData?[channel][frame] = 0.2 * sin(Float(frame) * 2 * .pi * Float(pitch) / 44100)
            }
        }
        return (try? file.write(from: buffer)) != nil
    }

    /// The playlist lists the videos named in `playlist.txt`, one id and title a line, in its order.
    private static let fakeDownloader = #"""
    #!/bin/bash
    root="__ROOT__"
    out=""; dump=0; info=0; prev=""; link=""
    for a in "$@"; do
      [ "$prev" = "-o" ] && out="$a"
      [ "$a" = "--dump-single-json" ] && dump=1
      [ "$a" = "--write-info-json" ] && info=1
      prev="$a"; link="$a"
    done
    name="${link##*[=/]}"
    if [ $dump = 1 ]; then
      case "$link" in
        *list=*)
          entries=""
          while IFS='|' read -r id title; do
            [ -z "$id" ] && continue
            [ -n "$entries" ] && entries="$entries,"
            entries="$entries{\"url\":\"https://www.youtube.com/watch?v=$id\",\"title\":\"$title\",\"duration\":6}"
          done < "$root/playlist.txt"
          printf '{"_type":"playlist","title":"Harbour Lights","uploader":"Mira Vale","entries":[%s]}\n' "$entries";;
        *) printf '{"title":"Song %s","uploader":"Mira Vale","duration":6,"webpage_url":"%s"}\n' "$name" "$link";;
      esac
      exit 0
    fi
    file=$(printf '%s' "$out" | sed 's/%(ext)s/m4a/')
    cp "$root/song-$name.m4a" "$file" || exit 1
    if [ $info = 1 ]; then printf '{"title":"Song %s","uploader":"Mira Vale"}' "$name" > "${file%.m4a}.info.json"; echo "muskey-title {\"title\":\"Song $name\"}"; else echo 'muskey-info {"duration":6}'; fi
    echo "muskey-progress 4000 4000 NA"
    echo "muskey-file $file"
    exit 0
    """#

    private static func setPlaylist(_ root: URL, _ indices: [Int]) {
        let lines = indices.map { "\(ids[$0])|\(titles[$0])" }.joined(separator: "\n") + "\n"
        try? lines.write(to: root.appending(path: "playlist.txt"), atomically: true, encoding: .utf8)
    }

    @MainActor private static func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    @MainActor private static func sync(_ root: URL, report: (Bool, String) -> Void) async {
        let fm = FileManager.default
        let adder = AlbumAdder.shared, syncer = PlaylistSyncer.shared
        let synced = root.appending(path: "synced")
        adder.destination = { synced }
        // The library has "Track Four" in another album of the same artist.
        let other = synced.appending(path: "Mira Vale/Other Album/01 Track Four.m4a")
        try? fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: root.appending(path: "song-\(ids[3]).m4a"), to: other)
        adder.librarySongs = { [("Track Four", "Mira Vale", other)] }
        let link = "https://www.youtube.com/playlist?list=PLsyncselftest0000"
        let album = synced.appending(path: "Mira Vale/Harbour Lights")
        func names() -> [String] { AlbumNames.songFiles(in: album).map(\.lastPathComponent) }

        // The first add of the playlist, with three songs.
        setPlaylist(root, [0, 1, 2])
        let first = adder.add(link, quiet: true)
        let added = await wait(60) { first.status.done }
        report(added && first.status.error == nil, "the playlist was added as an album (\(first.status.error ?? "no error"))")
        report(names() == ["01 Song One.m4a", "02 Song Two.m4a", "03 Song Three.m4a"], "the album has the playlist's three songs: \(names())")

        // An album of an earlier run is found by its playlist link, also in its other form.
        let found = await syncer.findAlbum("https://music.youtube.com/playlist?list=PLsyncselftest0000")
        report(found?.folder == "Mira Vale/Harbour Lights" && found?.album == "Harbour Lights" && found?.artist == "Mira Vale",
               "the album is found by its playlist link: \(String(describing: found))")

        // Sync on: nothing new yet.
        let enabled = syncer.enable(link: link, album: "Harbour Lights", artist: "Mira Vale", folder: "Mira Vale/Harbour Lights", shown: false)
        report(enabled != nil, "sync turned on for the album")
        report(await wait(30) { !syncer.isSyncing(link) }, "the first sync ended")
        report(syncer.playlist(link)?.added == 0, "the first sync added nothing: \(String(describing: syncer.playlist(link)?.added))")
        report(Set(syncer.playlist(link)?.videos ?? []) == Set(ids[0 ... 2]), "the album's three videos are known")
        // A short playlist is listed in full again too, since its feed can end before the playlist does.
        let listed = syncer.playlist(link)?.listed
        report(listed != nil && !PlaylistFeed.listingDue(listed: listed), "a playlist that was just listed waits")
        report(PlaylistFeed.listingDue(listed: listed, now: Date().addingTimeInterval(PlaylistFeed.listEvery + 1)), "a playlist of three songs is listed again after 6 hours")

        // Two songs at the end: one that the library has, one new.
        setPlaylist(root, [0, 1, 2, 3, 4])
        syncer.sync(link, shown: false)
        report(await wait(60) { !syncer.isSyncing(link) }, "the second sync ended")
        report(names() == ["01 Song One.m4a", "02 Song Two.m4a", "03 Song Three.m4a", "04 Track Four.m4a", "05 Song Five.m4a"],
               "the two songs came after the last song: \(names())")
        let four = album.appending(path: "04 Track Four.m4a")
        if let tags = try? await TagEdit.read(four) {
            report(tags.album == "Harbour Lights" && tags.track == 4, "the song from the library has the album's tags: \(tags.album ?? "-") \(tags.track ?? 0)")
            report(tags.albumLink == link, "the song from the library has the playlist's link")
        } else {
            report(false, "the song from the library can be read")
        }
        if let range = TagWriter.audioRange(other) {
            let offset = Int64(range.lowerBound + UInt64(range.count / 2)) / 4096 * 4096
            report(FileClone.sharesBlock(other, four, at: offset), "the song from the library is a clone of the library's copy")
        }
        if let tags = try? await TagEdit.read(album.appending(path: "05 Song Five.m4a")) {
            report(tags.track == 5 && tags.album == "Harbour Lights", "the new song is track 5 of the album")
        }
        report(syncer.playlist(link)?.count == 5, "the playlist's length is known: \(String(describing: syncer.playlist(link)?.count))")

        // A song deleted from the album stays away.
        try? fm.removeItem(at: album.appending(path: "05 Song Five.m4a"))
        syncer.sync(link, shown: false)
        report(await wait(30) { !syncer.isSyncing(link) }, "the third sync ended")
        report(!names().contains { $0.contains("Song Five") }, "the deleted song didn't come back: \(names())")

        // The pill shows a sync that started on its own only once it has songs to download.
        var shownAtEnd: [Bool] = []
        adder.onChange = { job in if job.sync != nil, job.status.done { shownAtEnd.append(!job.quiet) } }

        // A song added at the top of the playlist comes after the album's last song.
        setPlaylist(root, [5, 0, 1, 2, 3, 4])
        syncer.sync(link, shown: false, notice: true)
        report(await wait(60) { !syncer.isSyncing(link) }, "the fourth sync ended")
        report(names().last == "05 Song Six.m4a", "the song added at the top is the album's next song: \(names())")
        report(shownAtEnd.last == true, "a check that downloads songs shows in the pill")

        syncer.sync(link, shown: false, notice: true)
        report(await wait(30) { !syncer.isSyncing(link) }, "the fifth sync ended")
        report(shownAtEnd.last == false, "a check that downloads nothing doesn't show")

        // Playlist downloads turned off in Settings > General > Notices.
        let notice = Preferences.shared.playlistNotice
        Preferences.shared.playlistNotice = false
        setPlaylist(root, [7, 5, 0, 1, 2, 3, 4])
        syncer.sync(link, shown: false, notice: true)
        report(await wait(60) { !syncer.isSyncing(link) }, "the sync with the notice off ended")
        report(names().last == "06 Song Eight.m4a", "the check downloaded the new song: \(names())")
        report(shownAtEnd.last == false, "with Playlist downloads off, a check that downloads songs doesn't show")
        Preferences.shared.playlistNotice = notice

        // Videos that the iPhone sent while turning sync on count as known for the sync that starts right away.
        syncer.disable(link: link)
        setPlaylist(root, [6, 5, 0, 1, 2, 3, 4])
        let refused = syncer.handle(PlaylistSyncRequest(link: link, folder: "Mira Vale/Harbour Lights", album: "Harbour Lights", artist: "Mira Vale", on: true,
                                                        videos: [ids[6]]), shown: false)
        report(refused == nil, "sync turned on again from a request: \(refused ?? "accepted")")
        report(await wait(30) { !syncer.isSyncing(link) }, "the sync after turning on ended")
        report(!names().contains { $0.contains("Song Seven") }, "a video that the iPhone added isn't downloaded again: \(names())")
        report(syncer.playlist(link)?.videos.contains(ids[6]) == true, "the iPhone's video is known")
        report(syncer.playlist(link)?.error == nil, "no sync failed")

        // The same playlist added again, while the library still has "Track Four" in the other album too.
        syncer.disable(link: link)
        setPlaylist(root, [0, 1, 2, 3])
        let before = names()
        let again = adder.add(link, quiet: true)
        report(await wait(60) { again.status.done }, "the second add of the playlist ended")
        report(again.status.error == nil && names() == before, "a second add writes no song twice: \(names())")
        // The album's song has another title, so it downloads and is told by its audio.
        try? await TagWriter.write(TagEdit.Change(title: "Fourth"), to: four, tags: TagEdit.read(four), playing: false)
        let third = adder.add(link, quiet: true)
        report(await wait(60) { third.status.done }, "the third add of the playlist ended")
        report(third.status.error == nil && names() == before, "a song with another title in the album isn't written twice: \(names())")
        let hidden = (try? fm.contentsOfDirectory(atPath: album.path).filter { $0.hasPrefix(".") }) ?? []
        report(hidden.isEmpty, "no hidden file is left in the album: \(hidden)")
    }
}

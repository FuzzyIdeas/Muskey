import AVFoundation
import Foundation

/// `--duplicates-selftest`: the duplicate finder on songs that it makes in a temporary folder. A song made of notes,
/// chords, bass and noise bursts is written as an AAC, copied, encoded again at another bitrate with a short delay
/// and written as a WAV, which are the duplicates. Its other versions aren't: the song without its first 8 seconds,
/// another intro, another song, the song a little slower, a little higher, faded out early, or with a part in the
/// middle replaced. Then the checks at add time, the cache, and the moves to a folder that stands for the Trash. Last,
/// clones of one song in several albums, which share their audio blocks and are no duplicates of each other.
enum DuplicatesSelfTest {
    static let rate = 44100.0
    static let seconds = 40.0

    static func run() -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ line: String) {
            if !ok { failures += 1 }
            print((ok ? "PASS  " : "FAIL  ") + line)
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "muskey-duplicates-\(UUID().uuidString.prefix(8))")
        let library = root.appending(path: "Library")
        let adds = root.appending(path: "Adds")
        let trash = root.appending(path: "Trash")
        for folder in [library, adds, trash] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        let cache = DuplicateCache(folder: root.appending(path: "Cache"))

        // The song and its versions.
        let song = Synth.song(seed: 1, seconds: seconds)
        let delay = Int(0.03 * rate)
        let delayed = [Float](repeating: 0, count: delay) + song.dropLast(delay)
        let eight = Int(8 * rate)
        let intro = Array(Synth.song(seed: 2, seconds: 8)) + song.dropLast(eight)
        var faded = song
        let fadeFrom = faded.count - Int(10 * rate)
        for i in fadeFrom ..< faded.count { faded[i] *= Float(1 - Double(i - fadeFrom) / Double(faded.count - fadeFrom)) }
        var edited = song
        let middle = edited.count / 2
        let patch = Synth.song(seed: 4, seconds: 1.5)
        for k in patch.indices { edited[middle + k] = patch[k] }

        let files: [(name: String, samples: [Float]?, kind: Kind, duplicate: Bool)] = [
            ("Mira Vale/Harbour Lights/01 Paper Lanterns.m4a", song, .aac(192_000), true),
            ("Mira Vale/Singles/Paper Lanterns.m4a", nil, .copy, true),
            ("Mira Vale/Live/Paper Lanterns (radio).m4a", delayed, .aac(96000), true),
            ("Lossless/Paper Lanterns.wav", song, .wav, true),
            ("Mira Vale/Singles/Paper Lanterns (cut).m4a", Array(song.dropFirst(eight)), .aac(192_000), false),
            ("Mira Vale/Singles/Paper Lanterns (new intro).m4a", intro, .aac(192_000), false),
            ("June Harlow/Tides/03 Salt Roads.m4a", Synth.song(seed: 3, seconds: seconds), .aac(192_000), false),
            ("Mira Vale/Live/Paper Lanterns (live).m4a", Synth.song(seed: 1, seconds: seconds, stretch: 1.006), .aac(192_000), false),
            ("Mira Vale/Live/Paper Lanterns (tuned up).m4a", Synth.song(seed: 1, seconds: seconds, cents: 30), .aac(192_000), false),
            ("Mira Vale/Singles/Paper Lanterns (fade).m4a", faded, .aac(192_000), false),
            ("Mira Vale/Singles/Paper Lanterns (edit).m4a", edited, .aac(192_000), false),
        ]
        var urls: [URL] = []
        for file in files {
            let url = library.appending(path: file.name)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch file.kind {
            // A full copy: FileManager would clone the file, and clones aren't duplicates.
            case .copy: try? Data(contentsOf: library.appending(path: files[0].name)).write(to: url)
            default: write(file.samples ?? [], kind: file.kind, to: url)
            }
            urls.append(url)
        }
        // Files that aren't audio, which the scan skips.
        fm.createFile(atPath: library.appending(path: "Mira Vale/empty.m4a").path, contents: Data())
        fm.createFile(atPath: library.appending(path: "Mira Vale/notes.mp3").path, contents: Data("not a song".utf8))
        let all = urls + [library.appending(path: "Mira Vale/empty.m4a"), library.appending(path: "Mira Vale/notes.mp3")]

        // Each version against the song, with the numbers that decided it.
        guard let original = try? AudioPrint.read(urls[0]) else {
            check(false, "the song can't be fingerprinted")
            return failures
        }
        for (k, file) in files.enumerated().dropFirst() {
            guard let print = try? AudioPrint.read(urls[k]) else {
                check(false, "\(file.name) can't be fingerprinted")
                continue
            }
            let comparison = original.compare(with: print)
            let lengths = abs(print.seconds - original.seconds) <= DuplicateFinder.lengthTolerance
            let found = lengths && comparison.sameRecording
            check(found == file.duplicate, "\(file.name): \(file.duplicate ? "same recording" : "not the same") (length \(String(format: "%.2f", print.seconds)) s, \(comparison))")
        }

        // The scan.
        func candidates() -> [DuplicateCandidate] {
            all.filter { fm.fileExists(atPath: $0.path) }.map { url in
                DuplicateCandidate(url: url, added: Date(), folder: url.deletingLastPathComponent().path, title: "Paper Lanterns", artist: "Mira Vale",
                                   inAlbum: url.lastPathComponent.hasPrefix("01 "))
            }
        }
        let first = DuplicateFinder.scan(candidates(), cache: cache)
        let expected = Set(files.indices.filter { files[$0].duplicate }.map { urls[$0].path })
        check(first.groups.count == 1, "one group of duplicates (\(first.groups.count))")
        if let group = first.groups.first {
            check(Set(group.copies.map(\.path)) == expected, "the group holds the copy, the re-encode and the WAV (\(group.copies.map(\.name).joined(separator: ", ")))")
            check(group.copies[0].path == urls[3].path, "the WAV is the copy to keep (\(group.copies[0].name))")
            check(group.kind == .sameRecording, "the group is the same recording")
            if group.copies.count > 2 {
                check(group.copies[1].path == urls[0].path || group.copies[1].path == urls[1].path,
                      "the AAC at 192 kbps comes before the one at 96 kbps (\(group.copies.map { "\($0.name) \($0.bitrate) kbps" }.joined(separator: ", ")))")
            }
        }
        check(first.counts.unreadable == 2, "the empty file and the text file are skipped (\(first.counts.unreadable))")
        check(cache.hash(urls[0]) != nil && cache.hash(urls[0]) == cache.hash(urls[1]), "the copy has the same hash as the song")
        check(cache.entry(for: urls[4])?.printed != true, "the song that is 8 seconds shorter has no candidate and isn't decoded (\(first.counts.printed) of \(files.count) fingerprinted)")

        let again = DuplicateFinder.scan(candidates(), cache: cache)
        check(again.counts.printed == 0 && again.counts.hashed == 0, "a second scan reads nothing again (\(again.counts.printed) fingerprinted, \(again.counts.hashed) hashed)")
        check(again.groups.map(\.copies) == first.groups.map(\.copies), "a second scan finds the same group")

        // At add time.
        let addedCopy = adds.appending(path: "Paper Lanterns.m4a")
        try? Data(contentsOf: urls[0]).write(to: addedCopy)
        let sameFile = DuplicateFinder.findCopy(of: addedCopy, among: urls, cache: cache)
        check(sameFile.map { [urls[0].path, urls[1].path].contains($0.path) } == true, "an added copy is found as the same file (\(sameFile?.lastPathComponent ?? "none"))")
        let reencoded = adds.appending(path: "Paper Lanterns (video).m4a")
        write([Float](repeating: 0, count: Int(0.012 * rate)) + song.dropLast(Int(0.012 * rate)), kind: .aac(128_000), to: reencoded)
        let sameRecording = DuplicateFinder.findCopy(of: reencoded, among: urls, cache: cache)
        check(sameRecording.map { expected.contains($0.path) } == true, "an added re-encode is found as the same recording (\(sameRecording?.lastPathComponent ?? "none"))")
        let other = adds.appending(path: "Low Tide.m4a")
        write(Synth.song(seed: 5, seconds: seconds), kind: .aac(192_000), to: other)
        check(DuplicateFinder.findCopy(of: other, among: urls, cache: cache) == nil, "an added song that the library doesn't have isn't found")
        check(DuplicateFinder.findCopy(of: urls[7], among: Array(urls[..<7]), cache: cache) == nil, "the live version isn't found as a copy")

        // The Trash, here a folder.
        func move(_ url: URL) throws { try fm.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        guard let group = first.groups.first else { return failures }
        // A copy that changed after the scan stays.
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: urls[2].path)
        let moved = DuplicateFinder.trash(group, keep: urls[3].path, cache: cache, move: move)
        check(Set(moved.moved) == [urls[0].path, urls[1].path], "the copies move to the Trash (\(moved.moved.map { URL(fileURLWithPath: $0).lastPathComponent }))")
        check(moved.left.map(\.path) == [urls[2].path], "a copy that changed after the scan stays (\(moved.left.map(\.reason)))")
        check(fm.fileExists(atPath: urls[3].path), "the copy to keep stays")
        let rescan = DuplicateFinder.scan(candidates(), cache: cache)
        check(rescan.groups.count == 1 && rescan.groups[0].copies.count == 2, "a new scan finds the WAV and the re-encode")
        if let last = rescan.groups.first {
            let rest = DuplicateFinder.trash(last, keep: urls[3].path, cache: cache, move: move)
            check(rest.moved == [urls[2].path], "the re-encode moves to the Trash too (\(rest.left.map { "\(URL(fileURLWithPath: $0.path).lastPathComponent): \($0.reason)" }))")
        }
        check(DuplicateFinder.scan(candidates(), cache: cache).groups.isEmpty, "no duplicates are left")

        // One file under two paths, as a music folder inside another or a link to one gives.
        let link = root.appending(path: "Linked")
        try? fm.createSymbolicLink(at: link, withDestinationURL: urls[6].deletingLastPathComponent())
        let twice = [urls[6], link.appending(path: urls[6].lastPathComponent)].map {
            DuplicateCandidate(url: $0, added: Date(), folder: $0.deletingLastPathComponent().path)
        }
        check(DuplicateFinder.scan(twice, cache: cache).groups.isEmpty, "a file listed under two paths isn't its own duplicate")
        if let entry = cache.entry(for: urls[6]) {
            let copies = twice.map { DuplicateFinder.group([$0], entries: [entry]).copies[0] }
            let group = DuplicateGroup(id: "twice", kind: .sameFile, title: "Salt Roads", artist: nil, copies: copies)
            let result = DuplicateFinder.trash(group, keep: copies[0].path, cache: cache, move: move)
            check(result.moved.isEmpty && fm.fileExists(atPath: urls[6].path), "the Trash refuses a copy that is the file to keep (\(result.left.map(\.reason)))")
        }

        clones(root: root, cache: cache, move: move, check: check)
        print(failures == 0 ? "all duplicate checks passed" : "\(failures) duplicate checks failed")
        return failures
    }

    /// Scans the audio files of `folder` twice, the second time with what the first one kept, and prints the groups,
    /// the counts and the times. The cache goes in a temporary folder unless `cache` names one.
    static func scan(_ folder: String, cache path: String?) -> Int32 {
        let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
        let audio: Set<String> = ["m4a", "mp3", "aac", "wav", "aif", "aiff", "flac", "caf", "opus", "ogg", "alac", "m4b"]
        let files = ((FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])?
                .allObjects as? [URL]) ?? []).filter { audio.contains($0.pathExtension.lowercased()) }
        let songs = files.map { url in
            DuplicateCandidate(url: url, added: Date(), folder: url.deletingLastPathComponent().path.replacingOccurrences(of: root.path, with: root.lastPathComponent),
                               inAlbum: url.lastPathComponent.first?.isNumber == true)
        }
        let folder = path.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appending(path: "muskey-duplicates-scan-\(UUID().uuidString.prefix(8))")
        defer { if path == nil { try? FileManager.default.removeItem(at: folder) } }
        let cache = DuplicateCache(folder: folder)
        var groups: [DuplicateGroup] = []
        for pass in 1 ... 2 {
            let started = Date()
            let result = DuplicateFinder.scan(songs, cache: cache)
            let c = result.counts
            print(String(format: "scan %d: %.1f s, %d songs, %d unreadable, %d pairs of similar length, %d hashed, %d fingerprinted, %d compared, %d groups",
                         pass, Date().timeIntervalSince(started), c.songs, c.unreadable, c.pairs, c.hashed, c.printed, c.compared, result.groups.count))
            groups = result.groups
        }
        for group in groups {
            print("\(group.title)\(group.artist.map { " · \($0)" } ?? "") (\(group.kind == .sameFile ? "same file" : "same recording"))")
            for (k, copy) in group.copies.enumerated() {
                print("  \(k == 0 ? "keep" : "    ")  \(copy.folder)/\(copy.name)  \(copy.format)  \(copy.bitrate) kbps  \(DuplicateText.size(copy.size))")
            }
        }
        return 0
    }

    /// One song in three albums as clones that share their audio blocks, one of them with a longer end as after a tag
    /// write, and a full copy of it elsewhere.
    static func clones(root: URL, cache: DuplicateCache, move: (URL) throws -> Void, check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let folder = root.appending(path: "Clones")
        let album = folder.appending(path: "Ada Brook/Lanterns/01 Ember.m4a")
        let deluxe = folder.appending(path: "Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        let playlist = folder.appending(path: "Playlists/Evening/Ember.m4a")
        let download = folder.appending(path: "Downloads/Ember.m4a")
        for url in [album, deluxe, playlist, download] { try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        write(Synth.song(seed: 6, seconds: seconds), kind: .aac(192_000), to: album)
        guard (try? FileClone.clone(album, to: deluxe)) == true, (try? FileClone.clone(album, to: playlist)) == true else {
            return print("SKIP  clones: the temporary folder is on a disk that can't clone")
        }
        // A free atom after the rest, which changes only the last block, as a tag write on a clone does.
        if let handle = try? FileHandle(forWritingTo: playlist) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data([0, 0, 0, 16]) + Data("free".utf8) + Data(count: 8))
            try? handle.close()
        }
        try? Data(contentsOf: album).write(to: download)
        check(DuplicateFinder.storedOnce(album, deluxe) && DuplicateFinder.storedOnce(album, playlist), "the clones share their audio blocks")
        check(!DuplicateFinder.storedOnce(album, download), "the full copy shares nothing")

        func candidates(_ urls: [URL]) -> [DuplicateCandidate] {
            urls.map { DuplicateCandidate(url: $0, added: Date(), folder: $0.deletingLastPathComponent().path, title: "Ember", artist: "Ada Brook",
                                          inAlbum: $0.lastPathComponent.hasPrefix("01 ")) }
        }
        let alone = DuplicateFinder.scan(candidates([album, deluxe, playlist]), cache: cache)
        check(alone.groups.isEmpty, "clones of one song aren't duplicates (\(alone.groups.map { $0.copies.map(\.name) }))")

        let found = DuplicateFinder.scan(candidates([album, deluxe, playlist, download]), cache: cache)
        check(found.groups.count == 1 && found.groups.first?.copies.count == 2,
              "the full copy and one of the clones make a group (\(found.groups.map { $0.copies.map(\.folder) }))")
        guard let group = found.groups.first, group.copies.count == 2 else { return }
        check(group.copies[0].clones?.count == 2 && group.copies[1].path == download.path,
              "the copy with clones is the one to keep, and the full copy goes (\(group.copies.map { "\($0.name) \($0.clones?.count ?? 0)" }))")
        let size = (try? download.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? -1
        check(group.extraSize == size, "only the full copy counts as extra space (\(group.extraSize) of \(size) bytes)")

        check(DuplicateFinder.findCopy(of: deluxe, among: [album], cache: cache) == nil, "an added clone isn't found as a copy")
        check(DuplicateFinder.findCopy(of: download, among: [album], cache: cache)?.path == album.path, "an added full copy is found")

        let result = DuplicateFinder.trash(group, keep: group.copies[0].path, cache: cache, move: move)
        check(result.moved == [download.path], "only the full copy moves to the Trash (\(result.moved.map { URL(fileURLWithPath: $0).lastPathComponent }))")
        check([album, deluxe, playlist].allSatisfy { fm.fileExists(atPath: $0.path) }, "the clones stay")

        // A group that lists two clones, as one made before a clone was: the Trash refuses the clone of the kept copy.
        if let first = cache.entry(for: album), let second = cache.entry(for: deluxe) {
            let copies = zip(candidates([album, deluxe]), [first, second]).map { DuplicateFinder.group([$0.0], entries: [$0.1]).copies[0] }
            let stale = DuplicateGroup(id: "clones", kind: .sameFile, title: "Ember", artist: "Ada Brook", copies: copies)
            let refused = DuplicateFinder.trash(stale, keep: album.path, cache: cache, move: move)
            check(refused.moved.isEmpty && fm.fileExists(atPath: deluxe.path), "the Trash refuses a clone of the copy to keep (\(refused.left.map(\.reason)))")
        }
    }

    enum Kind {
        case aac(Int), wav, copy
    }

    /// Writes mono samples to both channels of a file.
    static func write(_ samples: [Float], kind: Kind, to url: URL) {
        var settings: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]
        switch kind {
        case let .aac(bitrate):
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = bitrate
        case .wav, .copy:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
        }
        guard let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100)
        else { return print("can't write \(url.lastPathComponent)") }
        var at = 0
        while at < samples.count {
            let n = min(44100, samples.count - at)
            for channel in 0 ..< 2 {
                samples.withUnsafeBufferPointer { source in
                    buffer.floatChannelData![channel].update(from: source.baseAddress! + at, count: n)
                }
            }
            buffer.frameLength = AVAudioFrameCount(n)
            try? file.write(from: buffer)
            at += n
        }
        file.close()
    }

    /// Music that changes all the time and across the whole spectrum, as a fingerprint needs: chords of notes with
    /// their harmonics, a bass line and bursts of noise, all from a seed. `stretch` plays it slower and `cents` higher.
    enum Synth {
        static func song(seed: UInt64, seconds: Double, stretch: Double = 1, cents: Double = 0) -> [Float] {
            var state = seed &* 0x9E37_79B9_7F4A_7C15
            func next() -> Double {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return Double(z ^ (z >> 31)) / Double(UInt64.max)
            }
            let count = Int(seconds * rate)
            var out = [Float](repeating: 0, count: count)
            let tune = pow(2, cents / 1200)
            func note(_ midi: Double, at start: Double, length: Double, gain: Double, harmonics: Int) {
                let frequency = 440 * pow(2, (midi - 69) / 12) * tune
                let first = Int(start * stretch * rate), frames = Int(length * stretch * rate)
                guard first < count else { return }
                for k in 0 ..< min(frames, count - first) {
                    let t = Double(k) / rate
                    let envelope = min(1, t / 0.01) * exp(-t / (length * stretch / 3))
                    var value = 0.0
                    for h in 1 ... harmonics { value += sin(2 * .pi * frequency * Double(h) * t) / Double(h) }
                    out[first + k] += Float(gain * envelope * value)
                }
            }
            let scale = [0.0, 2, 3, 5, 7, 8, 10]
            var time = 0.0
            while time < seconds {
                let length = [0.25, 0.5, 0.75, 1.0][Int(next() * 4) % 4]
                let root = 60 + scale[Int(next() * 7) % 7]
                for voice in 0 ..< 1 + Int(next() * 3) {
                    note(root + [0, 3, 7, 12][voice] + (next() < 0.2 ? 12 : 0), at: time, length: length * 1.5, gain: 0.08 + 0.1 * next(), harmonics: 5)
                }
                note(36 + scale[Int(next() * 7) % 7], at: time, length: length, gain: 0.15, harmonics: 3)
                // A burst of noise on some beats, like a drum.
                if next() < 0.6 {
                    let first = Int(time * stretch * rate)
                    var low = 0.0
                    let bright = next()
                    for k in 0 ..< min(Int(0.12 * rate), max(0, count - first)) {
                        low += (next() * 2 - 1 - low) * (0.05 + 0.9 * bright)
                        out[first + k] += Float(0.25 * low * exp(-Double(k) / rate / 0.04))
                    }
                }
                time += length
            }
            let peak = out.map(abs).max() ?? 1
            return peak > 0 ? out.map { $0 / peak * 0.8 } : out
        }
    }
}

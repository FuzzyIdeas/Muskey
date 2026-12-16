import AVFoundation
import Foundation

/// `--download-cancel-selftest`: the ✕ of downloads, with a stand-in for yt-dlp that writes a short song for links
/// named `fast`, writes part of one and waits for links named `slow`, does the same and ignores the signal that ends it
/// for links named `stuck`, fails for links named `fail`, fails only the first time for links named `flaky`, writes
/// the song after 2 seconds for links named `later`, and fails the first time for links named `lag`, then waits like
/// `slow`. Everything goes into a temporary folder: the cache of
/// links, the work folders of albums and the folders that songs are added to.
enum DownloadCancelSelfTest {
    static func run() -> Never {
        // No Noiseblend lookups for the made-up songs, set only for this process, so the settings of the app stay as
        // they are.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[OnlineLinks.allowedKey] = false
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        Task { @MainActor in
            var failures: Int32 = 0
            func report(_ ok: Bool, _ line: String) {
                if !ok { failures += 1 }
                print((ok ? "PASS  " : "FAIL  ") + line)
            }
            let root = FileManager.default.temporaryDirectory.appending(path: "muskey-cancel-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            guard prepare(root) else {
                print("FAIL  the stand-in for yt-dlp couldn't be written")
                exit(1)
            }
            await albums(root, report: report)
            await links(root, report: report)
            try? FileManager.default.removeItem(at: root)
            exit(failures)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(240))
        print("FAIL  the self-test took longer than 4 minutes")
        exit(2)
    }

    /// The song, the stand-in for yt-dlp and the folders.
    @MainActor private static func prepare(_ root: URL) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let song = root.appending(path: "song.m4a")
        guard writeSong(song) else { return false }
        let script = root.appending(path: "yt-dlp")
        let text = fakeDownloader.replacingOccurrences(of: "__SONG__", with: song.path)
        guard (try? text.write(to: script, atomically: true, encoding: .utf8)) != nil,
              (try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)) != nil
        else { return false }
        Downloader.override = script
        AlbumAdder.testWorks = root.appending(path: "works")
        LinkCache.testFolder = root.appending(path: "links")
        return true
    }

    /// Two seconds of a tone as AAC in an M4A, which AVFoundation tags and copies like a downloaded song.
    private static func writeSong(_ url: URL) -> Bool {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        guard let file = try? AVAudioFile(forWriting: url, settings: settings),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 88200)
        else { return false }
        buffer.frameLength = 88200
        for channel in 0 ..< Int(file.processingFormat.channelCount) {
            for frame in 0 ..< Int(buffer.frameLength) {
                buffer.floatChannelData?[channel][frame] = 0.2 * sin(Float(frame) * 2 * .pi * 440 / 44100)
            }
        }
        return (try? file.write(from: buffer)) != nil
    }

    private static let fakeDownloader = #"""
    #!/bin/bash
    song="__SONG__"
    out=""; dump=0; info=0; prev=""; link=""
    for a in "$@"; do
      [ "$prev" = "-o" ] && out="$a"
      [ "$a" = "--dump-single-json" ] && dump=1
      [ "$a" = "--write-info-json" ] && info=1
      prev="$a"; link="$a"
    done
    name="${link##*[=/]}"
    entry() { printf '{"url":"https://example.com/song/%s","title":"%s","duration":2}' "$1" "$2"; }
    if [ $dump = 1 ]; then
      case "$link" in
        *slowonly*) entries="[$(entry slowX1 'Slow One'),$(entry slowX2 'Slow Two')]";;
        *stuck*) entries="[$(entry fast1 'Fast One'),$(entry stuck2 'Stuck Two')]";;
        *failing*) entries="[$(entry fast1 'Fast One'),$(entry fail2 'Failed Two')]";;
        *flaky*) entries="[$(entry fast1 'Fast One'),$(entry flaky2 'Flaky Two'),$(entry fail3 'Failed Three')]";;
        *requeue*) entries="[$(entry flaky9 'Flaky Nine'),$(entry later2 'Later Two')]";;
        *retrydelete*) entries="[$(entry fast1 'Fast One'),$(entry lag2 'Lag Two')]";;
        *playlist*) entries="[$(entry fast1 'Fast One'),$(entry slow2 'Slow Two'),$(entry slow3 'Slow Three')]";;
      esac
      case "$link" in
        *playlist*) printf '{"_type":"playlist","title":"Album - Harbour Lights","uploader":"Mira Vale","entries":%s}\n' "$entries";;
        *) printf '{"title":"Song %s","uploader":"Mira Vale","duration":2,"webpage_url":"%s"}\n' "$name" "$link";;
      esac
      exit 0
    fi
    file=$(printf '%s' "$out" | sed 's/%(ext)s/m4a/')
    ok() {
      cp "$song" "$file"
      if [ $info = 1 ]; then printf '{"title":"Song %s","uploader":"Mira Vale"}' "$name" > "${file%.m4a}.info.json"; echo "muskey-title {\"title\":\"Song $name\"}"; else echo 'muskey-info {"duration":2}'; fi
      echo "muskey-progress 4000 4000 NA"
      echo "muskey-file $file"
      exit 0
    }
    case "$name" in
      fail*)
        echo "ERROR: [example] $name: this song can't be downloaded" >&2
        exit 1;;
      flaky*)
        marker="$(dirname "$song")/tried-$name"
        if [ ! -f "$marker" ]; then
          touch "$marker"
          echo "ERROR: [example] $name: this song can't be downloaded yet" >&2
          exit 1
        fi
        ok;;
      later*)
        sleep 2
        ok;;
      lag*)
        marker="$(dirname "$song")/tried-$name"
        if [ ! -f "$marker" ]; then
          touch "$marker"
          echo "ERROR: [example] $name: this song can't be downloaded yet" >&2
          exit 1
        fi
        head -c 4000 /dev/zero > "$file.part"; echo 'muskey-info {"duration":2}'
        echo "muskey-progress 400 4000 NA"
        exec sleep 60;;
      stuck*)
        trap '' TERM
        head -c 4000 /dev/zero > "$file.part"; echo 'muskey-info {"duration":2}'
        echo "muskey-progress 400 4000 NA"
        sleep 40
        exit 1;;
      slow*)
        if [ $info = 1 ]; then head -c 4000 /dev/zero > "$file"; echo 'muskey-title {"title":"Slow"}'; else head -c 4000 /dev/zero > "$file.part"; echo 'muskey-info {"duration":2}'; fi
        echo "muskey-progress 400 4000 NA"
        exec sleep 60;;
      *)
        ok;;
    esac
    """#

    /// Waits until `condition` holds, for at most `seconds`.
    @MainActor private static func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    private static func files(in folder: URL) -> [String] {
        let base = folder.resolvingSymlinksInPath().path
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return all.filter { !$0.hasDirectoryPath }.map { String($0.resolvingSymlinksInPath().path.dropFirst(base.count + 1)) }.sorted()
    }

    // MARK: Albums

    @MainActor private static func albums(_ root: URL, report: (Bool, String) -> Void) async {
        let adder = AlbumAdder.shared
        let active = ActiveDownloads.shared
        // The library's Downloads view follows each add, as the app wires it.
        adder.onChange = { active.update($0) }
        var retried: ActiveDownloads.Album?
        active.onRetryAlbum = { retried = $0 }
        let link = "https://music.youtube.com/playlist?list=OLAK5uy_cancel"
        func row(_ job: AlbumJob) -> ActiveDownloads.Album? { active.albums.first { $0.id == job.id } }

        // Keep, once the first song finished and two still download: the ✕ asks, and Keep writes only that song.
        let keepInto = root.appending(path: "keep")
        let kept = adder.add(link, into: keepInto)
        let finished = await wait(20) { kept.status.added >= 1 && (kept.status.tracks ?? []).contains { $0.state == .downloading } }
        report(finished, "album keep       the first song finished while two download (\(kept.status.added) finished)")
        report(row(kept).map { $0.running && $0.finished == 1 && $0.total == 3 } == true,
               "album keep       the Downloads view lists the add: \(row(kept).map { "\($0.completed) of \($0.total), \($0.finished) finished" } ?? "no row")")
        let work = AlbumAdder.workFolder(for: kept)
        let parts = files(in: work).filter { $0.hasSuffix(".part") }
        let running = AlbumAdder.savedAdds().first { $0.folder.lastPathComponent == work.lastPathComponent }
        let interrupted = ActiveDownloads.rows(running.map { [$0] } ?? []).first
        report(running?.saved.title != nil && running?.saved.total == 3 && interrupted?.failure == "Interrupted" && interrupted?.link == link
            && interrupted?.into?.path == keepInto.path,
            "album restart    a running add is saved, and after a quit its row says \(interrupted?.failure ?? "nothing")")
        report(!kept.cancelled && !kept.status.done, "album keep       the add goes on until Keep or Delete is picked in the Stop menu")
        active.keep(kept.id)
        let keptEnded = await wait(15) { kept.status.done }
        let keptSongs = await AlbumDownload.songs(in: keepInto)
        report(keptEnded && kept.status.ended == .kept && keptSongs.map(\.title) == ["Fast One"] && kept.files.count == 1,
               "album keep       only the finished song is in the album: \(keptSongs.map(\.title)), ended \(kept.status.ended?.rawValue ?? "no")")
        let leftParts = files(in: work)
        report(!parts.isEmpty && leftParts.allSatisfy { $0.hasSuffix(".part") } && !leftParts.contains { $0.hasPrefix("1.") },
               "album keep       the work folder keeps only the parts of the songs that didn't finish: \(leftParts)")
        report(kept.status.tracks?.map(\.state) == [.done, .waiting, .waiting] && kept.status.error == nil && kept.status.stopped == nil,
               "album keep       the songs that didn't finish wait, with no error: \(kept.status.tracks?.map { "\($0.state)" } ?? [])")
        report(row(kept) == nil, "album keep       the Downloads view drops the add once Keep ended it")
        report(!FileManager.default.fileExists(atPath: work.appending(path: AlbumAdder.savedName).path),
               "album keep       Keep forgets the saved add, so no row comes back after a restart")

        // Delete, once a song finished: nothing of the album is left, neither its songs nor its work folder.
        let deleteInto = root.appending(path: "delete")
        let deleted = adder.add(link, into: deleteInto)
        let deleteStarted = await wait(20) { deleted.status.added >= 1 }
        let deleteWork = AlbumAdder.workFolder(for: deleted)
        active.delete(deleted.id)
        let deleteEnded = await wait(15) { deleted.status.done }
        report(deleteStarted && deleteEnded && deleted.status.ended == .deleted && files(in: deleteInto).isEmpty
            && !FileManager.default.fileExists(atPath: deleteWork.path)
            && ((try? FileManager.default.contentsOfDirectory(atPath: deleteInto.path)) ?? []).isEmpty,
            "album delete     no song, no folder and no work folder left: \(files(in: deleteInto))")
        report(row(deleted) == nil, "album delete     the Downloads view drops the add once Delete ended it")

        // Keep while a run of yt-dlp ignores the signal that ends it: the add still ends, within seconds.
        let stuck = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_stuck", into: root.appending(path: "stuck"))
        _ = await wait(20) { stuck.status.added >= 1 && (stuck.status.tracks ?? []).contains { $0.state == .downloading } }
        let pressed = Date()
        active.keep(stuck.id)
        let stuckEnded = await wait(25) { stuck.status.done }
        let stuckSongs = await AlbumDownload.songs(in: root.appending(path: "stuck"))
        report(stuckEnded && stuck.status.ended == .kept && stuckSongs.map(\.title) == ["Fast One"],
               String(format: "album stuck      Keep ended an add whose song didn't stop, in %.0f s, keeping %@", Date().timeIntervalSince(pressed), stuckSongs.map(\.title).description))

        // An add that ended with a failed song stays in the Downloads view until its ✕ or Retry.
        let failing = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_failing", into: root.appending(path: "failing"))
        _ = await wait(20) { failing.status.done }
        report(row(failing)?.failure == "1 song failed", "album failure    the Downloads view keeps the add with \(row(failing)?.failure ?? "no row")")
        let saved = AlbumAdder.savedAdds().first { $0.saved.link == failing.link }?.saved
        report(saved?.error != nil && saved?.failed == 1 && saved?.into == failing.into?.path,
               "album restart    the add saved its link, its folder and its failure: \(saved?.error ?? "nothing")")
        active.forget(failing.id)
        active.restore()
        let restored = active.albums.first { $0.restored && $0.link == failing.link }
        report(restored?.failure == "1 song failed" && restored?.into?.path == failing.into?.path && restored?.running == false,
               "album restart    after a launch, the Downloads view lists it again with \(restored?.failure ?? "no row")")
        active.update(failing)
        report(!active.albums.contains { $0.restored && $0.link == failing.link } && row(failing) != nil,
               "album restart    an add of the same album takes the place of the restored row")
        // Retry of a row from before the launch, which no add runs for: the link is added again into the same folder.
        active.forget(failing.id)
        active.restore()
        if let again = active.albums.first(where: { $0.restored && $0.link == failing.link }) { active.retry(again.id) }
        report(retried?.link == failing.link && retried?.into?.path == failing.into?.path && !active.albums.contains { $0.link == failing.link },
               "album restart    Retry of a row from before the launch adds the same link into the same folder again")
        retried = nil
        active.update(failing)
        // Retry of an add that ended: its failed song downloads again in the same add, and here it fails again.
        active.retry(failing.id)
        let retrying = row(failing)?.running == true && !failing.status.done
        _ = await wait(20) { failing.status.done }
        report(retrying && retried == nil && row(failing)?.failure == "1 song failed" && failing.status.tracks?.map(\.state) == [.done, .failed]
            && failing.files.count == 1,
            "album failure    Retry downloads the failed song again in the same add, which fails again with \(row(failing)?.failure ?? "no row")")
        active.dismiss(failing.id)

        await retries(root, report: report, row: row)
        report(row(failing) == nil, "album failure    its ✕ dismisses it")
        report(!AlbumAdder.savedAdds().contains { $0.saved.link == failing.link }, "album restart    the ✕ forgets the saved add")

        // A record whose folder isn't named after its link, as a link that is written another way would leave: the
        // restored row's ✕ forgets it by its folder.
        let odd = AlbumAdder.works.appending(path: "restoredrowtest0")
        try? FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
        try? JSONEncoder().encode(AlbumAdder.Saved(link: "https://music.youtube.com/playlist?list=OLAK5uy_restored", title: "Restored"))
            .write(to: odd.appending(path: AlbumAdder.savedName))
        active.restore()
        let oddRow = active.albums.first { $0.restored && $0.title == "Restored" }
        report(oddRow?.failure == "Interrupted", "album restart    an add that Muskey quit during comes back as \(oddRow?.failure ?? "no row")")
        if let oddRow { active.dismiss(oddRow.id) }
        report(!FileManager.default.fileExists(atPath: odd.appending(path: AlbumAdder.savedName).path) && !active.albums.contains { $0.title == "Restored" },
               "album restart    the ✕ of a restored row forgets the saved add in its folder")

        // Delete before any song finished deletes the parts that downloaded.
        let early = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_slowonly", into: root.appending(path: "early"))
        let earlyStarted = await wait(20) {
            (early.status.tracks ?? []).contains { $0.state == .downloading } && files(in: AlbumAdder.workFolder(for: early)).contains { $0 != AlbumAdder.savedName }
        }
        active.delete(early.id)
        let earlyEnded = await wait(15) { early.status.done }
        report(earlyStarted && earlyEnded && early.status.ended == .deleted
            && !FileManager.default.fileExists(atPath: AlbumAdder.workFolder(for: early).path) && files(in: root.appending(path: "early")).isEmpty,
            "album early      Delete before any song finished deletes the parts")

        // An album whose songs the library has, every one: the header of its tag sheet counts every song of the album,
        // not the songs that the add wrote.
        let sheets = Sheets()
        adder.onChange = { job in
            active.update(job)
            TagEditorApp.albumChanged(job, over: nil)
            if sheets.byJob[job.id] == nil { sheets.byJob[job.id] = TagEditorApp.review(job.id) }
        }
        adder.onWritten = { TagEditorApp.albumWritten($0) }
        let library = adder.librarySongs
        adder.librarySongs = { [("Fast One", "Mira Vale", nil), ("Slow Two", "Mira Vale", nil), ("Slow Three", "Mira Vale", nil)] }
        let known = adder.add(link, quiet: true, into: root.appending(path: "known"), library: true, review: true)
        let knownEnded = await wait(20) { known.status.done }
        // The rows get their files in a task after the songs are written.
        try? await Task.sleep(for: .milliseconds(300))
        let knownSheet = sheets.byJob[known.id]
        report(knownEnded && known.status.skipped == 3 && knownSheet.map { $0.downloaded == 3 && $0.total == 3 && $0.written == 0 } == true,
               "album sheet      an album that the library has whole reads \(knownSheet.map { "\($0.downloaded) of \($0.total) songs" } ?? "no sheet")")
        report(knownSheet.map { $0.ready && $0.canSave && !$0.table.hasChanges } == true, "album sheet      Save works once the add ended, without edits")
        adder.librarySongs = library
        adder.onChange = { active.update($0) }
        adder.onWritten = { _ in }

        // An album that waits for the one before it ends at once.
        let first = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_slowonly", into: root.appending(path: "first"))
        let queued = adder.add(link, into: root.appending(path: "queued"))
        active.delete(queued.id)
        report(!queued.started || queued.status.done, "album queued     the ✕ of an album that waits ends it at once (done: \(queued.status.done))")
        adder.finish(first.id, keep: false)
        _ = await wait(15) { first.status.done }
        report(files(in: root.appending(path: "queued")).isEmpty && files(in: root.appending(path: "first")).isEmpty, "album queued     neither album left a file")
    }

    /// Retry of songs that failed: one song from its row in the tag sheet, every song from the Downloads view, and a song
    /// that failed while the album still downloads.
    @MainActor private static func retries(_ root: URL, report: (Bool, String) -> Void, row: (AlbumJob) -> ActiveDownloads.Album?) async {
        let adder = AlbumAdder.shared
        let active = ActiveDownloads.shared
        var retried: ActiveDownloads.Album?
        active.onRetryAlbum = { retried = $0 }
        let sheets = Sheets()
        adder.onChange = { job in
            active.update(job)
            TagEditorApp.albumChanged(job, over: nil)
            if sheets.byJob[job.id] == nil { sheets.byJob[job.id] = TagEditorApp.review(job.id) }
        }
        adder.onWritten = { TagEditorApp.albumWritten($0) }
        defer {
            adder.onChange = { active.update($0) }
            adder.onWritten = { _ in }
        }
        func states(_ job: AlbumJob) -> [AlbumTrack.State] { job.status.tracks?.map(\.state) ?? [] }
        func modified(_ url: URL?) -> Date? { url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } }

        // One song from its row in the tag sheet: only that song downloads again, into the same album, and the other
        // rows stay as they were, with what was typed into them.
        let into = root.appending(path: "flaky")
        let flaky = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_flaky", quiet: true, into: into, review: true)
        _ = await wait(20) { flaky.status.done }
        // The rows get their files in a task after the songs are written.
        try? await Task.sleep(for: .milliseconds(300))
        let sheet = sheets.byJob[flaky.id]
        report(states(flaky) == [.done, .failed, .failed] && row(flaky)?.failure == "2 songs failed" && sheet.map { $0.failed == 2 && $0.downloaded == 1 } == true,
               "album retry      the add ends with two failed songs: \(states(flaky).map(\.rawValue))")
        sheet?.table.set("Fast One (Edit)", cells: [TagCell(row: 0, field: .title)])
        let first = flaky.files[0]
        let firstDate = modified(first)
        let one = adder.retry(flaky.id, songs: [1])
        report(one && states(flaky) == [.done, .waiting, .failed] && !flaky.status.done && row(flaky)?.running == true && sheet?.ready == false,
               "album retry      Retry of one song: it waits again, and the others stay as they are")
        _ = await wait(20) { flaky.status.done }
        try? await Task.sleep(for: .milliseconds(300))
        let titles = await AlbumDownload.songs(in: into).map(\.title).sorted()
        report(states(flaky) == [.done, .done, .failed] && flaky.files.count == 2 && titles == ["Fast One", "Flaky Two"] && flaky.files[0] == first
            && firstDate != nil && modified(first) == firstDate,
            "album retry      the song is added to the same album, and the first song's file stays untouched: \(titles)")
        report(sheet.map { $0.table.rows[0].value(.title) == "Fast One (Edit)" && $0.table.rows[1].url != nil && $0.table.rows[2].download == .failed
                && $0.failed == 1 && $0.downloaded == 2 && $0.ready } == true,
            "album retry      the sheet keeps what was typed, gives the row its file, and the other failed row keeps its Retry")
        report(row(flaky)?.failure == "1 song failed", "album retry      the Downloads view shows \(row(flaky)?.failure ?? "no row")")

        // Every song that failed, from the Downloads view: here a song that fails for good. The sheet was closed, and
        // a retry doesn't open it again.
        TagEditorApp.forgetReview(flaky.id)
        active.retry(flaky.id)
        let running = row(flaky)?.running == true && TagEditorApp.review(flaky.id) == nil
        _ = await wait(20) { flaky.status.done }
        report(running && retried == nil && states(flaky) == [.done, .done, .failed] && row(flaky)?.failure == "1 song failed",
               "album retry      Retry in the Downloads view tries the failed song again in the same add")
        active.dismiss(flaky.id)

        // A song that failed while the album still downloads goes back in the album's queue.
        let requeue = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_requeue", into: root.appending(path: "requeue"))
        let failedEarly = await wait(20) { requeue.status.tracks?.first?.state == .failed }
        let requeued = failedEarly && !requeue.status.done && adder.retry(requeue.id, songs: [0])
        _ = await wait(20) { requeue.status.done }
        report(requeued && states(requeue) == [.done, .done] && requeue.status.error == nil && requeue.files.count == 2,
               "album retry      a song that failed while the album downloads goes back in its queue: \(states(requeue).map(\.rawValue))")

        // Delete during a retry deletes what the retry downloaded, and the song that the add wrote before stays.
        let deleting = adder.add("https://music.youtube.com/playlist?list=OLAK5uy_retrydelete", into: root.appending(path: "retrydelete"))
        _ = await wait(20) { deleting.status.done }
        let kept = deleting.files[0]
        let restarted = adder.retry(deleting.id)
        let lagging = await wait(20) { states(deleting) == [.done, .downloading] }
        active.delete(deleting.id)
        let deleteEnded = await wait(20) { deleting.status.done }
        report(restarted && lagging && deleteEnded && deleting.status.ended == .deleted && kept.map { FileManager.default.fileExists(atPath: $0.path) } == true
            && states(deleting) == [.done, .waiting] && deleting.files.count == 1,
            "album retry      Delete during a retry keeps the song added before it: \(states(deleting).map(\.rawValue))")
    }

    /// The tag sheet of each album that downloads, kept from the first change of its add, since the sheet of an add that
    /// wrote nothing is forgotten when the add ends.
    @MainActor private final class Sheets {
        var byJob: [String: TagSheetModel] = [:]
    }

    // MARK: Songs of the link hotkey

    @MainActor private static func links(_ root: URL, report: (Bool, String) -> Void) async {
        let adder = LinkAdder.shared
        let library = root.appending(path: "library")
        try? FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        adder.place = { LinkAdder.Place(root: library, kind: .folder) }
        let cache = LinkCache()
        func partsOf(_ link: String) -> [String] {
            let key = LinkDownload.key(URL(string: link)!)
            return ((try? FileManager.default.contentsOfDirectory(atPath: cache.folder.path)) ?? []).filter { $0.hasPrefix("page-\(key)") || $0.hasPrefix("link-\(key)") }
        }

        // A song that downloads, with two links that wait for it: dropping one leaves the song and the other link.
        let slow = "https://example.com/song/slowA", next = "https://example.com/song/fastB", dropped = "https://example.com/song/fastC"
        adder.add(text: slow)
        adder.add(text: next)
        adder.add(text: dropped)
        let writing = await wait(15) { !partsOf(slow).isEmpty }
        ActiveDownloads.shared.refreshLinks()
        report(writing && ActiveDownloads.shared.song != nil && ActiveDownloads.shared.queued == [next, dropped],
               "link queue       a song downloads with two links queued, as the Downloads view lists them")
        adder.drop(dropped)
        report(adder.queue == [next] && adder.downloading && !partsOf(slow).isEmpty, "link queue       dropping a queued link leaves the song that downloads")

        // The ✕ of the song: its part and the page's details go, and the next link starts.
        adder.cancelSong()
        let gone = await wait(5) { partsOf(slow).isEmpty }
        report(gone && !cache.has(URL(string: slow)!), "link cancel      a stopped song leaves no file in the cache of links: \(partsOf(slow))")
        let nextDone = await wait(20) { !adder.busy }
        let added = files(in: library)
        report(nextDone && added.count == 1 && added[0].hasSuffix(".m4a"), "link cancel      the next queued link was added after the stop: \(added)")

        // The ✕ of the queue chip: the links that wait go, and the song that downloads goes on.
        let second = "https://example.com/song/slowD"
        adder.add(text: second)
        adder.add(text: "https://example.com/song/fastE")
        _ = await wait(15) { !partsOf(second).isEmpty }
        adder.dropQueue()
        report(adder.queue.isEmpty && adder.downloading && !partsOf(second).isEmpty, "link queue       the queue's ✕ leaves the song that downloads")
        adder.cancelSong()
        _ = await wait(5) { partsOf(second).isEmpty && !adder.busy }
        report(partsOf(second).isEmpty && !adder.busy && files(in: library) == added, "link cancel      nothing more was added: \(files(in: library))")

        // A song that failed stays until its ✕, also after another song was added.
        adder.add(text: "https://example.com/song/failF")
        _ = await wait(15) { !adder.busy }
        adder.add(text: "https://example.com/song/fastG")
        _ = await wait(20) { !adder.busy }
        ActiveDownloads.shared.refreshLinks()
        report(adder.failedSongs.count == 1 && ActiveDownloads.shared.failedSongs.count == 1, "link failure     a failed song stays after the next song was added")
        adder.dismissFailure(link: "https://example.com/song/failF")
        report(adder.failedSongs.isEmpty, "link failure     its ✕ dismisses it")
    }
}

import Foundation

/// `muskey tags`: the app's side, which reads or edits the tags and answers with the text that the tool prints.
extension TagEditMac {
    private struct Printed: Encodable {
        let path: String
        let tags: TagEdit.Tags?
        let error: String?
    }

    private struct Edited: Encodable {
        struct Done: Encodable {
            let from: String
            let to: String
            let tags: TagEdit.Tags
        }

        struct Failed: Encodable {
            let path: String
            let error: String
        }

        let done: [Done]
        let failed: [Failed]
    }

    static func run(_ request: CLIRequest, _ job: CLIJob) async {
        let options = request.tags ?? CLITags()
        if options.undo {
            guard let result = await TagEdit.undo() else { return job.fail("No tag edit to undo") }
            return finish(job, result, json: options.json, undo: true)
        }
        let urls = request.inputs.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return job.fail("No songs") }

        guard options.changes || options.order else {
            var printed: [Printed] = []
            for url in urls {
                do {
                    let tags = try await TagEdit.read(url)
                    printed.append(Printed(path: url.path, tags: tags, error: nil))
                } catch {
                    printed.append(Printed(path: url.path, tags: nil, error: (error as? TagEdit.Failure)?.message ?? TagEdit.Failure.unreadable.message))
                }
            }
            return job.finish(options.json ? json(printed) : printed.map(text).joined(separator: "\n\n"))
        }

        var change = TagEdit.Change(title: options.title, artist: options.artist, albumArtist: options.albumArtist, album: options.album,
                                    track: options.track, trackCount: options.trackCount, disc: options.disc, discCount: options.discCount,
                                    year: options.year, genre: options.genre)
        if let cover = options.cover {
            if cover.isEmpty {
                change.cover = Data()
            } else {
                guard let data = FileManager.default.contents(atPath: cover), let jpeg = TagEdit.cover(from: data) else {
                    return job.fail("That image can't be read")
                }
                change.cover = jpeg
            }
        }
        var edits = urls.map { TagEdit.Edit(url: $0, change: change) }
        if options.order {
            edits = TagEdit.order(urls).map { numbered in
                var merged = change
                merged.track = numbered.change.track
                merged.trackCount = numbered.change.trackCount
                return TagEdit.Edit(url: numbered.url, change: merged)
            }
        }
        let result = await TagEdit.apply(edits, move: options.move)
        finish(job, result, json: options.json, undo: false)
    }

    private static func finish(_ job: CLIJob, _ result: TagEdit.Result, json asJSON: Bool, undo: Bool) {
        if asJSON {
            let edited = Edited(done: result.done.map { .init(from: $0.from.path, to: $0.to.path, tags: $0.after) },
                                failed: result.failed.map { .init(path: $0.url.path, error: $0.failure.message) })
            return job.finish(json(edited))
        }
        var lines: [String] = []
        for done in result.done {
            let path = (done.to.path as NSString).abbreviatingWithTildeInPath
            if done.moved {
                lines.append(undo ? "Moved back to \(path)" : "Moved to \(path)")
            } else {
                lines.append(undo ? "Tags put back in \(path)" : "Tags written to \(path)")
            }
        }
        for failed in result.failed {
            lines.append("\((failed.url.path as NSString).abbreviatingWithTildeInPath): \(failed.failure.message)")
        }
        if result.done.isEmpty, result.failed.isEmpty { lines.append("The tags were already set") }
        if result.done.isEmpty, let first = result.failed.first { return job.fail(lines.count == 1 ? first.failure.message : lines.joined(separator: "\n")) }
        job.finish(lines.joined(separator: "\n"))
    }

    /// The tags of a song, one per line, as names and values.
    private static func text(_ printed: Printed) -> String {
        var lines = [(printed.path as NSString).abbreviatingWithTildeInPath]
        guard let tags = printed.tags else { return (lines + ["  \(printed.error ?? "")"]).joined(separator: "\n") }
        func pair(_ number: Int?, _ count: Int?) -> String? {
            guard number != nil || count != nil else { return nil }
            return count.map { "\(number ?? 0)/\($0)" } ?? "\(number ?? 0)"
        }
        let rows: [(String, String?)] = [
            ("Title", tags.title), ("Artist", tags.artist), ("Album artist", tags.albumArtist), ("Album", tags.album),
            ("Track", pair(tags.track, tags.trackCount)), ("Disc", pair(tags.disc, tags.discCount)), ("Year", tags.year), ("Genre", tags.genre),
            ("Cover", tags.hasCover ? "yes" : nil), ("Link", tags.link), ("Encoder", tags.encoder),
            ("Length", tags.duration > 0 ? String(format: "%d:%02d", Int(tags.duration) / 60, Int(tags.duration) % 60) : nil),
        ]
        for (name, value) in rows {
            guard let value else { continue }
            lines.append("  \(name.padding(toLength: 13, withPad: " ", startingAt: 0))\(value)")
        }
        let refused = TagEdit.writable.contains(tags.format) ? TagEdit.Failure.protected : TagEdit.Failure.format(tags.format.uppercased())
        if let error = printed.error ?? (tags.editable ? nil : refused.message) { lines.append("  \(error)") }
        return lines.joined(separator: "\n")
    }

    private static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

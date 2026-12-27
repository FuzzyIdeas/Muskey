import Foundation

/// Rewrites the ID3 tag at the start of an MP3, frame by frame: the frames of the fields that change are replaced and
/// every other frame is copied as it is, flags and all. Tags of ID3 v2.3 and v2.4 are written; v2.2 and tags written
/// with unsynchronisation are left alone, since copying their frames as they are could break them.
enum ID3Tag {
    struct Frame {
        var id: String
        var flags: [UInt8]
        var body: [UInt8]
    }

    struct Parsed {
        /// 3 or 4.
        var major: UInt8
        var frames: [Frame]
        /// Where the audio starts.
        var end: Int
        /// The size of the tag after its header, padding included.
        var room: Int
    }

    // MARK: Reading

    /// The tag at the start of `bytes`, or nil when there is none.
    static func parse(_ bytes: [UInt8]) throws -> Parsed? {
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return nil }
        let major = bytes[3], flags = bytes[5]
        guard major == 3 || major == 4, flags & 0x80 == 0 else { throw TagEdit.Failure.oldTag }
        let size = syncsafe(bytes[6 ..< 10])
        let footer = major == 4 && flags & 0x10 != 0
        let limit = 10 + size
        guard limit + (footer ? 10 : 0) <= bytes.count else { throw TagEdit.Failure.unreadable }
        var offset = 10
        if flags & 0x40 != 0 {
            guard offset + 4 <= limit else { throw TagEdit.Failure.oldTag }
            // The extended header holds a checksum and limits, which no longer hold once frames change, so it goes.
            offset += major == 4 ? syncsafe(bytes[offset ..< offset + 4]) : bigEndian(bytes[offset ..< offset + 4]) + 4
        }
        var frames: [Frame] = []
        while offset + 10 <= limit, bytes[offset] != 0 {
            let id = bytes[offset ..< offset + 4]
            guard id.allSatisfy({ (0x41 ... 0x5A).contains($0) || (0x30 ... 0x39).contains($0) }) else { throw TagEdit.Failure.oldTag }
            let length = major == 4 ? syncsafe(bytes[offset + 4 ..< offset + 8]) : bigEndian(bytes[offset + 4 ..< offset + 8])
            guard offset + 10 + length <= limit else { throw TagEdit.Failure.oldTag }
            frames.append(Frame(id: String(decoding: id, as: UTF8.self), flags: [bytes[offset + 8], bytes[offset + 9]],
                                body: Array(bytes[offset + 10 ..< offset + 10 + length])))
            offset += 10 + length
        }
        return Parsed(major: major, frames: frames, end: limit + (footer ? 10 : 0), room: size)
    }

    /// Where the audio of an MP3 starts, after its tag.
    static func audioStart(_ handle: FileHandle) -> UInt64? {
        guard (try? handle.seek(toOffset: 0)) != nil, let header = try? handle.read(upToCount: 10) else { return nil }
        let bytes = [UInt8](header)
        guard bytes.count == 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return 0 }
        let footer = bytes[3] == 4 && bytes[5] & 0x10 != 0
        return UInt64(10 + syncsafe(bytes[6 ..< 10]) + (footer ? 10 : 0))
    }

    // MARK: Writing

    /// Writes the MP3 at `source` with the change into `target`. The tag keeps its size when the new frames fit in it,
    /// so the audio stays at the same place in the file.
    static func write(_ change: TagEdit.Change, from source: URL, to target: URL, tags: TagEdit.Tags) throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        let head = [UInt8](data.prefix(min(data.count, 64 * 1024 * 1024)))
        let parsed = try parse(head)
        let major = parsed?.major ?? 3
        var frames = parsed?.frames ?? []
        var removed: Set<String> = []
        var added: [Frame] = []
        func text(_ value: String?, _ id: String, also: [String] = []) {
            guard let value else { return }
            removed.insert(id)
            removed.formUnion(also)
            let cleaned = TagEdit.clean(value)
            guard !cleaned.isEmpty else { return }
            added.append(Frame(id: id, flags: [0, 0], body: textBody(cleaned, major: major)))
        }
        text(change.title, "TIT2", also: ["TSOT"])
        text(change.artist, "TPE1", also: ["TSOP"])
        text(change.albumArtist, "TPE2", also: ["TSO2"])
        text(change.album, "TALB", also: ["TSOA"])
        if let year = change.year {
            removed.formUnion(["TYER", "TDRC"])
            let value = TagEdit.clean(year)
            if !value.isEmpty {
                let fourDigits = value.count >= 4 && value.prefix(4).allSatisfy(\.isNumber)
                added.append(Frame(id: major == 4 ? "TDRC" : "TYER", flags: [0, 0],
                                   body: textBody(major == 4 || !fourDigits ? value : String(value.prefix(4)), major: major)))
            }
        }
        text(change.genre, "TCON")
        func pair(_ id: String, number: Int?, count: Int?, oldNumber: Int?, oldCount: Int?) {
            guard number != nil || count != nil else { return }
            removed.insert(id)
            let number = number ?? oldNumber ?? 0, count = count ?? oldCount ?? 0
            guard number > 0 || count > 0 else { return }
            added.append(Frame(id: id, flags: [0, 0], body: textBody(count > 0 ? "\(number)/\(count)" : "\(number)", major: major)))
        }
        pair("TRCK", number: change.track, count: change.trackCount, oldNumber: tags.track, oldCount: tags.trackCount)
        pair("TPOS", number: change.disc, count: change.discCount, oldNumber: tags.disc, oldCount: tags.discCount)
        if let link = change.link {
            removed.insert("WOAS")
            let value = TagEdit.clean(link)
            if !value.isEmpty { added.append(Frame(id: "WOAS", flags: [0, 0], body: Array(value.data(using: .isoLatin1, allowLossyConversion: true) ?? Data()))) }
        }
        // Single, Live or Album, in a frame of user text named like the freeform atom of an M4A.
        var dropsMark = false
        if let shelf = change.shelf {
            dropsMark = true
            if let mark = AlbumShelfMark(text: shelf) {
                added.append(Frame(id: "TXXX", flags: [0, 0], body: [0] + Array(TagEdit.shelfKey.utf8) + [0] + Array(mark.rawValue.utf8)))
            }
        }
        // The session that the song is a track of, the same way. Its id is a UUID, so Latin-1 holds it.
        var dropsSession = false
        if let session = change.session {
            dropsSession = true
            let value = TagEdit.clean(session)
            if !value.isEmpty, let latin = value.data(using: .isoLatin1) {
                added.append(Frame(id: "TXXX", flags: [0, 0], body: [0] + Array(TagEdit.sessionKey.utf8) + [0] + [UInt8](latin)))
            }
        }
        // The mark of the song whose cover its album shows, the same way.
        if change.albumCover == true {
            added.append(Frame(id: "TXXX", flags: [0, 0], body: [0] + Array(TagEdit.albumCoverKey.utf8) + [0] + Array("1".utf8)))
        }
        // The mark of Singles or Live, and the picture that the album or the shelf shows, the same way.
        for (value, key) in [(change.shelfCover.map { $0 ? "1" : "" }, TagEdit.shelfCoverKey),
                             (change.albumPicture?.base64EncodedString(), TagEdit.albumPictureKey),
                             (change.lyricsTiming, TagEdit.lyricsTimingKey),
                             (change.sound, TagEdit.soundKey)] {
            guard let value, !value.isEmpty else { continue }
            added.append(Frame(id: "TXXX", flags: [0, 0], body: [0] + Array(key.utf8) + [0] + Array(value.utf8)))
        }
        // The key and the tempo in their own frames, which DJ apps read, and ReplayGain in frames of user text, named
        // the way foobar2000 and the ReplayGain scanners write them.
        text(change.key, "TKEY")
        if let bpm = change.bpm {
            removed.insert("TBPM")
            if bpm > 0 { added.append(Frame(id: "TBPM", flags: [0, 0], body: textBody("\(bpm)", major: major))) }
        }
        var droppedNames: Set<String> = []
        for (value, name) in [(change.trackGain, TagEdit.trackGainName), (change.trackPeak, TagEdit.trackPeakName)] {
            guard let value else { continue }
            droppedNames.insert(name)
            let cleaned = TagEdit.clean(value)
            if !cleaned.isEmpty { added.append(Frame(id: "TXXX", flags: [0, 0], body: [0] + Array(name.uppercased().utf8) + [0] + Array(cleaned.utf8))) }
        }
        if let cover = change.cover {
            removed.insert("APIC")
            if !cover.isEmpty {
                let png = cover.starts(with: [0x89, 0x50, 0x4E, 0x47])
                // Latin-1, the MIME type, the front cover, no description.
                let body = [UInt8(0)] + Array((png ? "image/png" : "image/jpeg").utf8) + [0, 3, 0] + [UInt8](cover)
                added.append(Frame(id: "APIC", flags: [0, 0], body: body))
            }
        }
        frames = frames.filter { frame in
            guard !removed.contains(frame.id) else { return false }
            guard frame.id == "TXXX" else { return true }
            let name = userTextName(frame)
            return !(dropsMark && name == TagEdit.shelfKey) && !(dropsSession && name == TagEdit.sessionKey)
                && !(change.albumCover != nil && name == TagEdit.albumCoverKey)
                && !(change.shelfCover != nil && name == TagEdit.shelfCoverKey)
                && !(change.albumPicture != nil && name == TagEdit.albumPictureKey)
                && !(change.lyricsTiming != nil && name == TagEdit.lyricsTimingKey)
                && !(change.sound != nil && name == TagEdit.soundKey)
                && !droppedNames.contains(name?.lowercased() ?? "")
        } + added
        let tag = build(major: major, frames: frames, room: parsed?.room)
        var out = Data(tag)
        out.append(data[(parsed?.end ?? 0)...])
        updateVersion1(&out, change: change)
        try out.write(to: target)
    }

    /// Adds `count` bytes of padding to the tag of the MP3 at `url`.
    static func pad(_ url: URL, by count: Int) throws {
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        let parsed = try parse(bytes)
        let tag = build(major: parsed?.major ?? 3, frames: parsed?.frames ?? [], room: (parsed?.room ?? 0) + count, exact: true)
        var out = Data(tag)
        out.append(data[(parsed?.end ?? 0)...])
        try out.write(to: url)
    }

    /// The tag with these frames. It takes `room` bytes after its header when the frames fit, and 1 KiB of padding
    /// beyond them otherwise.
    static func build(major: UInt8, frames: [Frame], room: Int?, exact: Bool = false) -> [UInt8] {
        var body: [UInt8] = []
        for frame in frames {
            body += Array(frame.id.utf8)
            body += major == 4 ? syncsafeBytes(frame.body.count) : bigEndianBytes(frame.body.count)
            body += frame.flags
            body += frame.body
        }
        let size = exact ? max(room ?? 0, body.count) : (room.flatMap { $0 >= body.count ? $0 : nil } ?? body.count + 1024)
        body += [UInt8](repeating: 0, count: size - body.count)
        return [0x49, 0x44, 0x33, major, 0, 0] + syncsafeBytes(size) + body
    }

    /// The text of a frame: Latin-1 when it can be, else UTF-16 in v2.3 and UTF-8 in v2.4.
    /// The description of a TXXX frame, which names its value.
    static func userTextName(_ frame: Frame) -> String? {
        guard let encoding = frame.body.first else { return nil }
        let rest = frame.body.dropFirst()
        if encoding == 1 || encoding == 2 {
            var units: [UInt16] = []
            var i = rest.startIndex
            while i + 1 < rest.endIndex {
                let unit = encoding == 2 ? UInt16(rest[i]) << 8 | UInt16(rest[i + 1]) : UInt16(rest[i + 1]) << 8 | UInt16(rest[i])
                if unit == 0 { break }
                if unit != 0xFEFF { units.append(unit) }
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
        let name = rest.prefix { $0 != 0 }
        return encoding == 0 ? String(bytes: name, encoding: .isoLatin1) : String(decoding: name, as: UTF8.self)
    }

    static func textBody(_ text: String, major: UInt8) -> [UInt8] {
        if let latin = text.data(using: .isoLatin1) { return [0] + [UInt8](latin) }
        if major == 4 { return [3] + Array(text.utf8) }
        var body: [UInt8] = [1, 0xFF, 0xFE]
        for unit in text.utf16 { body += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
        return body
    }

    /// The old ID3 v1 tag at the end of the file, which some players still read, gets the new title, artist, album,
    /// year and track.
    static func updateVersion1(_ data: inout Data, change: TagEdit.Change) {
        guard data.count >= 128 else { return }
        let start = data.count - 128
        guard data[start] == 0x54, data[start + 1] == 0x41, data[start + 2] == 0x47 else { return }
        func put(_ value: String?, at offset: Int, length: Int) {
            guard let value else { return }
            let bytes = [UInt8]((TagEdit.clean(value).data(using: .isoLatin1, allowLossyConversion: true) ?? Data()).prefix(length))
            let field = bytes + [UInt8](repeating: 0, count: length - bytes.count)
            data.replaceSubrange(start + offset ..< start + offset + length, with: field)
        }
        put(change.title, at: 3, length: 30)
        put(change.artist, at: 33, length: 30)
        put(change.album, at: 63, length: 30)
        put(change.year.map { String($0.prefix(4)) }, at: 93, length: 4)
        if let track = change.track, data[start + 125] == 0 { data[start + 126] = UInt8(clamping: max(track, 0)) }
    }

    // MARK: Numbers

    static func syncsafe(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reduce(0) { $0 << 7 | Int($1 & 0x7F) }
    }

    static func bigEndian(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reduce(0) { $0 << 8 | Int($1) }
    }

    static func syncsafeBytes(_ value: Int) -> [UInt8] {
        [UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F), UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)]
    }

    static func bigEndianBytes(_ value: Int) -> [UInt8] {
        [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }
}

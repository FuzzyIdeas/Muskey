import Foundation

/// Completes a name from the names of the library, the way iTunes completed an artist in Get Info: the library name
/// that the typed text starts, compared without case and diacritics, so `bjo` finds `Björk`. Among several names, the
/// one with the most songs wins, then the first in alphabetical order. A typed text that already is a whole name keeps
/// that name, so `Pink` stays `Pink` while the library also has `Pink Floyd`.
///
/// The Artist and Album artist fields of the tag editors on the Mac, the iPhone and the iPad complete with it, and the
/// web remote gets the names in this order from `GET /api/artists`. It uses Foundation only, so the Mac and the iPhone
/// compile the same file.
struct LibraryCompletion: Sendable {
    struct Entry: Equatable, Sendable {
        /// The spelling that most of the name's songs use.
        let name: String
        /// The songs of the name, in every spelling of it.
        let count: Int
        /// `LibraryCompletion.key(name)`.
        let key: String
    }

    /// The names, best first: most songs, then alphabetical. Spellings that differ only in case or diacritics are one
    /// name, written the way most of its songs write it.
    let entries: [Entry]
    /// The best entry of each key, for a typed text that is a whole name.
    private let exact: [String: Int]

    init(names: [(name: String, count: Int)]) {
        var groups: [String: (spellings: [String: Int], count: Int)] = [:]
        for (raw, count) in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = Self.key(name)
            var group = groups[key] ?? ([:], 0)
            group.spellings[name, default: 0] += count
            group.count += count
            groups[key] = group
        }
        let entries = groups.map { key, group in
            let spelling = group.spellings.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key ?? key
            return Entry(name: spelling, count: group.count, key: key)
        }
        // Plain comparisons of the characters, so the order is the same in every region.
        self.entries = entries.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            if a.key != b.key { return a.key < b.key }
            return a.name < b.name
        }
        exact = Dictionary(self.entries.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The names of the library's songs, one for each song, like the artist of every song.
    init(counting names: some Sequence<String>) {
        var counts: [String: Int] = [:]
        for name in names {
            counts[name, default: 0] += 1
        }
        self.init(names: counts.map { ($0.key, $0.value) })
    }

    /// The library name that `prefix` starts, in the library's spelling, or nil when no name starts with it.
    func complete(_ prefix: String) -> String? {
        let target = Self.key(prefix)
        guard !target.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if let index = exact[target] { return entries[index].name }
        // A key can start with the typed text in the middle of one of the name's characters, as `stras` does in
        // `Straße`, whose key is `strasse`. Such a name is skipped, since the field can't select the rest of it.
        return entries.first { $0.key.hasPrefix(target) && Self.end(of: prefix, in: $0.name) != nil }?.name
    }

    /// What a field shows after an edit: its text with the rest of the library name that the text starts, and the range
    /// of that rest, which the field selects.
    ///
    /// The letters typed take the name's spelling, except a letter with a capital or an accent that the name's letter
    /// lacks, so a name of the library can be typed again with other capitals or accents: `mira v` and `Mira v` show
    /// `Mira Vale`, and `Bjö` shows `Björk` while the library has `Bjork`.
    ///
    /// Nil leaves the field as it is: after anything other than typing or pasting (Delete has to be able to take the
    /// completion away), while an input method composes, with the caret anywhere but at the end, when no name starts
    /// with the text, and when the text already is a whole name, which leaves nothing to add.
    func complete(field text: String, inserted: Bool, caretAtEnd: Bool, composing: Bool = false) -> (text: String, selection: Range<String.Index>)? {
        guard inserted, caretAtEnd, !composing, let name = complete(text), let end = Self.end(of: text, in: name), end < name.endIndex else { return nil }
        let typed = Self.spelling(of: text, as: String(name[..<end]))
        let shown = typed + String(name[end...])
        return (shown, shown.index(shown.startIndex, offsetBy: typed.count) ..< shown.endIndex)
    }

    /// The typed letters, each in the spelling of the name's letter, unless it has a capital or an accent that the
    /// name's letter lacks. Letters that don't pair up one to one, like `ss` typed for `ß`, take the name's spelling
    /// only when the whole text is typed plainly, in lower case without accents.
    static func spelling(of typed: String, as name: String) -> String {
        guard typed.count == name.count else { return typed == key(typed) ? name : typed }
        return String(zip(typed, name).map { letter, named in letter == named || key(String(letter)) == String(letter) ? named : letter })
    }

    /// The text that names are compared by: without case, diacritics and full-width forms. `Björk` is `bjork`.
    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Where the typed `prefix` ends in `name`, compared without case and diacritics, or nil when `name` doesn't start
    /// with it at the end of one of its characters.
    static func end(of prefix: String, in name: String) -> String.Index? {
        let target = key(prefix)
        guard !target.isEmpty else { return nil }
        var index = name.startIndex
        while index < name.endIndex {
            index = name.index(after: index)
            let folded = key(String(name[..<index]))
            if folded == target { return index }
            guard target.hasPrefix(folded) else { return nil }
        }
        return nil
    }
}

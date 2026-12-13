import Foundation

/// Open in for the web remote. `GET /api/links` gives the sections of an item of the page: `kind=song&id=` a song of
/// Recents or of the music folders, `kind=album&id=` and `kind=artist&id=` a result of Jump to, and `kind=now` the song
/// that plays. The names and the links come from the Mac's tags and library, never from the page.
@MainActor enum WebOpenIn {
    struct Section: Encodable, Equatable {
        let kind: LinkSubject.Kind
        /// The song's or the album's title, or the artist's name.
        let title: String
        let links: [OutLink]
    }

    struct Answer: Encodable, Equatable {
        let sections: [Section]
        /// Noiseblend is still looking for some of the pages, and asking again in a moment gives the ones it found.
        let pending: Bool
    }

    /// Nil for an item that the Mac doesn't have, or a kind that it doesn't know.
    static func answer(_ query: [String: String]) async -> Answer? {
        guard let subjects = await subjects(query) else { return nil }
        return await answer(for: subjects)
    }

    static func subjects(_ query: [String: String]) async -> [LinkSubject]? {
        let id = query["id"] ?? ""
        switch query["kind"] {
        case "now":
            return await WebRemote.shared.nowSubjects()
        case "song":
            guard !id.isEmpty, var item = await WebRemote.shared.queueItem(id) else { return nil }
            guard let file = item.file else { return OpenIn.item(item) }
            // A song of the music folders, by the tags that the library read.
            if let subjects = await WebJump.openIn(path: file.path) { return subjects }
            _ = await SourceLinkFiles.shared.read(file.path)
            if !item.read { item.apply(await QueueItem.details(file)) }
            return OpenIn.item(item)
        case "album":
            guard !id.isEmpty else { return nil }
            return await WebJump.openIn(album: id)
        case "artist":
            guard !id.isEmpty else { return nil }
            return await WebJump.openIn(artist: id)
        default:
            return nil
        }
    }

    /// The sections of the subjects, for the page. With Noiseblend integration, Noiseblend gets `wait` seconds to name the
    /// pages that it may know, and a slower answer is kept for the next ask.
    nonisolated static func answer(for subjects: [LinkSubject], wait: Double = 1.5,
                                   links: @escaping @Sendable (LinkSubject) -> [OutLink] = { OnlineLinks.shared.links(for: $0) }) async -> Answer
    {
        let asked = OpenIn.sections(subjects, links: links).filter { $0.links.contains(where: \.resolvable) }.map(\.subject)
        if !asked.isEmpty {
            await withTaskGroup(of: Void.self) { group in
                for subject in asked {
                    group.addTask { _ = await OnlineLinks.shared.id(for: subject, timeout: wait) }
                }
            }
        }
        let sections = OpenIn.sections(subjects, links: links)
        return Answer(sections: sections.map { Section(kind: $0.subject.kind, title: $0.header, links: phoneLinks($0.links)) },
                      pending: sections.contains { $0.links.contains(where: \.resolvable) })
    }

    /// The phone opens a link in a page of its own, so a Spotify search that Noiseblend may name on the click stays a
    /// search, and Noiseblend waits until its page is known.
    nonisolated static func phoneLinks(_ links: [OutLink]) -> [OutLink] {
        links.filter { !($0.kind == .noiseblend && $0.resolvable) }.map { link in
            var link = link
            link.resolvable = false
            return link
        }
    }
}

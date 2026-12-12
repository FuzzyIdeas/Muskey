import AppKit

/// The items of a menu that open a song, an album or an artist on other sites: the page that it was downloaded from,
/// YouTube, Spotify and Noiseblend, under a header that names what they open. A search shows a magnifying glass and a
/// page shows an arrow. A Spotify search becomes the page when Noiseblend names it on the click, with Online key lookup.
enum OutLinkMenu {
    static func add(_ subject: LinkSubject, header: String, to menu: NSMenu) {
        let links = OnlineLinks.shared.links(for: subject)
        guard !links.isEmpty else { return }
        menu.addItem(.sectionHeader(title: header))
        for link in links {
            let target = OutLinkTarget(link: link, subject: subject)
            let item = NSMenuItem(title: link.title, action: #selector(OutLinkTarget.open(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = target
            item.image = NSImage(systemSymbolName: SourceLinks.isSearch(link) ? "magnifyingglass" : "arrow.up.right", accessibilityDescription: nil)
            item.toolTip = help(link, subject)
            menu.addItem(item)
        }
    }

    /// `Search Spotify for Mira Vale Harbour Lights`, or `Open the album on Spotify`.
    static func help(_ link: OutLink, _ subject: LinkSubject) -> String {
        if link.kind == .source { return "Open the \(subject.kind.rawValue)'s link" }
        if SourceLinks.isSearch(link) { return "Search \(link.title) for \(SourceLinks.query(subject))" }
        return "Open the \(subject.kind.rawValue) on \(link.title)"
    }
}

/// The target of a link's item, kept alive by the item.
final class OutLinkTarget: NSObject {
    let link: OutLink
    let subject: LinkSubject

    init(link: OutLink, subject: LinkSubject) {
        self.link = link
        self.subject = subject
    }

    @objc func open(_: Any?) {
        let link = link, subject = subject
        Task {
            let address = await OnlineLinks.shared.open(link, for: subject)
            guard let url = URL(string: address) else { return }
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }
}

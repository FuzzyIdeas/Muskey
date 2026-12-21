import Foundation

/// Songs of a list that can't be played for the same reason: the site's words, and how many songs they cover.
struct UnavailableGroup: Codable, Equatable, Hashable, Sendable {
    /// The site's words, like `Video unavailable. This video has been removed by the uploader`. Nil when the site gave
    /// no reason, or when the song couldn't be asked about.
    var reason: String?
    var count: Int
}

/// The answer of `/api/linkreasons`: the groups, or why the songs couldn't be asked about.
struct UnavailableAnswer: Codable, Equatable, Sendable {
    var groups: [UnavailableGroup]?
    var error: String?
    /// `yt-dlp` when the Mac needs yt-dlp to ask, as in `/api/link`.
    var needs: String?
}

/// Why the songs of a list can't be played. A playlist's listing gives no reason for a video that was taken down or
/// made private, but reading that video alone fails with the site's reason, which yt-dlp prints after
/// `ERROR: [youtube] <id>: `. The Mac and the iPhone read them the same way.
enum UnavailableReasons {
    /// The most songs of a list that are asked about. Each one is a read of its own page, and many reads at once can
    /// make YouTube ask for a sign-in for a while, so the rest count as songs without a reason.
    static let maxLinks = 50
    /// How many songs are asked about at once.
    static let parallel = 8
    /// The seconds after which the read of one song is ended.
    static let seconds: Double = 20

    /// The arguments that make yt-dlp read one video without downloading it. It fails with the site's reason when the
    /// video can't be played. After `--`, a link can't pass options to yt-dlp.
    static func probeArguments(_ link: String) -> [String] {
        ["--ignore-config", "--no-warnings", "--no-playlist", "--skip-download", "--print", "id", "--", link]
    }

    /// The site's reason in a yt-dlp error: its first line, without yt-dlp's `ERROR:` and the `[site] <id>:` before the
    /// reason, and without the hints about yt-dlp's options that it adds after it. Nil for yt-dlp's own failures, like a
    /// network that didn't answer, and when nothing is left.
    static func reason(fromError error: String) -> String? {
        var text = error.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        text = text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("ERROR:") { text = String(text.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces) }
        if let site = text.range(of: #"^\[[^\]]+\] ([^\s:]+: )?"#, options: .regularExpression) { text.removeSubrange(site) }
        for hint in [" Use --", "; please report this issue", " (caused by ", " See  https://", " You might want to use a VPN"] {
            if let start = text.range(of: hint) { text = String(text[..<start.lowerBound]) }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        let lowered = text.lowercased()
        let ownFailures = ["unable to ", "unsupported url", "http error", "urlopen error", "timed out", "connection refused", "connection reset"]
        guard !text.isEmpty, !ownFailures.contains(where: { lowered.contains($0) }) else { return nil }
        return text
    }

    /// The groups of the reasons of each song, the largest first and the songs without a reason last. `total` counts
    /// the songs that weren't asked about with the ones without a reason.
    static func groups(_ reasons: [String?], total: Int? = nil) -> [UnavailableGroup] {
        var counts: [String: (count: Int, first: Int)] = [:]
        var missing = 0
        for (index, reason) in reasons.enumerated() {
            guard let reason else { missing += 1; continue }
            counts[reason, default: (0, index)].count += 1
        }
        let found = counts.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value.first < $1.value.first }
            .map { UnavailableGroup(reason: $0.key, count: $0.value.count) }
        return completed(found + (missing > 0 ? [UnavailableGroup(reason: nil, count: missing)] : []), total: total ?? reasons.count)
    }

    /// The groups with every song of `total` in one of them: the ones that no group counts join the songs without a
    /// reason.
    static func completed(_ groups: [UnavailableGroup], total: Int) -> [UnavailableGroup] {
        let missing = total - groups.reduce(0) { $0 + $1.count }
        guard missing > 0 else { return groups }
        var groups = groups
        if let index = groups.firstIndex(where: { $0.reason == nil }) {
            groups[index].count += missing
        } else {
            groups.append(UnavailableGroup(reason: nil, count: missing))
        }
        return groups
    }
}

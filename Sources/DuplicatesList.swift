import AppKit
import os
import SwiftUI

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Duplicates")

/// The duplicates of the music folders, as the last scan found them, for Settings > Library, the Duplicates window and
/// `muskey duplicates`. A scan runs in the background a while after launch, and again when the list is shown.
@MainActor final class DuplicatesModel: ObservableObject {
    static let shared = DuplicatesModel()

    @Published private(set) var groups: [DuplicateGroup] = []
    @Published private(set) var scanning = false
    @Published private(set) var progress: Double?
    /// When the last scan ended, nil before the first.
    @Published private(set) var scanned: Date?
    /// The copy that a person picked to keep, by the group's id, when it isn't the best one.
    @Published var picked: [String: String] = [:]
    /// Groups whose copies are being moved to the Trash.
    @Published private(set) var trashing: Set<String> = []
    /// Groups whose move was refused, with the reason, until the next scan.
    @Published private(set) var refused: [String: String] = [:]

    private var task: Task<Void, Never>?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func keep(_ group: DuplicateGroup) -> String { picked[group.id] ?? group.copies[0].path }

    /// A scan in the background, two minutes after launch, so a library that was never scanned is ready when the list
    /// opens and an add checks its songs against fingerprints that are already made.
    func scanAfterLaunch() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            guard self.scanned == nil, !(UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? []).isEmpty else { return }
            self.scan(priority: .background)
        }
    }

    /// Scans the music folders again. A scan that runs already is the one waited for.
    func scan(priority: TaskPriority = .utility) {
        guard task == nil else { return }
        scanning = true
        progress = 0
        task = Task { @MainActor in
            let index = await WebRemote.shared.folderIndex()
            let read = await WebLibrary.shared.albumTags(index)
            let songs = Self.candidates(index, read.tags)
            var found = await Task.detached(priority: priority) {
                DuplicateFinder.scan(songs, progress: { part in
                    Task { @MainActor in DuplicatesModel.shared.progress = part }
                }).groups
            }.value
            // Tags that were read while the scan ran give the titles, and the albums that pick the copy to keep.
            if read.pending > 0, !found.isEmpty {
                let fresh = Self.candidates(index, await WebLibrary.shared.albumTags(index).tags)
                found = await Task.detached(priority: priority) { [found] in DuplicateFinder.regroup(found, songs: fresh) }.value
            }
            groups = found
            picked = picked.filter { id, path in found.contains { $0.id == id && $0.copies.contains { $0.path == path } } }
            refused = [:]
            scanned = Date()
            scanning = false
            progress = nil
            task = nil
            for continuation in waiting { continuation.resume() }
            waiting = []
        }
    }

    /// Waits for the scan that runs, or runs one.
    func waitForScan(priority: TaskPriority = .utility) async {
        scan(priority: priority)
        guard task != nil else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private static func candidates(_ index: FolderIndex, _ tags: [WebLibrary.AlbumTags?]) -> [DuplicateCandidate] {
        index.songs.enumerated().map { i, song in
            let tag = i < tags.count ? tags[i] : nil
            return DuplicateCandidate(url: song.url, added: song.added, folder: folder(of: song, in: index), title: tag?.title,
                                      artist: tag?.artist, inAlbum: tag?.album != nil && (tag?.track ?? 0) > 0)
        }
    }

    /// The music folder's name and the folders inside it, like `Music/Mira Vale/Harbour Lights`.
    private static func folder(of song: FolderIndex.Song, in index: FolderIndex) -> String {
        var names: [String] = []
        var folder: Int? = song.folder
        while let current = folder {
            names.append(index.folders[current].name)
            folder = index.folders[current].parent
        }
        return names.reversed().joined(separator: "/")
    }

    /// Move N Copies to Trash: every copy but the one to keep goes to the Trash, once each is checked against the scan.
    func trash(_ group: DuplicateGroup) {
        guard !trashing.contains(group.id) else { return }
        let keep = keep(group)
        trashing.insert(group.id)
        refused[group.id] = nil
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { DuplicateFinder.trash(group, keep: keep) }.value
            trashing.remove(group.id)
            if !result.moved.isEmpty { WebRemote.shared.forgetFolderIndex() }
            let moved = Set(result.moved)
            let left = group.copies.filter { !moved.contains($0.path) }
            if let index = groups.firstIndex(where: { $0.id == group.id }) {
                if left.count > 1 {
                    groups[index] = DuplicateGroup(id: group.id, kind: group.kind, title: group.title, artist: group.artist, copies: left)
                } else {
                    groups.remove(at: index)
                    picked[group.id] = nil
                }
            }
            if let reason = result.left.first?.reason, left.count > 1 {
                refused[group.id] = reason
                log.notice("duplicates: \(result.left.count) copies of \(group.title, privacy: .public) were left: \(reason, privacy: .public)")
            }
        }
    }

    /// The list as `muskey duplicates` prints it, or as JSON.
    func listing(json: Bool) -> String {
        if json {
            struct Listing: Encodable {
                let groups: [DuplicateGroup]
                let scanned: Date?
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            return (try? encoder.encode(Listing(groups: groups, scanned: scanned))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        guard !groups.isEmpty else { return "No duplicates" }
        var lines: [String] = []
        for group in groups {
            let kind = group.kind == .sameFile ? "same file" : "same recording"
            lines.append("\(group.title)\(group.artist.map { " · \($0)" } ?? "") (\(kind))")
            for (k, copy) in group.copies.enumerated() {
                let details = [copy.format, copy.bitrate > 0 ? "\(copy.bitrate) kbps" : nil, DuplicateText.size(copy.size)].compactMap { $0 }
                lines.append("  \(k == 0 ? "keep" : "    ")  \(copy.folder)/\(copy.name)  \(details.joined(separator: "  "))")
            }
        }
        let extra = groups.reduce(0) { $0 + $1.copies.count - 1 }
        let size = groups.reduce(Int64(0)) { $0 + $1.extraSize }
        lines.append("\(DuplicateText.count(groups.count, "song")) with duplicates, \(DuplicateText.count(extra, "extra copy", "extra copies")), \(DuplicateText.size(size))")
        return lines.joined(separator: "\n")
    }

    /// `muskey duplicates`: a scan, then the list.
    func run(_ request: CLIRequest, _ job: CLIJob) async {
        job.step = "Scanning"
        job.progress = 0
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                job.progress = progress
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        await waitForScan(priority: .userInitiated)
        watch.cancel()
        job.progress = 1
        job.finish(listing(json: request.duplicates?.json == true))
    }
}

/// Numbers as the Duplicates window and the tool print them, with a decimal point whatever the region.
enum DuplicateText {
    static func size(_ bytes: Int64) -> String {
        let megabytes = Double(bytes) / 1_000_000
        if megabytes >= 1000 { return String(format: "%.1f GB", megabytes / 1000) }
        return String(format: "%.1f MB", megabytes)
    }

    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(spaced(n)) \(n == 1 ? one : many ?? one + "s")"
    }

    /// Counts of five digits and more are grouped by a narrow no-break space.
    static func spaced(_ n: Int) -> String {
        let digits = String(n)
        guard digits.count >= 5 else { return digits }
        var out = ""
        for (k, digit) in digits.enumerated() {
            if k > 0, (digits.count - k) % 3 == 0 { out.append("\u{202F}") }
            out.append(digit)
        }
        return out
    }
}

// MARK: Settings > Library

/// The row of Settings > Library that counts the songs with copies and opens the Duplicates window.
struct DuplicatesRow: View {
    @ObservedObject var model = DuplicatesModel.shared

    var body: some View {
        LabeledContent("Duplicate songs") {
            HStack(spacing: 8) {
                if model.scanning {
                    DuplicatePill(text: "Scanning \(Int(((model.progress ?? 0) * 100).rounded(.down)))%")
                } else if model.scanned != nil {
                    DuplicatePill(text: model.groups.isEmpty ? "None" : DuplicateText.count(model.groups.count, "song"))
                }
                Button("Show Duplicates") { DuplicatesWindow.show() }
                    .controlSize(.small)
            }
        }
    }
}

struct DuplicatePill: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
    }
}

// MARK: The window

/// The list of duplicates in a window of its own, opened from Settings > Library.
@MainActor enum DuplicatesWindow {
    private static var window: NSWindow?

    static func show() {
        let model = DuplicatesModel.shared
        if !model.scanning { model.scan() }
        if window == nil {
            let hosting = NSHostingController(rootView: DuplicatesView(model: model))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Duplicates"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.setContentSize(NSSize(width: 720, height: 560))
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.center()
            window.setFrameAutosaveName("Duplicates")
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { DockIcon.refresh(closing: Self.window) }
            }
            Self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct DuplicatesView: View {
    @ObservedObject var model: DuplicatesModel

    private var extraCopies: Int { model.groups.reduce(0) { $0 + $1.copies.count - 1 } }
    private var extraSize: Int64 { model.groups.reduce(0) { $0 + $1.extraSize } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !model.groups.isEmpty {
                    DuplicatePill(text: DuplicateText.count(model.groups.count, "song"))
                    DuplicatePill(text: DuplicateText.count(extraCopies, "extra copy", "extra copies"))
                    DuplicatePill(text: DuplicateText.size(extraSize))
                }
                Spacer(minLength: 0)
                if model.scanning {
                    ProgressView(value: model.progress ?? 0)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    DuplicatePill(text: "Scanning \(Int(((model.progress ?? 0) * 100).rounded(.down)))%")
                }
                Button("Scan Again") { model.scan() }
                    .disabled(model.scanning)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if model.groups.isEmpty {
                VStack {
                    Spacer()
                    if model.scanned != nil || !model.scanning {
                        Text("No duplicates")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.groups) { group in
                            DuplicateGroupView(model: model, group: group)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 320)
    }
}

private struct DuplicateGroupView: View {
    @ObservedObject var model: DuplicatesModel
    let group: DuplicateGroup

    private var others: Int { group.copies.count - 1 }

    var body: some View {
        let keep = model.keep(group)
        let refused = model.refused[group.id]
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: group.title)
                    .font(.headline)
                    .lineLimit(1)
                if let artist = group.artist {
                    Text(verbatim: artist)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DuplicatePill(text: group.kind == .sameFile ? "Same file" : "Same recording")
                Spacer(minLength: 8)
                if refused != nil {
                    Button("Scan Again") { model.scan() }
                        .controlSize(.small)
                        .disabled(model.scanning)
                }
                Button(others == 1 ? "Move 1 Copy to Trash" : "Move \(others) Copies to Trash") { model.trash(group) }
                    .controlSize(.small)
                    .tint(refused != nil ? .red : nil)
                    .disabled(model.trashing.contains(group.id) || model.scanning)
                    .help(refused ?? "")
            }
            VStack(spacing: 2) {
                ForEach(group.copies) { copy in
                    DuplicateCopyRow(copy: copy, kept: copy.path == keep) { model.picked[group.id] = copy.path }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

private struct DuplicateCopyRow: View {
    let copy: DuplicateCopy
    let kept: Bool
    let pick: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: pick) {
                Image(systemName: kept ? "inset.filled.circle" : "circle")
                    .foregroundStyle(kept ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .help("Keep this copy")
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: copy.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: copy.folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            if kept { DuplicatePill(text: "Keep") }
            DuplicatePill(text: copy.format)
            if copy.bitrate > 0 { DuplicatePill(text: "\(copy.bitrate) kbps") }
            DuplicatePill(text: DuplicateText.size(copy.size))
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([copy.url])
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show in Finder")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
    }
}

import SwiftUI

/// Settings > Synced folder: a row with `[folder ▾] on [Mac ▾]` on its right, in a card of its own under the Playback
/// card. The folder opens the folders of the Mac from its home folder, and the Mac is a menu of the paired Macs and None. Another folder or another Mac merges nothing: a sheet
/// asks which side's files to keep, with a backup of the other side first if picked, and the Replace runs once picked.
/// A stopped sync and a failed Replace show their reminders under the row. The text follows the List's font.
struct SyncedFolderRows: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @State private var sheet: SyncSheet?
    /// The folder picked in the folders sheet, which asks which side's files to keep once that sheet is gone.
    @State private var picked: SyncChoice?
    @State private var answeringSync = false
    /// The size of the folder that syncs, from the Mac, and whether the Mac couldn't give it.
    @State private var folderBytes: Int64?
    @State private var sizeFailed = false
    @State private var free: Int64?
    /// The songs of the Muskey folder on this device, for Delete, and whether a delete runs or ran.
    @State private var library: LibraryDeletion.Size?
    @State private var askingDelete = false
    @State private var deleting = false
    @State private var deleted = false

    enum SyncSheet: Identifiable {
        case folders
        case replace(SyncChoice)

        var id: String {
            switch self {
            case .folders: "folders"
            case let .replace(choice): "replace.\(choice.mac.id).\(choice.folder ?? "")"
            }
        }
    }

    struct SyncChoice: Equatable {
        var mac: MacInfo
        /// The picked folder's path on the Mac, or nil when another Mac was picked with its own folder.
        var folder: String?
        var folderName: String
    }

    var body: some View {
        let _ = state.version
        // The sheets hang from the row, not the Section, which would hand them to each of its rows. One sheet modifier
        // shows both, so the question waits until the folders are gone.
        row
            .sheet(item: $sheet, onDismiss: {
                if let picked {
                    self.picked = nil
                    sheet = .replace(picked)
                }
            }) { sheet in
                switch sheet {
                case .folders: browser
                case let .replace(choice):
                    SyncReplaceSheet(choice: choice, merge: choice.folder == nil && model.mac?.syncMac != nil ? { merge(choice) } : nil) { source, backup in
                        run(choice, from: source, backup: backup)
                    }
                        .environment(model).environment(\.covers, model)
                }
            }
            .task { await openForScreenshot() }
            .task(id: sizeKey) { await loadSize() }
            .task(id: model.library.localSongs.count) { await measureLibrary() }
        let sizesShow = model.mac?.syncMac != nil && hasFolder
        if let mac = model.mac {
            if sizesShow { sizeRows }
            replaceReminder(mac)
            if let stop = mac.syncStop { syncStopRow(stop, replacing: mac.syncReplace != nil) }
        }
        sendRows
        libraryRows(freeShows: sizesShow)
    }

    /// Send downloads to Mac, while this device syncs with no Mac and the browsed Mac has a folder to take them, and how
    /// many downloads wait for the Mac.
    @ViewBuilder private var sendRows: some View {
        if DownloadSender.mac(of: model.mac) != nil {
            let waiting = DownloadSender.shared.waiting
            Toggle("Send downloads to Mac", isOn: Bindable(model.settings).sendDownloads)
                .listRowBackground(Theme.card)
                .accessibilityIdentifier("toggle.sendDownloads")
                .onChange(of: model.settings.sendDownloads) { _, on in
                    if on { DownloadSender.shared.sendSoon(after: 0) } else { DownloadSender.shared.stop() }
                }
            if model.settings.sendDownloads, waiting > 0 {
                LabeledContent("Downloads not sent yet") { Pill(text: "\(spacedCount(waiting)) \(waiting == 1 ? "song" : "songs")") }
                    .listRowBackground(Theme.card)
                    .accessibilityIdentifier("downloads-waiting")
            }
        }
    }

    @ViewBuilder private var browser: some View {
        if let mac = model.mac?.syncMac {
            SyncFolderBrowser(mac: mac) { folder in
                // The folder that syncs already changes nothing.
                if folder.path != folder.synced || model.settings.syncedFolder == nil {
                    picked = SyncChoice(mac: mac, folder: folder.path, folderName: folder.name)
                }
            }
            .environment(model).environment(\.covers, model)
        }
    }

    /// With mocks, `--synced-open=folders` opens the folders of the Mac and `--synced-open=replace` the question for the
    /// Albums folder and `--synced-open=merge` the one for another Mac, for a screenshot without a UI test.
    private func openForScreenshot() async {
        guard SongsTestProbe.enabled, let open = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--synced-open=") })?.dropFirst(14),
              let mac = model.mac?.syncMac
        else { return }
        try? await Task.sleep(for: .milliseconds(600))
        if open == "folders" { sheet = .folders }
        if open == "merge", let other = model.mac?.macs.first(where: { $0.id != mac.id }) {
            sheet = .replace(SyncChoice(mac: other, folder: nil, folderName: "Music"))
        }
        if open == "replace" { sheet = .replace(SyncChoice(mac: mac, folder: "/Users/alex/Music/Albums", folderName: "Albums")) }
    }

    private func run(_ choice: SyncChoice, from source: SyncSource, backup: Bool) {
        Haptics.tap()
        model.mac?.replaceSync(with: choice.mac, folder: choice.folder, from: source, backup: backup)
        sheet = nil
        state.version += 1
    }

    /// Nothing is replaced: songs missing on either side are copied over. When both Macs turn out to hold one library, they
    /// stand in for each other from then on.
    private func merge(_ choice: SyncChoice) {
        Haptics.tap()
        model.mac?.setSyncMac(choice.mac)
        sheet = nil
        state.version += 1
    }

    // MARK: The row

    private var row: some View {
        // The pickers sit on the right of the label, without their folder and Mac symbols on a narrow screen, and under
        // the label where even that doesn't fit (long names).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 0)
                pickers(symbols: true).fixedSize()
            }
            HStack(spacing: 12) {
                label
                Spacer(minLength: 0)
                pickers(symbols: false).fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                label
                pickers(symbols: true)
            }
            .padding(.vertical, 4)
        }
        .frame(minHeight: 40)
        .listRowBackground(Theme.card)
    }

    private var label: some View {
        Text("Synced folder")
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fixedSize()
    }

    private func pickers(symbols: Bool) -> some View {
        let mac = model.mac
        let syncMac = mac?.syncMac
        return HStack(spacing: 8) {
            Button {
                Haptics.tap()
                sheet = .folders
            } label: {
                SyncPickerLabel(symbol: symbols ? "folder" : nil, text: folderName)
            }
            .buttonStyle(SongsPressStyle())
            .disabled(syncMac == nil)
            .accessibilityLabel("Folder")
            .accessibilityValue(folderName)
            .accessibilityIdentifier("sync-folder")
            Text("on")
                .foregroundStyle(Theme.muted.opacity(0.7))
                .accessibilityHidden(true)
            Menu {
                if let mac {
                    Picker("Mac", selection: Binding(get: { syncMac?.id ?? "" }, set: { pick($0, on: mac) })) {
                        ForEach(mac.macs) { info in
                            Label(info.name, systemImage: (mac.kind(of: info) ?? .desktop).symbol).tag(info.id)
                        }
                        Text("None").tag("")
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                SyncPickerLabel(symbol: symbols ? syncMac.flatMap { mac?.kind(of: $0) }.map(\.symbol) : nil, text: syncMac?.name ?? "None")
            }
            .disabled(mac?.macs.isEmpty ?? true)
            .accessibilityLabel("Mac")
            .accessibilityValue(syncMac?.name ?? "None")
            .accessibilityIdentifier("sync-mac")
        }
    }

    /// Another Mac with a folder asks first, unless both Macs hold the same library. A Mac without a synced folder has nothing to replace, and None stops the
    /// sync, so neither asks.
    private func pick(_ id: String, on mac: MacService) {
        Haptics.tick()
        guard id != mac.syncMac?.id else { return }
        if let info = mac.macs.first(where: { $0.id == id }) {
            if let old = mac.syncMac, mac.sharesLibrary(info, with: old) {
                // The same library on another Mac: nothing to replace.
                mac.setSyncMac(info)
            } else if let name = mac.syncFolderName(of: info), !name.isEmpty {
                sheet = .replace(SyncChoice(mac: info, folder: nil, folderName: name))
            } else {
                mac.setSyncMac(info)
            }
        } else {
            mac.setSyncMac(nil)
        }
        state.version += 1
    }

    /// Whether a folder of the Mac is picked, or waits in a Replace. With None there is nothing to measure.
    private var hasFolder: Bool {
        _ = state.version
        if model.mac?.syncReplace != nil { return true }
        return model.settings.syncedFolder?.isEmpty == false
    }

    /// The folder of a Replace that runs or waits, or else the folder of the last sync.
    private var folderName: String {
        _ = state.version
        if let mac = model.mac, let replace = mac.syncReplace {
            if let folder = replace.folder { return (folder as NSString).lastPathComponent }
            if let info = mac.syncMac, let name = mac.syncFolderName(of: info), !name.isEmpty { return name }
        }
        guard model.mac?.syncMac != nil, let folder = model.settings.syncedFolder, !folder.isEmpty else { return "None" }
        return (folder as NSString).lastPathComponent
    }

    // MARK: Size

    /// The Mac and the folder whose size shows, which a new pick or a finished Replace changes.
    private var sizeKey: String? {
        guard let mac = model.mac, let info = mac.syncMac else { return nil }
        return "\(info.id)|\(mac.syncReplace?.folder ?? "")|\(model.settings.syncedFolder ?? "")"
    }

    /// The size of the folder on the Mac and the storage free on this iPhone or iPad, while a Mac is picked for the
    /// sync. The size that showed last time shows while the Mac is asked again, and the row goes away when the Mac
    /// can't give it.
    @ViewBuilder private var sizeRows: some View {
        if !sizeFailed {
            LabeledContent("Size of the library") {
                if let folderBytes {
                    Pill(text: SyncText.size(folderBytes))
                } else {
                    Pill(text: "00.0 GB", textColor: .clear)
                        .overlay { ProgressView().controlSize(.mini) }
                        .accessibilityLabel("Measuring")
                }
            }
            .accessibilityIdentifier("synced-size")
            .listRowBackground(Theme.card)
        }
        if let free {
            LabeledContent("Free storage on this device") {
                Pill(text: SyncText.size(free))
            }
            .accessibilityIdentifier("synced-free")
            .listRowBackground(Theme.card)
        }
    }

    private func loadSize() async {
        free = SyncEstimate.freeBytes()
        guard let mac = model.mac, let info = mac.syncMac, let key = sizeKey else { return }
        folderBytes = SyncSizeMemory.bytes[key]
        sizeFailed = false
        do {
            let size = try await mac.syncSize(of: info, folder: mac.syncReplace?.folder, compare: false)
            SyncSizeMemory.bytes[key] = size.bytes
            folderBytes = size.bytes
        } catch {
            guard !Task.isCancelled else { return }
            SyncSizeMemory.bytes[key] = nil
            folderBytes = nil
            sizeFailed = true
        }
    }

    // MARK: Library on this device

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    /// The songs that this device holds, with a trash button, while it holds any. After a delete, Deleted and the storage
    /// that is free from then on.
    @ViewBuilder private func libraryRows(freeShows: Bool) -> some View {
        if let library, library.songs > 0 || library.bytes > 50_000_000 || deleting {
            // The name, the size and the trash on one line while they fit, as on a 6.1-inch iPhone with a library of
            // four-digit songs, or else the size and the trash under the name.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    Text("Library on this \(device)")
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 4)
                    librarySize(library)
                }
                LabeledContent("Library on this \(device)") { librarySize(library) }
            }
            .listRowBackground(Theme.card)
            .alert("Delete the library from this \(device)?", isPresented: $askingDelete) {
                Button(library.songs == 1 ? "Delete 1 Song" : "Delete \(spacedCount(library.songs)) Songs", role: .destructive) { deleteLibrary() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteMessage(library))
            }
            if let free, !freeShows {
                LabeledContent("Free storage on this device") { Pill(text: SyncText.size(free)) }
                    .listRowBackground(Theme.card)
            }
        } else if deleted {
            LabeledContent("Library on this \(device)") {
                SettingsStatus(text: "Deleted", color: Theme.sageText, id: "library-deleted")
            }
            .listRowBackground(Theme.card)
            if let free, !freeShows {
                LabeledContent("Free storage on this device") { Pill(text: SyncText.size(free)) }
                    .accessibilityIdentifier("library-free")
                    .listRowBackground(Theme.card)
            }
        }
    }

    /// The songs that this device holds and their size, with a trash button that asks before it deletes them, as tall
    /// as the pill so that the row fits on one line.
    private func librarySize(_ library: LibraryDeletion.Size) -> some View {
        HStack(spacing: 6) {
            Pill(text: "\(spacedCount(library.songs)) \(library.songs == 1 ? "song" : "songs") · \(SyncText.size(library.bytes))")
            if deleting {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 26, height: 26)
                    .accessibilityLabel("Deleting")
            } else {
                Button {
                    Haptics.tap()
                    askingDelete = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 26, height: 26)
                        .background(Theme.redTint, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("library-delete")
            }
        }
    }

    /// What happens to the songs: with a Mac for the sync, whether it has every song, by the songs that it lists.
    private func deleteMessage(_ size: LibraryDeletion.Size) -> String {
        var lines: [String] = []
        if let mac = model.mac?.syncMac {
            let name = "“\(mac.name)”"
            let only = onlyHere
            lines.append("The sync with \(name) stops.")
            if only == 0 {
                lines.append("The songs stay on \(name).")
            } else {
                lines.append("\(spacedCount(only)) \(only == 1 ? "song is" : "songs are") only on this \(device) and can't be brought back.")
            }
        } else {
            lines.append("The songs can't be brought back.")
        }
        if size.recordings > 0 { lines.append("Recordings stay on this \(device).") }
        return lines.joined(separator: " ")
    }

    /// The songs of this device that the Mac doesn't list, by their content or their name and size. Recordings stay,
    /// so they don't count.
    private var onlyHere: Int {
        let local = model.library.localSongs.filter { !Library.inRecordings($0) }
        // The local songs that no Mac song matches: the same match that hides a Mac song with a copy here.
        return Library.withoutCopies(local, of: model.library.macSongs).count
    }

    private func measureLibrary() async {
        let root = Library.folder, trash = LocalFolder.trash
        let size = await Task.detached(priority: .utility) { LibraryDeletion.measure(root: root, trash: trash) }.value
        if !deleting { library = size }
    }

    private func deleteLibrary() {
        guard !deleting else { return }
        Haptics.tap()
        deleting = true
        Task {
            // The song that plays from the folder stops before its file goes.
            if let song = model.player.song, case .local = song.source, !Library.inRecordings(song) { model.player.stop() }
            await model.mac?.forgetSync()
            let root = Library.folder, trash = LocalFolder.trash
            await Task.detached(priority: .userInitiated) { LibraryDeletion.delete(root: root, trash: trash) }.value
            await model.library.scanLocal()
            free = SyncEstimate.freeBytes()
            library = await Task.detached(priority: .utility) { LibraryDeletion.measure(root: root, trash: trash) }.value
            deleting = false
            deleted = true
            Haptics.success()
            state.version += 1
        }
    }

    // MARK: Reminders

    /// While a Replace runs, a Syncing status. After it failed, a red status with Retry. The Replace waits for the next
    /// sync either way, so there is nothing to put away.
    @ViewBuilder private func replaceReminder(_ mac: MacService) -> some View {
        if mac.syncReplace != nil, mac.replacing || mac.syncReplaceFailure != nil {
            HStack(spacing: 10) {
                if let failure = mac.syncReplaceFailure {
                    SettingsStatus(text: failure == .backup ? "Backup failed" : "Sync failed", color: Theme.redText, id: "replace-failed")
                    SettingsRetryButton {
                        Haptics.tap()
                        mac.retrySyncReplace()
                        state.version += 1
                    }
                    .accessibilityIdentifier("replace-retry")
                } else {
                    SettingsStatus(text: "Syncing", color: Theme.honeyText, id: "replace-running")
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 30)
            .padding(.vertical, 4)
            .listRowBackground(Theme.card)
        }
    }

    /// A sync that would delete many files stopped before doing anything: how many it would delete on each side, and
    /// the answers that run it again. After a Replace, Keep Files is left out, since keeping the files would copy them
    /// back and merge the two folders.
    private func syncStopRow(_ stop: SyncStop, replacing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsStatus(text: "Sync stopped", color: Theme.redText)
                .padding(.top, 4)
            // Plain values, as in the other rows, so that only the buttons under them are filled.
            LabeledContent("Files to delete") {
                VStack(alignment: .trailing, spacing: 2) {
                    if !stop.onIPhone.isEmpty { Text("\(spacedCount(stop.onIPhone.count)) on \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")") }
                    if !stop.onMac.isEmpty { Text("\(spacedCount(stop.onMac.count)) on \(model.mac?.syncStopMac ?? model.mac?.syncMac?.name ?? "Mac")") }
                }
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                SongsCapsuleButton(title: stop.count == 1 ? "Delete 1 File" : "Delete \(spacedCount(stop.count)) Files", tint: Theme.redTint,
                                   textColor: Theme.redText) { answerSyncStop(remove: true) }
                    .accessibilityIdentifier("sync-delete")
                if !replacing {
                    SongsCapsuleButton(title: "Keep Files") { answerSyncStop(remove: false) }
                        .accessibilityIdentifier("sync-keep")
                }
                // The sync stays stopped for these files, and the reminder shows again for other files.
                SongsCapsuleButton(title: "Not Now") {
                    Haptics.tap()
                    model.mac?.dismissSyncStop()
                    state.version += 1
                }
                .accessibilityIdentifier("sync-not-now")
                Spacer(minLength: 0)
            }
            .disabled(answeringSync)
            .padding(.bottom, 4)
        }
        .listRowBackground(Theme.card)
    }

    private func answerSyncStop(remove: Bool) {
        guard let mac = model.mac, !answeringSync else { return }
        Haptics.tap()
        answeringSync = true
        Task {
            try? await mac.answerSyncStop(remove: remove)
            answeringSync = false
            state.version += 1
        }
    }
}

/// Which side's files to keep after another folder or another Mac was picked: Merge for another Mac, four Replace choices and Cancel, under the size
/// of the Mac's folder and how long a copy of it takes. A sheet instead of a confirmation dialog, because the dialog cuts
/// each choice to one line and drops the middle of it. The two choices that replace without a backup first are red,
/// since files go to the Trash on the side they replace.
private struct SyncReplaceSheet: View {
    let choice: SyncedFolderRows.SyncChoice
    /// Merge, when another Mac was picked, or nil when only its folder changed.
    let merge: (() -> Void)?
    let run: (SyncSource, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 360

    var body: some View {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        let folder = "“\(choice.folderName)”", mac = "“\(choice.mac.name)”"
        VStack(spacing: 10) {
            Text("Sync \(folder) on \(mac)")
                .fontWeight(.semibold)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.ink)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            SyncEstimateRows(mac: choice.mac, folder: choice.folder)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.bottom, 6)
            if let merge {
                option("Merge this \(device)’s files with the contents of \(folder) on \(mac)", id: "merge", action: merge)
            }
            option("Replace \(device) files with the contents of \(folder) on \(mac)", red: true, id: "replace-iphone") { run(.mac, false) }
            option("Replace \(folder)’s contents on \(mac) with the files from this \(device)", red: true, id: "replace-mac") { run(.iPhone, false) }
            option("Backup this \(device)’s files then replace with the contents of \(folder) on \(mac)", id: "backup-replace-iphone") { run(.mac, true) }
            option("Backup \(folder)’s contents on \(mac) then replace with the files from this \(device)", id: "backup-replace-mac") { run(.iPhone, true) }
            Button {
                Haptics.tick()
                dismiss()
            } label: {
                Text("Cancel")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SongsPressStyle())
            .foregroundStyle(Theme.muted)
            .accessibilityIdentifier("replace-cancel")
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(height)])
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
    }

    private func option(_ title: String, red: Bool = false, id: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(SongsPressStyle())
        .foregroundStyle(red ? Theme.redText : Theme.honeyText)
        .accessibilityIdentifier(id)
    }
}

/// A picker's face on the Synced folder row: a muted symbol, the value in the tint, and the up and down chevron that a
/// menu picker shows.
private struct SyncPickerLabel: View {
    let symbol: String?
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(Theme.muted.opacity(0.75))
                    .accessibilityHidden(true)
            }
            Text(text)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(Theme.honeyText)
            Image(systemName: "chevron.up.chevron.down")
                .imageScale(.small)
                .foregroundStyle(Theme.honeyText.opacity(0.8))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

/// The folders of the Mac, starting at its home folder: a tap goes into a folder, the back button goes up, and Use This
/// Folder picks the folder that shows. The home folder itself can't be picked.
struct SyncFolderBrowser: View {
    let mac: MacInfo
    let pick: (MacWire.Folders) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            SyncFolderPage(mac: mac, path: nil, pick: use, close: { dismiss() })
                .navigationDestination(for: String.self) { folder in
                    SyncFolderPage(mac: mac, path: folder, pick: use, close: { dismiss() })
                }
        }
        .tint(Theme.honeyText)
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
    }

    private func use(_ folder: MacWire.Folders) {
        pick(folder)
        dismiss()
    }
}

private struct SyncFolderPage: View {
    let mac: MacInfo
    let path: String?
    let pick: (MacWire.Folders) -> Void
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @State private var listing: MacWire.Folders?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        List {
            if let listing {
                if listing.folders.isEmpty {
                    Text("No folders")
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .listRowBackground(Theme.card)
                }
                ForEach(listing.folders, id: \.path) { folder in
                    NavigationLink(value: folder.path) {
                        HStack(spacing: 10) {
                            Image(systemName: "folder")
                                .foregroundStyle(Theme.muted.opacity(0.75))
                                .accessibilityHidden(true)
                            Text(folder.name)
                                .lineLimit(1)
                                .foregroundStyle(Theme.ink)
                            Spacer(minLength: 6)
                            if folder.path == listing.synced {
                                Image(systemName: "checkmark")
                                    .imageScale(.small)
                                    .foregroundStyle(Theme.honeyText)
                                    .accessibilityLabel("Synced")
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                    .accessibilityIdentifier("mac-folder.\(folder.name)")
                }
            } else if let failure {
                HStack(spacing: 10) {
                    SettingsStatus(text: failure, color: Theme.redText)
                    SettingsRetryButton {
                        Haptics.tap()
                        attempt += 1
                    }
                    .accessibilityIdentifier("folders-retry")
                    Spacer(minLength: 0)
                }
                .listRowBackground(Theme.card)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .foregroundStyle(Theme.ink)
        .navigationTitle(listing?.name ?? path.map { ($0 as NSString).lastPathComponent } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .close, action: close)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                guard let listing else { return }
                Haptics.tap()
                pick(listing)
            } label: {
                Text("Use This Folder")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(SongsPalette.honey)
            .foregroundStyle(SongsPalette.honeyInk)
            .disabled(listing?.usable != true)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .accessibilityIdentifier("use-folder")
        }
        .task(id: attempt) { await load() }
    }

    private func load() async {
        guard let service = model.mac else { return }
        failure = nil
        do {
            listing = try await service.folders(at: path, on: mac)
        } catch {
            if let known = SongsFailure.of(error), known == .notReachable || known == .pairAgain {
                failure = known.text
            } else if error.localizedDescription.hasPrefix("No access") {
                failure = "No access"
            } else {
                failure = "Listing failed"
            }
        }
    }
}

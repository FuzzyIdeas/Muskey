import SwiftUI

/// The gear's sheet: Macs, Synced folder, Mac songs, Hidden, Song title, Album view, Models, Noiseblend integration,
/// Voice range detection, Lyrics in the car, and Help with Setup and Gestures.
struct SettingsSheet: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = false
    @State private var answeringSync = false
    /// Another Mac picked in Settings > Synced folder > Mac, while its alert asks first.
    @State private var askedSyncMac: MacInfo?
    @State private var askingSyncMac = false

    static let sizeLimits = [5, 10, 25, 50, 100]

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                macsSection
                syncedSection
                Section {
                    MacSongsPicker()
                        .listRowBackground(Theme.card)
                    // Mac songs up to this size are downloaded before they play, bigger ones play from the stream while
                    // they download. Stream directly downloads none.
                    if settings.macSongs == .download {
                        LabeledContent("Size limit") {
                            SettingsMenuPicker(title: "Size limit", selection: $settings.sizeLimitMB, value: "\(settings.sizeLimitMB) MB") {
                                ForEach(sizeChoices, id: \.self) { mb in Text("\(mb) MB").tag(mb) }
                            }
                            .accessibilityIdentifier("size-limit")
                        }
                        .listRowBackground(Theme.card)
                    }
                } header: {
                    SongsHeader("Mac songs")
                }
                hiddenSection
                Section {
                    SongTitleTiles(selection: $settings.songTitle)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .id("title")
                } header: {
                    SongsHeader("Song title")
                }
                Section {
                    AlbumViewTiles(state: state)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .id("albums")
                } header: {
                    SongsHeader("Album view")
                } footer: {
                    Text(AlbumViewTiles.line(settings.albumView))
                        .themeFont(13)
                        .foregroundStyle(Theme.muted.opacity(0.7))
                        .accessibilityIdentifier("album-view-line")
                }
                Section {
                    LabeledContent("Transitions") {
                        SettingsMenuPicker(title: "Transitions", selection: $settings.pageTurn, value: settings.pageTurn.name) {
                            ForEach(PageTurnStyle.allCases) { style in Text(style.name).tag(style) }
                        }
                        .accessibilityIdentifier("page-turn")
                    }
                    .listRowBackground(Theme.card)
                    LabeledContent("Skip buttons") {
                        SettingsMenuPicker(title: "Skip buttons", selection: $settings.skipButtons, value: settings.skipButtons.name) {
                            ForEach(SkipButtons.allCases) { pair in Text(pair.name).tag(pair) }
                        }
                        .accessibilityIdentifier("skip-buttons")
                    }
                    .listRowBackground(Theme.card)
                }
                modelsSection
                Section {
                    SettingsOnlineRow(state: state)
                        .listRowBackground(Theme.card)
                        .id("online")
                }
                voiceSection
                #if !APPSTORE
                Section {
                    Toggle("Lyrics screen", isOn: $settings.lyricsScreen)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.lyrics")
                    Toggle("Dashboard Live Activity", isOn: $settings.dashboardLiveActivity)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.live")
                } header: {
                    SongsHeader("Lyrics in the car")
                }
                #endif
                Section {
                    NavigationLink { HelpSetupPage(state: state) } label: { Text("Setup") }
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("help-setup-row")
                    NavigationLink { GesturesPage() } label: { Text("Gestures") }
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("help-gestures-row")
                        .id("help")
                } header: {
                    SongsHeader("Help")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listSectionSpacing(14)
            .themeFont(16, .medium)
            .foregroundStyle(Theme.ink)
            .tint(Theme.honeyText)
            .toggleStyle(SwitchToggleStyle(tint: SongsPalette.honey))
            .background(Theme.background)
            .task {
                // Shifts saved since the last song change count towards the range.
                model.voice.refresh()
                // With mocks, `--settings-scroll=title|voice` shows the lower sections for a screenshot.
                guard SongsTestProbe.enabled,
                      let id = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--settings-scroll=") })?.dropFirst(18)
                else { return }
                try? await Task.sleep(for: .milliseconds(300))
                // Voice range detection starts with its first song while no range is known.
                let voice = model.voice
                proxy.scrollTo(id == "voice" && voice.rangeText == nil ? voice.sampled.first?.id ?? "voice" : String(id), anchor: .top)
            }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        // A step smaller than the faces, here and on the Help pages, so more rows fit on a screen.
        .environment(\.compactText, true)
        .sheet(isPresented: $pairing) {
            PairingSheet(state: state).environment(model).testAnimationsOff()
        }
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
    }

    private var sizeChoices: [Int] {
        let current = model.settings.sizeLimitMB
        return Self.sizeLimits.contains(current) ? Self.sizeLimits : (Self.sizeLimits + [current]).sorted()
    }

    // MARK: Macs

    @ViewBuilder private var macsSection: some View {
        Section {
            if let mac = model.mac {
                let _ = state.version
                ForEach(mac.macs) { info in
                    // The List builds each row apart from the section, so every row reads `version` too. A row that
                    // read nothing observable kept its old checkmark and buttons after another Mac was picked.
                    let _ = state.version
                    let current = mac.current?.id == info.id
                    SettingsMacRow(info: info, current: current, status: mac.status(of: info),
                                   reminder: current ? state.macReminder : nil, select: { state.select(info) }) { failure in
                        failureActions(failure)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { forget(info, from: mac) } label: {
                            Label("Forget", systemImage: "trash")
                        }
                        .tint(SongsTints.remove)
                    }
                    .listRowBackground(Theme.card)
                }
            }
            Button { pairing = true } label: {
                Label("Pair a Mac", systemImage: "plus")
                    .themeFont(16, .semibold)
                    .foregroundStyle(Theme.honeyText)
                    .frame(minHeight: 40)
            }
            .buttonStyle(SongsPressStyle())
            .listRowBackground(Theme.card)
        } header: {
            SongsHeader("Macs")
        }
    }

    /// Retry while the Mac doesn't answer, Scan once it refuses the pairing key, and ✕ to put the reminder away.
    private func failureActions(_ failure: SongsFailure) -> some View {
        HStack(spacing: 8) {
            if failure == .pairAgain {
                SongsCapsuleButton(title: "Scan", tint: Theme.redTint, textColor: Theme.redText) {
                    Haptics.tap()
                    pairing = true
                }
                .accessibilityIdentifier("mac-scan")
            } else {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { state.retryMac() }
                    .accessibilityIdentifier("mac-retry")
            }
            SongsDismissButton { state.dismissMacFailure() }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }

    private func forget(_ info: MacInfo, from mac: MacService) {
        Haptics.tap()
        mac.forget(info)
        if mac.current?.id == info.id { mac.current = mac.macs.first }
        state.version += 1
    }

    // MARK: Synced folder

    private var syncedSection: some View {
        Section {
            let stop = syncStop
            if let mac = model.mac, !mac.macs.isEmpty {
                // The Mac that the folder syncs with, apart from the Mac that is browsed: another Mac merges its
                // folder with the iPhone's, so the alert asks first. None stops the sync without asking.
                LabeledContent("Mac") {
                    Picker("Mac", selection: Binding(get: { syncMacID }, set: { id in
                        Haptics.tick()
                        if let info = mac.macs.first(where: { $0.id == id }) {
                            askedSyncMac = info
                            askingSyncMac = true
                        } else {
                            mac.setSyncMac(nil)
                            state.version += 1
                        }
                    })) {
                        ForEach(mac.macs) { info in Text(info.name).tag(info.id) }
                        Text("None").tag("")
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("sync-mac")
                }
                .listRowBackground(Theme.card)
                .alert(Text("Sync with “\(askedSyncMac?.name ?? "")”?"), isPresented: $askingSyncMac, presenting: askedSyncMac) { info in
                    Button("Sync with \(info.name)", role: .destructive) {
                        model.mac?.setSyncMac(info)
                        state.version += 1
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("Songs missing on either side are copied to the other side. A song that differs between the two is kept as two copies.")
                }
            }
            LabeledContent {
                Text(syncedValue)
                    .font(Theme.font(16))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
            } label: {
                HStack(spacing: 8) {
                    Text("Folder")
                    if stop != nil { Pill(text: "Sync stopped", tint: Theme.redTint, textColor: Theme.redText) }
                }
            }
            .listRowBackground(Theme.card)
            if let stop { syncStopRow(stop) }
        } header: {
            SongsHeader("Synced folder")
        } footer: {
            Text("Chosen in the Mac's Settings > Library")
                .font(Theme.font(13))
                .foregroundStyle(Theme.muted.opacity(0.7))
        }
    }

    private var syncStop: SyncStop? {
        _ = state.version
        return model.mac?.syncStop
    }

    private var syncMacID: String {
        _ = state.version
        return model.mac?.syncMac?.id ?? ""
    }

    /// A sync that would delete many files stopped before doing anything: how many it would delete on each side, and
    /// the answers that run it again.
    private func syncStopRow(_ stop: SyncStop) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Files to delete") {
                HStack(spacing: 6) {
                    if !stop.onIPhone.isEmpty { Pill(text: "\(spacedCount(stop.onIPhone.count)) on iPhone") }
                    if !stop.onMac.isEmpty { Pill(text: "\(spacedCount(stop.onMac.count)) on \(model.mac?.syncMac?.name ?? "Mac")") }
                }
            }
            HStack(spacing: 8) {
                SongsCapsuleButton(title: stop.count == 1 ? "Delete 1 File" : "Delete \(spacedCount(stop.count)) Files", tint: Theme.redTint,
                                   textColor: Theme.redText) { answerSyncStop(remove: true) }
                    .accessibilityIdentifier("sync-delete")
                SongsCapsuleButton(title: "Keep Files") { answerSyncStop(remove: false) }
                    .accessibilityIdentifier("sync-keep")
                SongsDismissButton {
                    Haptics.tap()
                    model.mac?.dismissSyncStop()
                    state.version += 1
                }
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

    private var syncedValue: String {
        _ = state.version
        guard let folder = model.settings.syncedFolder, !folder.isEmpty else { return "None" }
        return (folder as NSString).lastPathComponent
    }

    // MARK: Hidden

    /// What the songs face and CarPlay leave out, newest first, while anything is hidden. Show, or a swipe left, puts
    /// it back.
    @ViewBuilder private var hiddenSection: some View {
        let items = Array(model.settings.hidden.reversed())
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    SettingsHiddenRow(item: item) { state.unhide(item) }
                        .listRowBackground(Theme.card)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { state.unhide(item) } label: { Label("Show", systemImage: "eye") }
                                .tint(SongsTints.keep)
                        }
                }
            } header: {
                SongsHeader("Hidden") { Pill(text: spacedCount(items.count)).accessibilityIdentifier("hidden-count") }
            }
        }
    }

    // MARK: Voice range detection

    /// The range once three songs gave one, and every song that gave one with its own range and the key it is sung in.
    private var voiceSection: some View {
        let voice = model.voice
        return Section {
            if let range = voice.rangeText {
                LabeledContent("Range") {
                    Pill(text: range)
                        .accessibilityIdentifier("voice-range")
                }
                .listRowBackground(Theme.card)
                .id("voice")
            }
            ForEach(voice.sampled) { sample in
                SettingsVoiceRow(sample: sample)
                    .listRowBackground(Theme.card)
                    .id(sample.id)
            }
            if voice.sampled.isEmpty {
                Text("Shift the key of songs you sing")
                    .themeFont(14)
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .frame(minHeight: 40)
                    .listRowBackground(Theme.card)
                    .accessibilityIdentifier("voice-empty")
                    .id("voice")
            }
        } header: {
            SongsHeader("Voice range detection")
        }
    }

    // MARK: Models

    private var modelsSection: some View {
        Section {
            ForEach(ModelKind.allCases) { kind in
                SettingsModelRow(kind: kind, state: state)
                    .listRowBackground(Theme.card)
            }
        } header: {
            SongsHeader("Models")
        }
    }
}

/// Noiseblend integration: the current Mac's setting, which the iPhone's copy follows, or only the iPhone's copy without a
/// Mac. While the Mac doesn't answer, the row is dimmed with the Mac's status pill, and a flip still asks the Mac, since
/// it may have come back. A change that fails goes back to the Mac's value, with the failure's pill, Retry and ✕.
private struct SettingsOnlineRow: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.compactText) private var compact
    /// The iPhone's copy, which the Mac link writes from each listing and from each answer of the Mac.
    @AppStorage(OnlineLinks.allowedKey) private var online = false
    /// The value that the Mac was asked for and hasn't answered yet, which the switch shows meanwhile.
    @State private var asked: Bool?
    @State private var failure: SongsFailure?
    /// The value of the change that failed, which Retry asks for again.
    @State private var failedValue: Bool?

    var body: some View {
        let _ = state.version
        let mac = model.mac?.current
        let status = mac.flatMap { model.mac?.status(of: $0) }
        let away = asked == nil && (status == .unreachable || status == .refused)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    // A little taller than the title's capitals.
                    let icon = Theme.size(16, compact: compact)
                    Image("Noiseblend")
                        .resizable()
                        .frame(width: icon, height: icon)
                        .accessibilityHidden(true)
                    Text("Noiseblend integration")
                        .themeFont(16, .semibold)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
                .opacity(away ? 0.5 : 1)
                Button { openURL(NoiseblendFeature.site) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .symbolFont(15, .medium)
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open noiseblend.com")
                .accessibilityIdentifier("online-site")
                Spacer(minLength: 6)
                Toggle("Noiseblend integration", isOn: Binding(get: { asked ?? online }, set: { change(to: $0) }))
                    .labelsHidden()
                    .disabled(asked != nil)
                    .opacity(away ? 0.5 : 1)
                    .accessibilityIdentifier("toggle.online")
            }
            .frame(minHeight: 44)
            // The pill sits under the title with Retry and ✕, which leaves the title on one line beside the switch.
            if failure != nil || away {
                HStack(spacing: 8) {
                    if let failure {
                        Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                        // A refused pairing key needs a new scan, which the Mac's row in Macs offers.
                        if failure != .pairAgain, let failedValue {
                            SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { change(to: failedValue) }
                                .accessibilityIdentifier("online-retry")
                        }
                        SongsDismissButton { self.failure = nil }
                    } else if let status {
                        SettingsMacStatusPill(status: status)
                    }
                    Spacer(minLength: 0)
                }
            }
            // Without a Mac, the iPhone asks Noiseblend only for its own lookups: keys and tempos come from a Mac.
            // A Mac that is away dims the details as much as the switch being off does, not twice as much.
            SettingsNoiseblendDetails(features: mac == nil ? NoiseblendFeature.onIPhone : NoiseblendFeature.allCases,
                                      on: (asked ?? online) && !away)
                .padding(.bottom, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("online-row")
        // The copy can be a listing old, so the Mac that answers is asked again each time the row shows.
        .task(id: mac?.id) { await model.mac?.refreshOnlineLookup() }
    }

    private func change(to on: Bool) {
        guard asked == nil else { return }
        Haptics.tick()
        failure = nil
        asked = on
        Task {
            do {
                if let mac = model.mac { try await mac.setOnlineLookup(on) } else { online = on }
                failedValue = nil
            } catch {
                failure = SongsFailure.of(error) ?? .changeFailed
                failedValue = on
            }
            asked = nil
            state.version += 1
        }
    }
}

/// What Noiseblend integration sends and what it turns on, under its switch. The chips stay while it is off, dimmed.
private struct SettingsNoiseblendDetails: View {
    let features: [NoiseblendFeature]
    let on: Bool

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                label("Data sent")
                Text(NoiseblendFeature.sent)
                    .themeFont(13)
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            GridRow {
                // The chips' text sits 4 points under their top edge.
                label("Features")
                    .padding(.top, 4)
                FlowRow(spacing: 6) {
                    ForEach(features) { feature in
                        HStack(spacing: 5) {
                            Image(systemName: feature.symbol)
                                .symbolFont(11, .medium)
                                .foregroundStyle(Theme.muted.opacity(0.8))
                            Text(feature.name)
                                .themeFont(12.5, .medium)
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.fill, in: .capsule)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(feature.help)
                    }
                }
            }
        }
        .opacity(on ? 1 : 0.5)
        .animation(.easeOut(duration: 0.15), value: on)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("noiseblend-details")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .themeFont(13)
            .foregroundStyle(Theme.muted.opacity(0.8))
    }
}

/// A menu of choices for a row, with its value in the sheet's text size: a menu-style Picker draws its value at the
/// system size whatever the font.
struct SettingsMenuPicker<Value: Hashable, Choices: View>: View {
    let title: String
    @Binding var selection: Value
    let value: String
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: choices)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(value)
                    .themeFont(16)
                Image(systemName: "chevron.up.chevron.down")
                    .symbolFont(12, .semibold)
            }
            .foregroundStyle(Theme.honeyText)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        // 44 points tall to a finger, without making the row taller than its neighbours.
        .padding(.vertical, -7)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/// A song that gave Voice range detection a sample: its title and artist, the range it is sung in and its key moved by
/// the saved shift.
private struct SettingsVoiceRow: View {
    let sample: MyVoice.Sample

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(sample.title)
                    .themeFont(16, .semibold)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if let artist = sample.artist, !artist.isEmpty {
                    Text(artist)
                        .themeFont(13)
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .layoutPriority(-1)
            Spacer(minLength: 6)
            Pill(text: MyVoice.text(of: sample.range))
                .fixedSize()
            if let key = sample.key {
                SongsKeyPill(key: key, shift: sample.shift)
                    .accessibilityLabel(key.transposed(sample.shift).longName)
            } else {
                Pill(text: sample.shift > 0 ? "+\(sample.shift)" : "−\(-sample.shift)", tint: SongsPalette.honey, textColor: SongsPalette.honeyInk)
                    .fixedSize()
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("voice-song.\(sample.title)")
    }
}

/// A hidden song, album, artist or folder: its name, what it is and where, and Show.
private struct SettingsHiddenRow: View {
    let item: HiddenItem
    let show: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .symbolFont(15, .semibold)
                .foregroundStyle(Theme.muted.opacity(0.7))
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .themeFont(16, .semibold)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(detail)
                    .themeFont(13)
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            SongsCapsuleButton(title: "Show", height: 28, action: show)
                .accessibilityLabel("Show \(item.name)")
                .accessibilityIdentifier("hidden-show.\(item.name)")
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hidden.\(item.name)")
    }

    private var detail: String {
        let kind = switch item.kind {
        case .song: "Song"
        case .album: "Album"
        case .artist: "Artist"
        case .folder: "Folder"
        }
        return [kind, item.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var icon: String {
        switch item.kind {
        case .song: "music.note"
        case .album: "square.stack"
        case .artist: "music.mic"
        case .folder: "folder"
        }
    }
}

/// A model with its size, and Download, its progress, or Remove. A model installed from an earlier hosted file shows
/// Update in place of Remove, and keeps working until the update replaces it.
private struct SettingsModelRow: View {
    let kind: ModelKind
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = state.version
        HStack(spacing: 10) {
            Text(kind.name)
                .themeFont(16, .semibold)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            // The failed Download, Retry and ✕ need the row's width on a small iPhone, so the size steps aside.
            if !state.failedModels.contains(kind) {
                Pill(text: "\(Int((Double(kind.size) / 1_000_000).rounded())) MB").fixedSize()
            }
            Spacer(minLength: 6)
            control
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model.\(kind.rawValue)")
    }

    @ViewBuilder private var control: some View {
        if let store = model.models {
            if let progress = store.downloading[kind] {
                // The fill grows from the left edge and only the pill's outline rounds it, so 1% is a sliver and not
                // a circle. The percentage is honey over the empty part and dark over the filled part.
                let label = Text("\(Int((progress * 100).rounded()))%")
                    .themeFont(14, .bold)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Theme.honeyTint
                        label.foregroundStyle(Theme.honeyText)
                        ZStack {
                            SongsPalette.honey
                            label.foregroundStyle(SongsPalette.honeyInk)
                        }
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: proxy.size.width * min(1, max(0, progress)))
                        }
                    }
                }
                .frame(width: 78, height: 30)
                .clipShape(.capsule)
                .animation(.linear(duration: 0.15), value: progress)
                .accessibilityIdentifier("model-progress.\(kind.rawValue)")
            } else if state.failedModels.contains(kind) {
                Pill(text: "Download failed", tint: Theme.redTint, textColor: Theme.redText)
                SongsCapsuleButton(title: "Retry", tint: Theme.fill, textColor: Theme.ink) { download(store) }
                SongsDismissButton { state.failedModels.remove(kind) }
            } else if store.outdated(kind) {
                SongsCapsuleButton(title: "Update", systemImage: "arrow.down", tint: Theme.honeyTint, textColor: Theme.honeyText) {
                    download(store)
                }
            } else if store.url(of: kind) != nil {
                SongsCapsuleButton(title: "Remove", tint: Theme.redTint, textColor: Theme.redText) {
                    Haptics.tap()
                    store.remove(kind)
                }
            } else {
                SongsCapsuleButton(title: "Download", systemImage: "arrow.down", tint: Theme.honeyTint, textColor: Theme.honeyText) {
                    download(store)
                }
            }
        }
    }

    private func download(_ store: ModelStore) {
        Haptics.tap()
        state.failedModels.remove(kind)
        Task {
            do {
                try await store.download(kind)
            } catch {
                state.failedModels.insert(kind)
            }
            state.version += 1
        }
    }
}

/// A paired Mac in Settings: its name, a checkmark on the current one and its status, with the reminder's buttons
/// under the current Mac while it doesn't answer or refused the pairing key.
private struct SettingsMacRow<Actions: View>: View {
    let info: MacInfo
    let current: Bool
    let status: MacStatus
    let reminder: SongsFailure?
    let select: () -> Void
    @ViewBuilder let actions: (SongsFailure) -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Text(info.name)
                        .themeFont(16, .semibold)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if current {
                        Image(systemName: "checkmark")
                            .symbolFont(13, .bold)
                            .foregroundStyle(Theme.honeyText)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 6)
                    SettingsMacStatusPill(status: status)
                }
                .frame(minHeight: 40)
            }
            .buttonStyle(SongsPressStyle())
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("settings-mac.\(info.name)")
            if let reminder { actions(reminder) }
        }
    }
}

private struct SettingsMacStatusPill: View {
    let status: MacStatus

    var body: some View {
        switch status {
        case .connected: Pill(text: "Connected", tint: Theme.sageTint, textColor: Theme.sageText)
        case .connecting: Pill(text: "Connecting", tint: Theme.honeyTint, textColor: Theme.honeyText)
        case .unreachable: Pill(text: "Not reachable", tint: Theme.redTint, textColor: Theme.redText)
        case .refused: Pill(text: "Pair again", tint: Theme.redTint, textColor: Theme.redText)
        }
    }
}

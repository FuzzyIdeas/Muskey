import SwiftUI

/// The gear's sheet: Macs with the Synced folder, Mac songs, Hidden, Song title, Album view, Songs, Models, Noiseblend integration,
/// Voice range detection, Lyrics in the car, and Help with the tour, Setup and Gestures.
struct SettingsSheet: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = false
    /// The Mac whose pairing code shows, from the QR button on its row.
    @State private var sharedMac: MacInfo?
    @State private var touring = false

    static let sizeLimits = [5, 10, 25, 50, 100]

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                // Grouped by what each part covers: the Macs and how their songs play, the folder that syncs with one,
                // how the faces look, what is asked of other apps and services, and the on-device models.
                macsSection
                Section {
                    // The picture tiles sit in the card with their names on the left, as the pickers under them.
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Album view")
                        AlbumViewTiles(state: state)
                            .padding(.horizontal, -4)
                        if let line = AlbumViewTiles.line(settings.albumView) {
                            Text(line)
                                .themeFont(13)
                                .foregroundStyle(Theme.muted.opacity(0.7))
                                .accessibilityIdentifier("album-view-line")
                        }
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Theme.card)
                    .id("albums")
                    let motion = settings.cabinetMotion ?? .standard
                    SettingsMenuPicker(title: "Vinyl cabinet motion",
                                       selection: Binding(get: { motion }, set: { settings.cabinetMotion = $0 }), value: motion.name) {
                        ForEach(CabinetMotion.allCases) { motion in Text(motion.name).tag(motion) }
                    }
                    .accessibilityIdentifier("cabinet-motion")
                    .listRowBackground(Theme.card)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Song title")
                        SongTitleTiles(selection: $settings.songTitle)
                            .padding(.horizontal, -4)
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Theme.card)
                    .id("title")
                    SettingsMenuPicker(title: "Transitions", selection: $settings.pageTurn, value: settings.pageTurn.name) {
                        ForEach(PageTurnStyle.allCases) { style in Text(style.name).tag(style) }
                    }
                    .accessibilityIdentifier("page-turn")
                    .listRowBackground(Theme.card)
                    SettingsMenuPicker(title: "Skip buttons", selection: $settings.skipButtons, value: settings.skipButtons.name) {
                        ForEach(SkipButtons.allCases) { pair in Text(pair.name).tag(pair) }
                    }
                    .accessibilityIdentifier("skip-buttons")
                    .listRowBackground(Theme.card)
                    SettingsMenuPicker(title: "CarPlay covers per line", selection: $settings.carPlayColumns,
                                       value: settings.carPlayColumns.map { "\($0)" } ?? "Automatic") {
                        Text("Automatic").tag(Int?.none)
                        ForEach(CarPlayColumns.choices, id: \.self) { count in Text("\(count)").tag(Int?.some(count)) }
                    }
                    .accessibilityIdentifier("carplay-columns")
                    .listRowBackground(Theme.card)
                } header: {
                    SongsHeader("Appearance")
                }
                hiddenSection
                Section {
                    SettingsOnlineRow(state: state)
                        .listRowBackground(Theme.card)
                        .id("online")
                    Toggle("Detect music links in pasteboard", isOn: $settings.copiedLinks)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.copied-links")
                        .id("links")
                    // Reading a copied link shows iOS's Allow Paste alert each time, unless Muskey's Paste from Other
                    // Apps is set to Allow in the Settings app.
                    if settings.copiedLinks {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        } label: {
                            HStack {
                                Text("Paste from Other Apps")
                                Spacer()
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.muted.opacity(0.6))
                            }
                        }
                        .foregroundStyle(Theme.ink)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("paste-settings")
                    }
                } header: {
                    SongsHeader("Integrations")
                }
                Section {
                    Toggle("Scratch to shuffle", isOn: $settings.scratchToShuffle)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.scratch")
                    Toggle("Fade between songs", isOn: $settings.songFade)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.fade")
                    Toggle("Fade on pause", isOn: $settings.pauseFade)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.pauseFade")
                    Toggle("Loudness normalization", isOn: $settings.loudnessNormalization)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.loudness")
                        .onChange(of: settings.loudnessNormalization) { model.player.refreshLevel() }
                    AnalyzeLibraryRow()
                        .listRowBackground(Theme.card)
                    // The Mac that the library syncs with measures its new songs.
                    if model.mac?.syncMac == nil {
                        Toggle("Analyze new songs", isOn: $settings.analyzeNewSongs)
                            .listRowBackground(Theme.card)
                            .accessibilityIdentifier("toggle.analyze-new")
                    }
                    Toggle("Save analysis in tags", isOn: $settings.saveAnalysisTags)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.analysis-tags")
                } header: {
                    SongsHeader("Songs")
                }
                #if !APPSTORE
                Section {
                    SettingsLanguageRows()
                } header: {
                    SongsHeader("Language model")
                }
                .id("language")
                #endif
                modelsSection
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
                    Button("Tour") { touring = true }
                        .foregroundStyle(Theme.ink)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("help-tour-row")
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
                // With mocks, `--pair-link=URL` opens the pairing sheet, which pairs that link, for a screenshot of its
                // question about the Synced folder.
                if SongsTestProbe.enabled, ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--pair-link=") }) {
                    try? await Task.sleep(for: .milliseconds(400))
                    pairing = true
                }
                // With mocks, `--settings-scroll=title|albums|voice|links` shows the lower sections for a screenshot.
                guard SongsTestProbe.enabled,
                      let id = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--settings-scroll=") })?.dropFirst(18)
                else { return }
                try? await Task.sleep(for: .milliseconds(300))
                // Voice range detection starts with its first song while no range is known.
                let voice = model.voice
                proxy.scrollTo(id == "voice" && voice.rangeText == nil ? voice.sampled.first?.id ?? "voice" : String(id), anchor: .top)
            }
            .task(id: model.mac?.current?.id) {
                // The current Mac's Apple TVs, asked again every 10 seconds while Settings shows, which also brings the
                // PIN field of a pairing started on another device. The Mac looks for TVs for 2 seconds on each ask.
                while !Task.isCancelled {
                    await model.tvOutput.refresh(model.macLink)
                    try? await Task.sleep(for: .seconds(10))
                }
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
        // The dot on the gear leads here, where the Mac's row shows Not reachable with Retry for as long as it lasts, so
        // the dot goes away once Settings was opened. A refused key keeps it until the Mac is paired again.
        .onAppear { if state.macReminder == .notReachable { state.dismissMacFailure() } }
        .sheet(isPresented: $pairing) {
            PairingSheet(state: state).environment(model).environment(\.covers, model).testAnimationsOff()
        }
        .sheet(item: $sharedMac) { info in
            PairingCodeSheet(mac: info).environment(model).environment(\.covers, model)
        }
        // From the sheet itself, since the songs face can't show a cover while the sheet is up.
        .fullScreenCover(isPresented: $touring) {
            TourScreen(state: state).environment(model).environment(\.covers, model).environment(\.compactText, false).testAnimationsOff()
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
                    // A key that the Mac refused for a song shows as Pair again before the Mac's next answer says so.
                    let status = current && state.macReminder == .pairAgain ? .refused : mac.status(of: info)
                    SettingsMacRow(info: info, kind: mac.kind(of: info), current: current, status: status, syncs: holdsSyncedFolder(info, on: mac),
                                   syncing: mac.syncing, retry: { retry(info, on: mac) }, scan: { Haptics.tap(); pairing = true },
                                   share: { Haptics.tap(); sharedMac = info },
                                   synced: { state.version += 1 }, select: { state.select(info) })
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { forget(info, from: mac) } label: {
                            Label("Forget", systemImage: "trash")
                        }
                        .tint(SongsTints.remove)
                    }
                    .listRowBackground(Theme.card)
                    // The Apple TVs belong to the Mac that pairs them, so they are listed under its row, and only
                    // under the current Mac, which the iPhone asks for them.
                    if current {
                        ForEach(tvRows) { tv in
                            TVPairRow(tv: tv)
                                .listRowBackground(Theme.card)
                        }
                    }
                }
            }
            Button { pairing = true } label: {
                let another = model.mac?.macs.isEmpty == false
                // The plus and the title line up with the symbols and the names of the Macs above.
                HStack(spacing: 10) {
                    Image(systemName: "plus")
                        .frame(width: SettingsMacSymbol.side)
                    Text(another ? "Pair another Mac" : "Pair a Mac")
                }
                .themeFont(16, .semibold)
                .foregroundStyle(Theme.honeyText)
                .frame(minHeight: 40)
            }
            .accessibilityIdentifier("settings-pair")
            .buttonStyle(SongsPressStyle())
            .listRowBackground(Theme.card)
        } header: {
            SongsHeader("Macs")
        }
        // The settings for the Macs go in a card of their own right under the Macs, so the pair button ends the list of
        // Macs instead of running into Playback.
        Section {
            MacSongsPicker()
                .listRowBackground(Theme.card)
            // The limit is checked for each song: songs up to it are downloaded before they play, bigger ones play
            // from the stream while they download. Stream directly downloads none.
            if model.settings.macSongs == .download {
                SettingsMenuPicker(title: "Stream if larger than", selection: Bindable(model.settings).sizeLimitMB, value: "\(model.settings.sizeLimitMB) MB") {
                    ForEach(sizeChoices, id: \.self) { mb in Text("\(mb) MB").tag(mb) }
                }
                .accessibilityIdentifier("size-limit")
                .listRowBackground(Theme.card)
            }
        }
        .listSectionSpacing(8)
        // The synced folder gets a card of its own under Playback, without a header, like Playback under the Macs.
        Section {
            SyncedFolderRows(state: state)
        }
        .listSectionSpacing(8)
    }

    /// The current Mac's Apple TVs, sorted by name as in the Mac's Settings.
    private var tvRows: [TVOutput.TV] {
        model.tvOutput.all.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Retry while the Mac doesn't answer, Scan once it refuses the pairing key, and ✕ to put the reminder away.
    /// The browsed Mac is asked again with its songs, and another Mac only for its answer.
    private func retry(_ info: MacInfo, on mac: MacService) {
        if mac.current?.id == info.id { return state.retryMac() }
        Haptics.tap()
        Task {
            _ = await mac.check(info)
            state.version += 1
        }
    }

    /// The Mac that the folder syncs with, once a folder is known on either side.
    private func holdsSyncedFolder(_ info: MacInfo, on mac: MacService) -> Bool {
        guard mac.syncMac?.id == info.id else { return false }
        return mac.syncFolderName(of: info)?.isEmpty == false || model.settings.syncedFolder?.isEmpty == false
    }

    private func forget(_ info: MacInfo, from mac: MacService) {
        Haptics.tap()
        mac.forget(info)
        if mac.current?.id == info.id { mac.current = mac.macs.first }
        state.version += 1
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
    /// The minus at the start of a row, or a swipe left, deletes the song from the list.
    @ViewBuilder private var voiceSection: some View {
        let voice = model.voice
        // Nothing to show before a song was sung along with.
        if !voice.sampled.isEmpty {
            voiceRows(voice)
        }
    }

    private func voiceRows(_ voice: MyVoice) -> some View {
        Section {
            if let range = voice.rangeText {
                LabeledContent("Range") {
                    Pill(text: range)
                        .accessibilityIdentifier("voice-range")
                }
                .listRowBackground(Theme.card)
                .id("voice")
            }
            ForEach(voice.sampled) { sample in
                SettingsVoiceRow(sample: sample) { remove(sample) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { remove(sample) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .tint(SongsTints.remove)
                    }
                    .listRowBackground(Theme.card)
                    .id(sample.id)
            }
        } header: {
            SongsHeader("Voice range detection")
        }
    }

    /// Deleted at once, as the Hidden rows' Show and the models' Remove act: the row and, below three songs, the Range
    /// row go away.
    private func remove(_ sample: MyVoice.Sample) {
        Haptics.tap()
        withAnimation(.easeOut(duration: 0.2)) { model.voice.remove(sample) }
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
            // The status sits under the title with Retry, which leaves the title on one line beside the switch.
            if failure != nil || away {
                HStack(spacing: 10) {
                    if let failure {
                        SettingsStatus(text: failure.text, color: Theme.redText)
                        // A refused pairing key needs a new scan, which the Mac's row in Macs offers.
                        if failure != .pairAgain, let failedValue {
                            SettingsRetryButton { change(to: failedValue) }
                                .accessibilityIdentifier("online-retry")
                        }
                    } else if let status {
                        SettingsMacStatus(status: status)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 30)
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

/// A row whose whole width opens a menu of choices: its title on the left, and its value in the sheet's text size on
/// the right. A menu-style Picker draws its value at the system size whatever the font, and a menu that covers only the
/// value misses a tap on the title.
struct SettingsMenuPicker<Value: Hashable, Choices: View>: View {
    let title: String
    @Binding var selection: Value
    let value: String
    /// What the setting applies to, under the title, where the title alone leaves it unclear.
    var subtitle: String?
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: choices)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(title)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 12)
                    Text(value)
                        .themeFont(16)
                        .foregroundStyle(Theme.honeyText)
                    Image(systemName: "chevron.up.chevron.down")
                        .symbolFont(12, .semibold)
                        .foregroundStyle(Theme.honeyText)
                }
                if let subtitle {
                    Text(subtitle)
                        .themeFont(13)
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityHint(subtitle ?? "")
    }
}

/// A song that gave Voice range detection a sample: a minus that deletes it, its title and artist, the range it is sung
/// in and its key moved by the saved shift.
private struct SettingsVoiceRow: View {
    let sample: MyVoice.Sample
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            // Outside the row's combined element, so VoiceOver and UI tests find it, and with a plain style, so a tap
            // elsewhere on the row doesn't press it.
            Button(action: delete) {
                Image(systemName: "minus.circle.fill")
                    .symbolFont(20, .semibold)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Theme.redText, Theme.redTint)
                    .frame(width: 28, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete \(sample.title)")
            .accessibilityIdentifier("voice-delete.\(sample.title)")
            details
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("voice-song.\(sample.title)")
                .accessibilityAction(named: "Delete", delete)
        }
        .frame(minHeight: 44)
    }

    private var details: some View {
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
            // The size goes under the name, which is too long to share a row with it and Download on a small iPhone.
            VStack(alignment: .leading, spacing: 5) {
                Text(kind.name)
                    .themeFont(16, .semibold)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Pill(text: "\(kind.megabytes) MB").fixedSize()
            }
            .padding(.vertical, 4)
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
                SettingsStatus(text: "Download failed", color: Theme.redText)
                SettingsRetryButton { download(store) }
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

/// The symbol before the name of a Mac or an Apple TV in Settings, on a tinted tile for the Mac whose songs are listed.
struct SettingsMacSymbol: View {
    static let side: CGFloat = 30
    let name: String
    var selected = false

    var body: some View {
        Image(systemName: name)
            .symbolFont(15, .medium)
            .foregroundStyle(selected ? Theme.honeyText : Theme.muted.opacity(0.8))
            .frame(width: Self.side, height: Self.side)
            .background(selected ? Theme.honeyTint : .clear, in: .rect(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A paired Mac in Settings: its symbol, on a tile for the current one, its name, its status as coloured text and, at the end, the
/// one button that acts on it: Retry for a Mac that doesn't answer, Scan for a refused key, and Sync on the Mac that
/// holds the synced folder.
private struct SettingsMacRow: View {
    let info: MacInfo
    /// What kind of Mac it is, for the symbol before its name, as an Apple TV's row has its own. Older Macs don't say.
    var kind: MacKind?
    let current: Bool
    let status: MacStatus
    /// Whether this Mac holds the synced folder, which puts a Sync button at the end of its row.
    var syncs = false
    /// A sync runs, from this button or on its own.
    var syncing = false
    let retry: () -> Void
    let scan: () -> Void
    /// Shows the Mac's pairing code, for another iPhone or iPad to scan.
    var share: () -> Void = {}
    var synced: () -> Void = {}
    let select: () -> Void
    @Environment(AppModel.self) private var model
    @State private var syncFailed = false

    /// Pause on the songs face's pill holds the syncs of the Mac that holds the synced folder, until Resume here or there.
    private var paused: Bool { syncs && SyncActivity.shared.paused != nil }

    /// The name, the status and the buttons on one line while they fit, or else the status under the name, so the
    /// name is cut short only when even that doesn't fit.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(stacked: false)
            row(stacked: true)
        }
        .animation(.snappy(duration: 0.25), value: syncFailed)
    }

    private func row(stacked: Bool) -> some View {
        HStack(spacing: 10) {
            Button(action: select) {
                HStack(spacing: 10) {
                    SettingsMacSymbol(name: (kind ?? .desktop).symbol, selected: current)
                    if stacked {
                        VStack(alignment: .leading, spacing: 3) {
                            name
                            statusText
                        }
                        Spacer(minLength: 6)
                    } else {
                        name
                        Spacer(minLength: 0)
                        statusText
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(SongsPressStyle())
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("settings-mac.\(info.name)")
            // A refused key has no code worth sharing: the Mac changed it.
            if status != .refused {
                Button(action: share) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink.opacity(0.8))
                        .frame(width: 30, height: 30)
                        .background(Theme.fill, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pairing code")
                .accessibilityIdentifier("settings-mac-code")
            }
            action
        }
    }

    private var name: some View {
        Text(info.name)
            .themeFont(16, .semibold)
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
    }

    /// The status keeps its width and the name is cut short instead.
    @ViewBuilder private var statusText: some View {
        if syncFailed, status == .connected {
            SettingsStatus(text: "Sync failed", color: Theme.redText, id: "settings-mac-sync-failed")
        } else if paused, status == .connected {
            SettingsStatus(text: "Sync paused", id: "settings-mac-sync-paused")
        } else {
            SettingsMacStatus(status: status)
        }
    }

    @ViewBuilder private var action: some View {
        switch status {
        case .refused:
            SongsCapsuleButton(title: "Scan", systemImage: "qrcode.viewfinder", action: scan)
                .accessibilityLabel("Scan")
                .accessibilityIdentifier("mac-scan")
        case .unreachable:
            SettingsRetryButton(action: retry)
                .accessibilityIdentifier("mac-retry")
        case .connected, .connecting:
            if syncs {
                if syncFailed, !syncing {
                    SettingsRetryButton(action: sync)
                        .accessibilityIdentifier("settings-mac-sync-retry")
                } else if paused, !syncing {
                    SongsCapsuleButton(title: "Resume", systemImage: "play.fill", tint: Theme.honeyTint, textColor: Theme.honeyText, action: sync)
                        .accessibilityIdentifier("settings-mac-sync-resume")
                } else {
                    syncButton
                }
            }
        }
    }

    /// The title stays the same while a sync runs, so the row keeps its width, and the turning symbol shows the sync.
    private var syncButton: some View {
        Button(action: sync) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .bold))
                    .symbolEffect(.rotate, options: .repeat(.continuous), isActive: syncing)
                Text("Sync").themeFont(14, .bold)
            }
            .fixedSize()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Theme.fill, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sync")
        .accessibilityValue(syncing ? "Syncing" : "")
        .accessibilityIdentifier("settings-mac-sync")
    }

    /// A press during a sync that runs on its own waits for that sync. A Mac without a synced folder clears the
    /// folder's name, and a sync that stopped before removing many files shows its reminder under Synced folder, so
    /// neither counts as a failure here. A sync that works puts the failure away.
    private func sync() {
        guard let mac = model.mac, !syncing else { return }
        Haptics.tap()
        Task {
            do {
                try await mac.sync(manual: true)
                syncFailed = false
            } catch MacLink.Failure.noSyncedFolder {
                syncFailed = false
            } catch SyncFailure.stopped {
                syncFailed = false
            } catch is CancellationError {
                // Stopped from the songs face's pill.
                syncFailed = false
            } catch let error as URLError where error.code == .cancelled {
                syncFailed = false
            } catch {
                syncFailed = true
            }
            synced()
        }
    }
}

#if !APPSTORE
    /// The language model that cleans up titles and artists in the tag editor and names downloaded videos on this
    /// iPhone: the provider, the server of an OpenAI-compatible one, the key, and the model, picked from the ones that
    /// the server lists. The server is asked for its models when Settings shows and when the key or the server changes,
    /// and a failure shows under the Model row with Retry.
    private struct SettingsLanguageRows: View {
        private let settings = LanguageSettings.shared

        var body: some View {
            @Bindable var settings = settings
            SettingsMenuPicker(title: "Provider", selection: Binding(get: { settings.provider }, set: { settings.setProvider($0) }),
                               value: settings.provider.name) {
                ForEach(LanguageEndpoint.Provider.allCases) { Text($0.name).tag($0) }
            }
            .accessibilityIdentifier("language-provider")
            .listRowBackground(Theme.card)
            if settings.provider == .openAI {
                SettingsTextRow(title: "Server URL", text: $settings.server, prompt: "https://api.openai.com/v1")
                    .keyboardType(.URL)
                    .accessibilityIdentifier("language-server")
                    .listRowBackground(Theme.card)
            }
            SettingsTextRow(title: "API key", text: $settings.key, prompt: settings.provider.needsKey ? "Required" : "Optional", secure: true)
                .accessibilityIdentifier("language-key")
                .listRowBackground(Theme.card)
            VStack(alignment: .leading, spacing: 8) {
                SettingsMenuPicker(title: "Model", selection: $settings.model, value: settings.model.isEmpty ? "None" : settings.model) {
                    if settings.choices.isEmpty { Text("None").tag("") }
                    ForEach(settings.choices, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .disabled(settings.choices.isEmpty)
                .accessibilityIdentifier("language-model")
                .frame(minHeight: 44)
                switch settings.status {
                case .idle: EmptyView()
                case .checking: SettingsStatus(text: "Checking", color: Theme.muted, id: "language-status")
                case .connected: SettingsStatus(text: "Connected", color: Theme.sageText, id: "language-status")
                case let .failed(failure):
                    HStack(spacing: 10) {
                        SettingsStatus(text: failure.text, color: Theme.redText, id: "language-status")
                        SettingsRetryButton { settings.check() }
                            .accessibilityIdentifier("language-retry")
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 30)
                }
                if settings.provider == .gemini {
                    Toggle("Blend matching", isOn: $settings.matchesBlends)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("language-blends")
                }
                SettingsLanguageDetails()
                    .padding(.bottom, 8)
            }
            .listRowBackground(Theme.card)
            .onAppear { settings.appear() }
        }
    }

    /// A title on the left and a text field on the right, in the colour of the values.
    private struct SettingsTextRow: View {
        let title: String
        @Binding var text: String
        let prompt: String
        var secure = false

        var body: some View {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .layoutPriority(1)
                Group {
                    if secure {
                        SecureField(title, text: $text, prompt: Text(prompt).foregroundStyle(Theme.muted.opacity(0.6)))
                    } else {
                        TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(Theme.muted.opacity(0.6)))
                    }
                }
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .themeFont(16)
                .foregroundStyle(Theme.honeyText)
            }
            .frame(minHeight: 44)
        }
    }

    /// What the language model receives and what it does, under its Model row, as Noiseblend integration shows them.
    private struct SettingsLanguageDetails: View {
        var body: some View {
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    label("Data sent")
                    Text(LanguageFeature.sent(LanguageSettings.shared.provider, matchesBlends: LanguageSettings.shared.matchesBlends))
                        .themeFont(13)
                        .foregroundStyle(Theme.ink.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                GridRow {
                    // The chips' text sits 4 points under their top edge.
                    label("Features")
                        .padding(.top, 4)
                    FlowRow(spacing: 6) {
                        ForEach(LanguageFeature.all(LanguageSettings.shared.provider, matchesBlends: LanguageSettings.shared.matchesBlends)) { feature in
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
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("language-details")
        }

        private func label(_ text: String) -> some View {
            Text(text)
                .themeFont(13)
                .foregroundStyle(Theme.muted.opacity(0.8))
        }
    }
#endif

/// A state in Settings: a dot and the state's name in its colour, with no background, so that it never reads as a
/// button. Buttons are filled capsules.
struct SettingsStatus: View {
    let text: String
    var color: Color = Theme.muted
    var id: String?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text)
                .themeFont(14, .semibold)
                .foregroundStyle(color)
                .lineLimit(1)
                .accessibilityIdentifier(id ?? text)
        }
        .fixedSize()
    }
}

/// Retry after something failed, in the red of the failure.
struct SettingsRetryButton: View {
    let action: () -> Void

    var body: some View {
        SongsCapsuleButton(title: "Retry", systemImage: "arrow.clockwise", tint: Theme.redTint, textColor: Theme.redText, action: action)
            .accessibilityLabel("Retry")
    }
}

private struct SettingsMacStatus: View {
    let status: MacStatus

    var body: some View {
        switch status {
        case .connected: SettingsStatus(text: "Connected", color: Theme.sageText)
        case .connecting: SettingsStatus(text: "Connecting", color: Theme.honeyText)
        case .unreachable: SettingsStatus(text: "Not reachable", color: Theme.redText)
        case .refused: SettingsStatus(text: "Pair again", color: Theme.redText)
        }
    }
}

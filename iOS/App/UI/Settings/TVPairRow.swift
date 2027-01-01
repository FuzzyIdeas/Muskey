import SwiftUI

/// An Apple TV that the current Mac sees, with the words of the Mac's Settings > Remote > Apple TV: Pair, the PIN
/// field while the TV shows its PIN, and Unpair on a paired TV. The Mac does the pairing, so a Mac without a screen is
/// paired with a TV from here. Settings lists it under the Mac's row, and the Output menu's pairing sheet shows it
/// for a TV that isn't paired.
struct TVPairRow: View {
    let tv: TVOutput.TV
    /// Called once the TV is paired, which the Output menu's sheet takes to close and play the song on the TV.
    var onPaired: () -> Void = {}
    @Environment(AppModel.self) private var model
    @State private var pin = ""
    @State private var unpairing = false
    @FocusState private var pinFocused: Bool

    private var output: TVOutput { model.tvOutput }
    private var pairing: TVOutput.Pairing? { output.pairing?.tv == tv.id ? output.pairing : nil }

    /// Why the pairing or the Unpair failed, in the Mac's words.
    private var reason: String? {
        if let pairing, pairing.phase == .failed { return pairing.error }
        if let notice = output.notice, notice.tv == tv.id { return notice.text }
        return pairing == nil ? tv.speakerError : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                SettingsMacSymbol(name: "appletv")
                Text(tv.name)
                    .themeFont(16, .semibold)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                status
                action
            }
            .frame(minHeight: 44)
            if pairing?.phase == .pin { pinRow }
            if tv.paired, pairing == nil, !speakers.isEmpty { speakerMenu }
            if let reason, !reason.isEmpty {
                Text(reason)
                    .themeFont(13)
                    .foregroundStyle(Theme.redText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                    .accessibilityIdentifier("tv-reason")
            }
        }
        .animation(.snappy(duration: 0.25), value: pairing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv-row.\(tv.name)")
        // The keyboard comes up when the TV starts showing its PIN, and not when Settings opens on a PIN that another
        // device asked for.
        .onChange(of: pairing?.phase) { _, phase in
            if phase == .pin {
                pin = ""
                pinFocused = true
            }
        }
    }

    /// A state is a dot and its name, as on the Mac rows, and a spinner while the Mac works.
    @ViewBuilder private var status: some View {
        switch pairing?.phase {
        case .connecting: progress("Connecting")
        case .finishing: progress("Pairing")
        case .failed: SettingsStatus(text: String(localized: "Pairing failed"), color: Theme.redText, id: "tv-failed")
        case .pin: EmptyView()
        case nil:
            if tv.paired {
                if tv.found {
                    SettingsStatus(text: String(localized: "Paired"), color: Theme.sageText, id: "tv-paired")
                } else {
                    SettingsStatus(text: String(localized: "Not found"), id: "tv-not-found")
                }
            }
        }
    }

    @ViewBuilder private var action: some View {
        switch pairing?.phase {
        case .pin:
            SongsCapsuleButton(title: String(localized: "Cancel")) {
                Haptics.tap()
                pinFocused = false
                output.cancelPairing()
            }
            .accessibilityIdentifier("tv-cancel")
        case .failed:
            SettingsRetryButton(action: startPairing)
                .accessibilityIdentifier("tv-retry")
        case .connecting, .finishing:
            EmptyView()
        case nil:
            if tv.paired {
                SongsCapsuleButton(title: String(localized: "Unpair")) {
                    Haptics.tap()
                    unpairing = true
                    Task {
                        await output.unpair(tv)
                        unpairing = false
                    }
                }
                .disabled(unpairing)
                .accessibilityIdentifier("tv-unpair")
            } else if tv.found {
                SongsCapsuleButton(title: String(localized: "Pair"), tint: Theme.honeyTint, textColor: Theme.honeyText, action: startPairing)
                    .accessibilityIdentifier("tv-pair")
            }
        }
    }

    /// The field for the PIN on the TV's screen, with Pair. The digits are typed on a number pad, which has no return
    /// key, so Pair sends them.
    private var pinRow: some View {
        HStack(spacing: 10) {
            TextField("PIN", text: $pin, prompt: Text("PIN"))
                .keyboardType(.numberPad)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: 96, height: 38)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .focused($pinFocused)
                .onChange(of: pin) {
                    let digits = String(pin.filter(\.isNumber).prefix(4))
                    if digits != pin { pin = digits }
                }
                .accessibilityIdentifier("tv-pin")
            Text("PIN shown on the TV")
                .themeFont(15)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            SongsCapsuleButton(title: String(localized: "Pair"), tint: Theme.honeyTint, textColor: Theme.honeyText, height: 38, textSize: 16, action: submit)
                .disabled(pin.count != 4)
                .accessibilityIdentifier("tv-pin-pair")
        }
        .padding(.bottom, 10)
    }

    /// The speakers that the Mac sees, and the picked one also while it is away.
    private var speakers: [TVOutput.Speaker] {
        guard let picked = tv.speaker, !output.speakers.contains(where: { $0.id == picked.id }) else { return output.speakers }
        return [picked] + output.speakers
    }

    /// The speaker that the TV plays Muskey's music on. Films and calls keep the one that is set on the TV.
    private var speakerMenu: some View {
        let selection = Binding(get: { tv.speaker?.id ?? "" }, set: { id in
            Haptics.tap()
            Task { await output.choose(speakers.first { $0.id == id }, for: tv) }
        })
        return Menu {
            Picker("Speaker for music", selection: selection) {
                Text("Set on the TV").tag("")
                ForEach(speakers) { Text(verbatim: $0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 10) {
                SettingsMacSymbol(name: "hifispeaker")
                Text("Speaker for music")
                    .themeFont(16)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    Text(tv.speaker?.name ?? String(localized: "Set on the TV"))
                        .themeFont(16)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .symbolFont(12, .semibold)
                }
                .foregroundStyle(Theme.honeyText)
            }
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Speaker for music")
        .accessibilityValue(tv.speaker?.name ?? String(localized: "Set on the TV"))
        .accessibilityIdentifier("tv-speaker")
        .padding(.bottom, 4)
    }

    private func progress(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
                .themeFont(14, .semibold)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .fixedSize()
    }

    private func startPairing() {
        Haptics.tap()
        pin = ""
        Task { await output.startPairing(tv) }
    }

    private func submit() {
        guard pin.count == 4 else { return }
        Haptics.tap()
        pinFocused = false
        let typed = pin
        Task {
            if await output.submitPIN(typed, for: tv) { onPaired() }
        }
    }
}

/// The sheet that a TV which isn't paired opens from the Output menu: its row from Settings, which pairs it through the
/// Mac. Once the TV is paired, the sheet closes and the song plays on the TV.
struct TVPairSheet: View {
    let tv: TVOutput.TV
    let onPaired: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TVPairRow(tv: model.tvOutput.all.first { $0.id == tv.id } ?? tv) {
                        dismiss()
                        onPaired()
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Apple TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .environment(\.compactText, true)
        .presentationDetents([.medium])
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
        // Pairing starts as the sheet opens, since the TV's row in the Output menu was the Pair.
        .task {
            if model.tvOutput.pairing?.tv != tv.id || model.tvOutput.pairing?.phase == .failed {
                await model.tvOutput.startPairing(tv)
            }
        }
        // A sheet closed while the TV shows its PIN ends the pairing, and the TV hides its PIN. Nothing else on Now
        // Playing shows the field again.
        .onDisappear {
            if let pairing = model.tvOutput.pairing, pairing.tv == tv.id, pairing.phase == .pin || pairing.phase == .connecting {
                model.tvOutput.cancelPairing()
            }
        }
    }
}

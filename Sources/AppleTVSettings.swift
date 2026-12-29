import SwiftUI

/// Settings > Remote > Apple TV: the Apple TVs on the network and the paired ones, each with Pair or Unpair, and the
/// PIN field while a TV shows its code. The pane browses for TVs while it shows (`RemotePane`), after Search the first time.
struct AppleTVSection: View {
    /// Starts the first search. Nil once the pane searches.
    let search: (() -> Void)?
    @ObservedObject private var tvs = AppleTVs.shared

    struct Row: Identifiable {
        let id: String
        let name: String
        let device: AppleTVDevice?
        let paired: Bool
    }

    /// The paired TVs, with the name that the network gives them now, and the other TVs on the network.
    private var rows: [Row] {
        var rows = tvs.paired.map { item in
            let device = tvs.found.first { $0.matches(item.id) }
            return Row(id: item.id, name: device?.name ?? item.name, device: device, paired: true)
        }
        for device in tvs.found where !tvs.paired.contains(where: { device.matches($0.id) }) {
            rows.append(Row(id: device.id, name: device.name, device: device, paired: false))
        }
        return rows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Section("Apple TV") {
            if let search {
                LabeledContent {
                    Button("Search", action: search)
                } label: {
                    Text("Nearby Apple TVs")
                    Text("Needs Local Network access")
                }
            } else if rows.isEmpty {
                HStack(spacing: 6) {
                    if tvs.searching { ProgressView().controlSize(.small) }
                    Text(tvs.searching ? "Searching" : "No Apple TV found").foregroundStyle(.secondary)
                }
            }
            ForEach(rows) { AppleTVRow(row: $0) }
        }
    }
}

private struct AppleTVRow: View {
    let row: AppleTVSection.Row
    @ObservedObject private var tvs = AppleTVs.shared
    @State private var pin = ""
    @FocusState private var pinFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var pairing: AppleTVs.Pairing? { tvs.pairing?.id == row.id ? tvs.pairing : nil }
    private var waitsForPIN: Bool { pairing?.phase == .waitingForPIN }
    private var busy: Bool { pairing?.phase == .connecting || pairing?.phase == .finishing }

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                status
                actions
            }
        } label: {
            Text(verbatim: row.name)
            // The code is on the TV's screen, which the Mac can't show.
            if waitsForPIN { Text("PIN shown on the TV") }
        }
    }

    @ViewBuilder private var status: some View {
        switch pairing?.phase {
        case .connecting: progress("Connecting")
        case .finishing: progress("Pairing")
        case let .failed(reason): dot("Pairing failed", StripColors.text(.red, colorScheme)).help(reason)
        case .waitingForPIN: EmptyView()
        case nil:
            if row.paired {
                if row.device != nil {
                    dot("Paired", StripColors.text(.sage, colorScheme))
                } else if !tvs.searching {
                    dot("Not found", .secondary)
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if waitsForPIN {
            TextField("PIN", text: $pin, prompt: Text("PIN"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: 64)
                .focused($pinFocused)
                .onAppear { pinFocused = true }
                .onChange(of: pin) {
                    let digits = String(pin.filter(\.isNumber).prefix(4))
                    if digits != pin { pin = digits }
                }
                .onSubmit(submit)
            Button("Pair", action: submit).disabled(pin.count != 4)
            Button("Cancel") { tvs.cancelPairing() }
        } else if row.paired {
            Button("Unpair") { tvs.unpair(row.id) }
        } else if let device = row.device {
            Button("Pair") {
                pin = ""
                tvs.pair(device)
            }
            .disabled(busy)
        }
    }

    private func submit() {
        guard pin.count == 4 else { return }
        tvs.submit(pin: pin)
    }

    private func dot(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(color)
        }
        .font(.callout)
        .fixedSize()
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize()
    }
}

import SwiftUI

/// The unavailable songs of a pasted list, from their count beside its artist: a section for each reason that the site
/// gives, headed by how many songs have it, as Settings heads its sections.
struct SongsUnavailableSheet: View {
    let details: MacWire.LinkDetails
    let state: SongsState
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [UnavailableGroup]?

    var body: some View {
        NavigationStack {
            List {
                if let groups {
                    ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                        Section {
                            Text(group.reason ?? "No reason given")
                                .themeFont(16)
                                .foregroundStyle(group.reason == nil ? Theme.muted : Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 4)
                                .listRowBackground(Theme.card)
                                .accessibilityIdentifier("unavailable-reason-\(index)")
                        } header: {
                            SongsHeader(group.count == 1 ? "1 song" : "\(spacedCount(group.count)) songs")
                        }
                    }
                } else {
                    // Each song is read alone, a few at once, which takes a second or two for a short list.
                    Section {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Theme.card)
                            .accessibilityLabel("Loading")
                            .accessibilityIdentifier("unavailable-loading")
                    }
                }
            }
            .songsListStyle()
            .foregroundStyle(Theme.ink)
            .background(Theme.background)
            .navigationTitle("Unavailable songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                        .accessibilityIdentifier("unavailable-close")
                }
            }
        }
        .environment(\.compactText, true)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
        .task { groups = await state.unavailableReasons(details) }
    }
}

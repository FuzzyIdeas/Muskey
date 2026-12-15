import SwiftUI

/// The Format section of Share and Save: MP3 192 kbps and AAC 160 kbps as two large choices with the size of their
/// files, a third choice on a full-width row while another format is picked, and Other formats under them, which opens
/// the codec and the bitrate. The format is one setting for both sheets.
struct SessionFormatPicker: View {
    @Binding var format: SessionFormat
    let title: String
    /// The seconds of audio that the files hold, for the sizes.
    let seconds: Double
    /// The recording's sample rate and channels, for the sizes of lossless files.
    let shape: (rate: Double, channels: Int)
    /// The start of the accessibility ids: "share" or "export".
    let id: String

    @State private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                ForEach(SessionFormat.quick, id: \.self) { quick in
                    choice(quick, identifier: "\(id)-format-\(quick.codec.rawValue)")
                }
            }
            if !format.isQuick {
                choice(format, identifier: "\(id)-format-other")
                    .transition(.opacity)
            }
            moreButton
            if more {
                advanced
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.25), value: format.isQuick)
        .animation(.snappy(duration: 0.25), value: more)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("\(id)-format")
    }

    private func size(_ choice: SessionFormat) -> String {
        SessionFormat.sizeText(choice.bytes(seconds: seconds, rate: shape.rate, channels: shape.channels))
    }

    private func choice(_ choice: SessionFormat, identifier: String) -> some View {
        let on = choice.same(as: format)
        return Button {
            guard !on else { return }
            Haptics.tick()
            format = choice
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.name)
                    .font(Theme.font(14, .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(size(choice))
                    .font(Theme.font(12, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(on ? Theme.honeyTint : Theme.card, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(on ? Color(Theme.honey) : Theme.separator, lineWidth: 1.5)
            }
            .contentShape(.rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(choice.spokenName)
        .accessibilityValue(size(choice))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var moreButton: some View {
        Button {
            Haptics.tick()
            more.toggle()
        } label: {
            HStack(spacing: 4) {
                Text("Other formats")
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(more ? 180 : 0))
            }
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.muted)
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(more ? "Shown" : "Hidden")
        .accessibilityIdentifier("\(id)-format-more")
    }

    /// The codec, and the bitrate for MP3 and AAC.
    private var advanced: some View {
        VStack(alignment: .leading, spacing: 10) {
            // MP3 and AAC start at the bitrate of their large choice, which the Bitrate menu changes.
            Picker("Format", selection: Binding(get: { format.codec }, set: { codec in
                Haptics.tick()
                format = SessionFormat.quick.first { $0.codec == codec } ?? SessionFormat(codec: codec, kbps: format.kbps)
            })) {
                ForEach(SessionFormat.codecs, id: \.self) { codec in
                    Text(codec.name).tag(codec)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("\(id)-codec")
            if !format.lossless {
                LabeledContent {
                    Picker("Bitrate", selection: Binding(get: { format.kbps }, set: { kbps in
                        Haptics.tick()
                        format.kbps = kbps
                    })) {
                        ForEach(SessionFormat.bitRates, id: \.self) { kbps in
                            Text("\(kbps) kbps").tag(kbps)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .tint(Theme.honeyText)
                    .accessibilityIdentifier("\(id)-bitrate")
                } label: {
                    Text("Bitrate")
                        .font(Theme.font(14, .semibold))
                        .foregroundStyle(Theme.ink)
                }
                .transition(.opacity)
            }
        }
        .padding(12)
        .background(Theme.fill, in: .rect(cornerRadius: 14, style: .continuous))
        .animation(.snappy(duration: 0.2), value: format.lossless)
    }
}

extension SessionFormat {
    /// The format that the sheets write: the setting, or MP3 192 kbps when the setting names a codec that this device
    /// doesn't write.
    static func effective(_ setting: SessionFormat) -> SessionFormat {
        codecs.contains(setting.codec) ? setting : .mp3
    }
}

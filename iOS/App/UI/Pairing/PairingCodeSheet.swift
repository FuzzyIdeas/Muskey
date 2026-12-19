import CoreImage.CIFilterBuiltins
import SwiftUI

/// A paired Mac's pairing code, from the QR button on its row in Settings, so another iPhone or iPad pairs with the
/// Mac without someone at the Mac. The code holds the same link as the Mac's Settings > Remote, with the key that
/// this device has, and Share link sends it to a device that isn't in the room.
struct PairingCodeSheet: View {
    let mac: MacInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let link = MacPairing.link(for: mac)
        NavigationStack {
            VStack(spacing: 18) {
                if let link, let image = Self.image(link.absoluteString) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .padding(14)
                        // Dark modules on a light ground in the dark appearance too, which is what scanners read.
                        .background(Self.paper, in: .rect(cornerRadius: 22, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.black.opacity(0.08), lineWidth: 0.5) }
                        .frame(maxWidth: 260)
                        .accessibilityLabel("Pairing code of \(mac.name)")
                        .accessibilityIdentifier("pairing-code")
                }
                VStack(spacing: 4) {
                    Text(mac.name)
                        .themeFont(20, .bold)
                        .foregroundStyle(Theme.ink)
                    Text("Scan in Muskey on another iPhone or iPad")
                        .themeFont(14, .medium)
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                if let link {
                    ShareLink(item: link) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                            .themeFont(15, .semibold)
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                            .background(Theme.fill, in: .capsule)
                    }
                    .accessibilityIdentifier("pairing-code-share")
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.background)
            .navigationTitle("Pairing code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .environment(\.compactText, true)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
    }

    /// The warm white of the Mac's code.
    private static let paper = Color(.sRGB, red: 0.98, green: 0.957, blue: 0.94)
    private static let context = CIContext()

    /// The code in the ink of the Mac's code on its warm white, one pixel for each module, drawn without smoothing.
    static func image(_ text: String) -> CGImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(text.utf8)
        code.correctionLevel = "M"
        let colours = CIFilter.falseColor()
        colours.inputImage = code.outputImage
        colours.color0 = CIColor(red: 0.13, green: 0.078, blue: 0.10)
        colours.color1 = CIColor(red: 0.98, green: 0.957, blue: 0.94)
        guard let output = colours.outputImage else { return nil }
        return context.createCGImage(output, from: output.extent)
    }
}

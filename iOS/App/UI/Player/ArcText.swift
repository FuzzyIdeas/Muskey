import SwiftUI
import UIKit

/// Text laid along an arc of a circle, upright at the top or the bottom, cut with an ellipsis where the arc ends.
struct ArcText: View {
    let text: String
    let radius: CGFloat
    let size: CGFloat
    let weight: UIFont.Weight
    let tracking: CGFloat
    let top: Bool
    let color: Color
    /// How much of the half circle the text may cover.
    var span: CGFloat = 0.86
    /// How much smaller than `size` the text may get to fit whole, before it is cut.
    var minimumScale: CGFloat = 1

    private func font(_ size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    /// The size that fits the whole text on the arc, down to `minimumScale` of `size`.
    private var fittedSize: CGFloat {
        guard minimumScale < 1 else { return size }
        let width = (text as NSString).size(withAttributes: [.font: font(size)]).width + tracking * CGFloat(text.count)
        let room = .pi * radius * span
        return width > room ? size * max(minimumScale, room / width) : size
    }

    /// The characters that fit on the arc, with their widths.
    private var glyphs: [(character: String, width: CGFloat)] {
        let font = font(fittedSize)
        let measure = { (s: String) in (s as NSString).size(withAttributes: [.font: font]).width + tracking }
        let room = .pi * radius * span
        var result: [(String, CGFloat)] = []
        var used: CGFloat = 0
        let characters = text.map(String.init)
        for (i, character) in characters.enumerated() {
            let width = measure(character)
            let ellipsis = i < characters.count - 1 ? measure("…") : 0
            if used + width + ellipsis > room {
                result.append(("…", measure("…")))
                break
            }
            result.append((character, width))
            used += width
        }
        return result
    }

    var body: some View {
        let glyphs = glyphs
        let total = glyphs.reduce(0) { $0 + $1.width }
        let font = Font(font(fittedSize) as CTFont)
        ZStack {
            ForEach(glyphs.indices, id: \.self) { i in
                let along = glyphs[..<i].reduce(0) { $0 + $1.width } + glyphs[i].width / 2 - total / 2
                let phi = top ? -.pi / 2 + along / radius : .pi / 2 - along / radius
                Text(glyphs[i].character)
                    .font(font)
                    .foregroundStyle(color)
                    .fixedSize()
                    .rotationEffect(.radians(top ? phi + .pi / 2 : phi - .pi / 2))
                    .offset(x: cos(phi) * radius, y: sin(phi) * radius)
            }
        }
        // A new title replaces the old one as a whole, rather than moving each letter to its new place.
        .id(text)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}

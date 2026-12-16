import UIKit

/// An artist's picture for `--artist-pictures`, since tests have no network: a figure on a soft gradient, in another
/// colour for Live, as an artist with two pictures has.
enum MockArtistPicture {
    static func data(artist: String, shelf: AlbumShelf) -> Data? {
        let side: CGFloat = 600
        let hue: CGFloat = shelf == .live ? 0.62 : 0.08
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let colors = [UIColor(hue: hue, saturation: 0.35, brightness: 0.72, alpha: 1).cgColor,
                          UIColor(hue: hue + 0.04, saturation: 0.45, brightness: 0.32, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            let figure = UIImage(systemName: "person.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.55, weight: .regular))?
                .withTintColor(UIColor(white: 1, alpha: 0.55), renderingMode: .alwaysOriginal)
            if let figure {
                let size = figure.size
                figure.draw(at: CGPoint(x: (side - size.width) / 2, y: side - size.height + side * 0.04))
            }
        }
        return image.jpegData(compressionQuality: 0.85)
    }
}

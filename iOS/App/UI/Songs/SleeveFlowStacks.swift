import CoreImage
import CoreImage.CIFilterBuiltins
import QuartzCore
import SwiftUI
import UIKit

/// The sleeves of the vinyl cabinet, drawn by Core Animation. Each sleeve is a layer with its shadow, its cover, the
/// light on its card, its shade and two blurred copies of its cover, which show more the nearer the sleeve comes to an
/// end of the screen (SleeveFlowFocus). The flow's display link moves the layers
/// directly (SleeveFlowModel.watch), so a frame of a riffle sets a few dozen transforms and SwiftUI does no work at all.
/// SwiftUI draws only a cover that turns over to its back, and in a row the sleeves near the front, which carry the
/// record (SleeveFlowStage).
struct SleeveFlowStacks: UIViewRepresentable {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    /// SwiftUI draws the sleeves nearer than this to the front.
    let near: Double
    let expandedID: String?
    let waitingID: String?
    let flippedID: String?
    /// The Recordings box and the presets, which stand before the first album.
    let openers: [SleeveFlowOpener]
    /// Where the sleeves blur, if anywhere.
    let focus: SleeveFlowFocus.Kind?
    let covers: any CoverSupply
    /// Changes when covers may be asked for again: a Mac answers, or a file changed (`CoverSupply.coverRound`). SwiftUI
    /// then calls `updateUIView`, which looks at the sleeves on screen.
    let round: String

    func makeUIView(context: Context) -> SleeveFlowStackView {
        let view = SleeveFlowStackView(artwork: covers.artwork)
        flow.watch(view)
        return view
    }

    func updateUIView(_ view: SleeveFlowStackView, context: Context) {
        view.configure(self)
    }
}

/// The layers of the sleeves, kept for the albums that show and handed on to others as the flow moves.
final class SleeveFlowStackView: UIView {
    private let artwork: ArtworkStore
    private var shown: [String: SleeveFlowSleeveLayer] = [:]
    private var spare: [SleeveFlowSleeveLayer] = []
    private var config: SleeveFlowStacks?
    private var look: SleeveFlowLook?
    /// Covers asked for and not loaded yet, with the request each one was asked with, blurred copies and sheens being
    /// drawn, and the large cover of the front.
    private var loading: [String: String] = [:]
    private var blurring: Set<String> = []
    private var shining: Set<String> = []
    private var large: (key: String, image: CGImage?)?

    init(artwork: ArtworkStore) {
        self.artwork = artwork
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.allowsGroupOpacity = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (view: SleeveFlowStackView, _: UITraitCollection) in
            view.look = nil
            view.render()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ config: SleeveFlowStacks) {
        self.config = config
        checkCovers()
    }

    /// Renders, and asks again for the covers on screen whose request changed. An album first shows with the Mac's songs,
    /// before the Mac answers or the iPhone's own files are listed, and its sleeve stays on screen when they are.
    private func checkCovers() {
        checking = true
        render()
        checking = false
    }

    private var checking = false

    /// What a sleeve asks its cover with: where the song is, whether its Mac answers, and the edits of the covers.
    private func request(_ album: Album) -> String {
        guard let song = album.coverSong, let covers = config?.covers else { return "" }
        return covers.coverRequest(song) + "|" + song.id
    }

    #if DEBUG
        /// The sleeves on screen that show the empty cover, by their keys, for the tests.
        var emptySleeves: Set<String> { Set(shown.filter { $0.value.showsEmpty }.keys) }
    #endif

    /// The flow moved: called on every frame of its display link.
    func flowMoved() { render() }

    private func coverKey(_ album: Album) -> String {
        guard let song = album.coverSong else { return "none|" + album.id }
        return song.coverID + "|" + SleeveWear.of(album: album.id).id + (artwork.edits[song.coverID].map { "|\($0)" } ?? "")
    }

    private func render() {
        guard let config, !SleeveFlowMeter.bare else { return }
        let flow = config.flow
        let pos = flow.framePos
        let layout = config.layout.placed(flow, pos: pos)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let scale = traitCollection.displayScale
        if look?.side != layout.side || look?.radius != layout.radius || look?.scale != scale {
            let look = SleeveFlowLook(side: layout.side, radius: layout.radius, scale: scale, vertical: layout.vertical, traits: traitCollection)
            self.look = look
            large = nil
            for sleeve in shown.values { sleeve.restyle(look) }
            for sleeve in spare { sleeve.restyle(look) }
        }
        guard let look else { return }
        let geometry = layout.geometry
        let reach = layout.shownStacks(geometry)
        let albums = config.albums
        let first = Int((pos - reach.before).rounded(.up))
        let lo = max(0, first), hi = min(albums.count - 1, Int((pos + reach.after).rounded(.down)))
        let reveal = layout.revealedStacks
        let origin = layout.front.origin
        let focus = config.focus.map { SleeveFlowFocus($0, layout: layout) }
        // The front sleeve shows larger than the small cover's pixels on an iPad, so it loads the large one.
        let sharp = layout.side * scale > CGFloat(ArtworkStore.smallPixels) * 1.2
        var seen = Set<String>()

        func place(_ key: String, d: Double, album: Album?, cover: () -> (CGImage?, String?)) {
            let sleeve: SleeveFlowSleeveLayer
            if let kept = shown[key] {
                sleeve = kept
                if checking, let album {
                    let request = request(album)
                    if kept.request != request {
                        kept.request = request
                        // The cover that the sleeve shows stays until the new one is here.
                        let (image, coverKey) = cover()
                        kept.renew(cover: image, coverKey: coverKey, look: look)
                        if large?.key == coverKey, large?.image == nil { large = nil }
                    }
                }
            } else {
                sleeve = spare.popLast() ?? SleeveFlowSleeveLayer(look: look)
                if sleeve.superlayer == nil { layer.addSublayer(sleeve) }
                sleeve.isHidden = false
                shown[key] = sleeve
                let (image, coverKey) = cover()
                sleeve.reset(cover: image, coverKey: coverKey, box: album == nil, look: look)
                sleeve.request = album.map(request)
            }
            seen.insert(key)
            let placement = geometry.place(d)
            let a = abs(d)
            // A sleeve fades with its stack as it tilts away from the front.
            let stack = d < 0 ? 1 + (reveal.before - 1) * min(-d, 1) : 1 + (reveal.after - 1) * min(d, 1)
            sleeve.position = origin
            sleeve.transform = placement.transform
            sleeve.zPosition = CGFloat(placement.zIndex)
            sleeve.opacity = Float(placement.opacity * stack)
            let waiting = album != nil && album?.id == config.waitingID
            sleeve.setState(open: album != nil && album?.id == config.expandedID, waiting: waiting, shade: placement.shade)
            if let focus {
                let centre = SleeveFlowGeometry.project(CGPoint(x: look.side / 2, y: look.side / 2), placement.transform)
                let radius = focus.radius(at: CGPoint(x: centre.x + origin.x, y: centre.y + origin.y))
                sleeve.setBlur(radius)
                if radius > 0.5, sleeve.blurKey == nil, let coverKey = sleeve.coverKey { blur(sleeve, coverKey, look) }
            } else {
                sleeve.setBlur(0)
            }
            // The shrink wrap's sheen slides with the tilt near the front, and fades before the stacks.
            if let album, a < 1.5, let shape = SleeveWear.of(album: album.id).sheen {
                let fade = min(max((1.5 - a) / 0.5, 0), 1) * (waiting ? SongsSleeve.waitingOpacity : 1)
                if sleeve.sheenKey != album.id { shine(sleeve, album.id, shape, look) }
                sleeve.setSheen(Float(fade), tilt: min(max(d, -1), 1), vertical: layout.vertical)
            } else {
                sleeve.setSheen(0, tilt: 0, vertical: layout.vertical)
            }
            if let album, sharp, a < 0.5, let coverKey = sleeve.coverKey {
                showLarge(sleeve, album: album, key: coverKey)
            } else if sleeve.showsLarge {
                sleeve.showSmall()
            }
        }

        let openers = config.openers
        if first < 0, !openers.isEmpty {
            for i in max(first, -openers.count) ... -1 where abs(Double(i) - pos) >= config.near && Double(i) <= pos + reach.after {
                let opener = openers[openers.count + i]
                place(opener.key, d: Double(i) - pos, album: nil) { (opener.image?.cgImage, opener.key) }
            }
        }
        if lo <= hi {
            for i in lo ... hi where abs(Double(i) - pos) >= config.near {
                let album = albums[i]
                guard album.id != config.flippedID else { continue }
                place(album.id, d: Double(i) - pos, album: album) { cover(of: album) }
            }
        }
        for (key, sleeve) in shown where !seen.contains(key) {
            sleeve.isHidden = true
            if sleeve.showsLarge { sleeve.showSmall() }
            spare.append(sleeve)
            shown[key] = nil
        }
        SleeveFlowMeter.layered = seen.count
    }

    /// The worn cover of an album when it is in memory, and its key. A cover that isn't loads, and shows once it has.
    private func cover(of album: Album) -> (CGImage?, String?) {
        guard let song = album.coverSong else { return (nil, nil) }
        let wear = SleeveWear.of(album: album.id)
        let key = coverKey(album)
        if let image = artwork.cachedWorn(song, wear: wear) { return (image.cgImage, key) }
        if loading[key] == nil {
            let asked = request(album)
            loading[key] = asked
            Task { @MainActor [weak self, artwork] in
                let image = await artwork.wornThumbnail(for: song, wear: wear)
                guard let self else { return }
                self.loading[key] = nil
                guard let image, let look = self.look else {
                    // The request changed in the meantime, for example because the Mac answers now.
                    let changed = self.shown.values.filter { $0.coverKey == key && $0.request != asked }
                    for sleeve in changed { sleeve.request = nil }
                    if !changed.isEmpty { self.checkCovers() }
                    return
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for sleeve in self.shown.values where sleeve.coverKey == key {
                    sleeve.setCover(image.cgImage, look: look)
                    if self.config?.focus != nil { self.blur(sleeve, key, look) }
                }
                CATransaction.commit()
            }
        }
        return (artwork.cachedThumbnail(song)?.cgImage, key)
    }

    /// Draws the blurred copies of a sleeve's cover away from the main thread, once for each cover.
    private func blur(_ sleeve: SleeveFlowSleeveLayer, _ key: String, _ look: SleeveFlowLook) {
        if let pair = SleeveFlowBlurs.cache.object(forKey: key as NSString) {
            sleeve.setBlurs(pair, key: key)
            return
        }
        guard let cover = sleeve.coverImage, !blurring.contains(key) else { return }
        blurring.insert(key)
        Task.detached(priority: .userInitiated) {
            let pair = SleeveFlowBlurs.pair(cover)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.blurring.remove(key)
                guard let pair else { return }
                SleeveFlowBlurs.cache.setObject(pair, forKey: key as NSString)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for sleeve in self.shown.values where sleeve.coverKey == key { sleeve.setBlurs(pair, key: key) }
                CATransaction.commit()
            }
        }
    }

    /// Draws the sheen of an album's shrink wrap away from the main thread, once for each album and size of sleeve.
    private func shine(_ sleeve: SleeveFlowSleeveLayer, _ id: String, _ shape: SleeveSheenShape, _ look: SleeveFlowLook) {
        let cacheKey = id + "|\(Int(look.side))|\(look.vertical)"
        if let image = SleeveFlowSheens.cache.object(forKey: cacheKey as NSString) {
            sleeve.setSheenImage(image.image, id: id)
            return
        }
        guard !shining.contains(cacheKey) else { return }
        shining.insert(cacheKey)
        let side = look.side, scale = min(look.scale, 2), vertical = look.vertical
        Task.detached(priority: .userInitiated) {
            let image = SleeveFlowSheens.draw(shape, side: side, scale: scale, vertical: vertical)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.shining.remove(cacheKey)
                guard let image else { return }
                SleeveFlowSheens.cache.setObject(SleeveFlowSheens.Box(image), forKey: cacheKey as NSString)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for (key, sleeve) in self.shown where key == id { sleeve.setSheenImage(image, id: id) }
                CATransaction.commit()
            }
        }
    }

    /// The front sleeve shows the large worn cover once it is drawn. Only one is kept.
    private func showLarge(_ sleeve: SleeveFlowSleeveLayer, album: Album, key: String) {
        if let large, large.key == key {
            if let image = large.image, !sleeve.showsLarge { sleeve.showLarge(image) }
            return
        }
        guard let song = album.coverSong else { return }
        large = (key, nil)
        let wear = SleeveWear.of(album: album.id), asked = request(album)
        Task { @MainActor [weak self, artwork] in
            let image = await artwork.wornImage(for: song, wear: wear)
            guard let self, self.large?.key == key else { return }
            guard let cg = image?.cgImage else {
                // As in `cover(of:)`: the request changed in the meantime.
                if let sleeve = self.shown[album.id], sleeve.request != asked {
                    self.large = nil
                    self.render()
                }
                return
            }
            self.large = (key, cg)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let sleeves = self.shown.values.filter { $0.coverKey == key }
            for sleeve in sleeves { sleeve.showLarge(cg) }
            CATransaction.commit()
            // There is a cover, so a sleeve that got none before asks again, for when it leaves the front.
            let bare = sleeves.filter { $0.coverImage == nil }
            for sleeve in bare { sleeve.request = nil }
            if !bare.isEmpty { self.checkCovers() }
        }
    }
}

/// What every sleeve of one size shares: its shadow, the light on its card, its colours and its empty cover.
struct SleeveFlowLook {
    let side: CGFloat
    let radius: CGFloat
    let scale: CGFloat
    let vertical: Bool
    let shadow: CGImage?
    let shadowPad: CGFloat
    let shadowOpacity: Float
    /// SongsSleeve's light on printed card with its fine edge, and the fine edge alone for the Recordings box.
    let light: CGImage?
    let edge: CGImage?
    let empty: CGImage?
    let card: CGColor
    let honey: CGColor
    let page: CGColor

    @MainActor init(side: CGFloat, radius: CGFloat, scale: CGFloat, vertical: Bool, traits: UITraitCollection) {
        self.side = side
        self.radius = radius
        self.scale = scale
        self.vertical = vertical
        let blur = side * 0.035, y = side * 0.025
        shadowPad = blur * 3 + y
        shadow = SleeveFlowShadow.image(width: side, height: side, corner: radius, circle: false, blur: blur, y: y, pad: shadowPad,
                                        scale: scale)?.cgImage
        // Theme.shadow's two strengths, as SleeveFlowShadow shows them.
        shadowOpacity = traits.userInterfaceStyle == .dark ? 0.4 : 0.14
        card = UIColor(Theme.card).resolvedColor(with: traits).cgColor
        honey = Theme.honey.resolvedColor(with: traits).cgColor
        page = UIColor(Theme.background).resolvedColor(with: traits).cgColor
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(scale, 2)
        format.opaque = false
        let size = CGSize(width: side, height: side)
        let rect = CGRect(origin: .zero, size: size)
        func stroke() {
            UIColor.white.withAlphaComponent(0.22).setStroke()
            let edge = UIBezierPath(roundedRect: rect.insetBy(dx: 0.375, dy: 0.375), cornerRadius: radius)
            edge.lineWidth = 0.75
            edge.stroke()
        }
        light = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.saveGState()
            UIBezierPath(roundedRect: rect, cornerRadius: radius).addClip()
            let colors = [UIColor.white.withAlphaComponent(0.1).cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: 0), options: [])
            }
            cg.restoreGState()
            stroke()
        }.cgImage
        edge = UIGraphicsImageRenderer(size: size, format: format).image { _ in stroke() }.cgImage
        // SongsCover's empty cover: a soft fill with a note.
        let fill = UIColor(Theme.fill).resolvedColor(with: traits), muted = UIColor(Theme.muted).resolvedColor(with: traits)
        let cardColor = UIColor(Theme.card).resolvedColor(with: traits)
        empty = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            cardColor.setFill()
            UIRectFill(rect)
            fill.setFill()
            UIRectFillUsingBlendMode(rect, .normal)
            let config = UIImage.SymbolConfiguration(pointSize: side * 0.42, weight: .semibold)
            if let note = UIImage(systemName: "music.note", withConfiguration: config)?
                .withTintColor(muted.withAlphaComponent(0.55), renderingMode: .alwaysOriginal) {
                note.draw(at: CGPoint(x: (side - note.size.width) / 2, y: (side - note.size.height) / 2))
            }
        }.cgImage
    }
}

/// One sleeve. Its own layers are laid out on the sleeve's square, and the sleeve moves them all with its transform.
/// Group opacity stays off, so a fading sleeve is never drawn offscreen first, and every layer is a picture or a plain
/// colour, which Core Animation draws without an offscreen pass.
final class SleeveFlowSleeveLayer: CALayer {
    private(set) var coverKey: String?
    /// The cover whose blurred copies the sleeve shows, and the album whose sheen it shows.
    private(set) var blurKey: String?
    private(set) var sheenKey: String?
    private(set) var coverImage: CGImage?
    private(set) var showsLarge = false
    /// What the cover was asked with. Nil asks for it again.
    var request: String?
    var showsEmpty: Bool { coverImage == nil && !showsLarge }
    private var box = false
    private var empty: CGImage?
    private let shadow = CALayer()
    private let cover = CALayer()
    private let medium = CALayer()
    private let sheen = CALayer()
    private let light = CALayer()
    private let waiting = CALayer()
    private let border = CALayer()
    private let shade = CALayer()
    private let heavy = CALayer()
    private var all: [CALayer] { [shadow, cover, medium, sheen, light, waiting, border, shade, heavy] }

    /// The blur, in points, where each blurred copy shows fully: the medium one over the cover, then the heavy one,
    /// which reaches past the sleeve with a soft edge, over everything.
    static let mediumRadius: CGFloat = 6
    static let heavyRadius: CGFloat = 24

    init(look: SleeveFlowLook) {
        super.init()
        anchorPoint = .zero
        allowsGroupOpacity = false
        for layer in all {
            layer.allowsGroupOpacity = false
            addSublayer(layer)
        }
        for layer in [cover, medium, sheen] {
            layer.masksToBounds = true
            layer.cornerCurve = .continuous
        }
        cover.contentsGravity = .resizeAspectFill
        medium.contentsGravity = .resizeAspectFill
        sheen.contentsGravity = .resize
        border.cornerCurve = .continuous
        shade.cornerCurve = .continuous
        waiting.cornerCurve = .continuous
        shade.backgroundColor = UIColor.black.cgColor
        heavy.contentsGravity = .resize
        medium.opacity = 0
        heavy.opacity = 0
        sheen.opacity = 0
        waiting.opacity = 0
        restyle(look)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Every action off: the sleeve moves on every frame, and an implicit animation would trail behind the finger.
    override func action(forKey event: String) -> (any CAAction)? { nil }

    func restyle(_ look: SleeveFlowLook) {
        let side = look.side
        bounds = CGRect(x: 0, y: 0, width: side, height: side)
        shadow.contents = look.shadow
        shadow.frame = CGRect(x: -look.shadowPad, y: -look.shadowPad, width: side + 2 * look.shadowPad, height: side + 2 * look.shadowPad)
        shadowStrength = look.shadowOpacity
        shadow.opacity = shadowStrength
        for layer in [cover, medium, sheen, light, waiting, border, shade] {
            layer.frame = bounds
        }
        for layer in [cover, medium, sheen, waiting, border, shade] {
            layer.cornerRadius = look.radius
        }
        cover.backgroundColor = look.card
        light.contents = box ? look.edge : look.light
        waiting.backgroundColor = look.page
        border.borderColor = look.honey
        let pad = side * SleeveFlowBlurs.padShare
        heavy.frame = bounds.insetBy(dx: -pad, dy: -pad)
        empty = look.empty
        if coverImage == nil { cover.contents = look.empty }
        // A sheen drawn for another size or direction is drawn again.
        sheenKey = nil
        sheen.contents = nil
    }

    /// The sleeve shows another album, or the Recordings box or a preset.
    func reset(cover image: CGImage?, coverKey: String?, box: Bool, look: SleeveFlowLook) {
        self.coverKey = coverKey
        self.box = box
        blurKey = nil
        sheenKey = nil
        showsLarge = false
        medium.contents = nil
        heavy.contents = nil
        sheen.contents = nil
        light.contents = box ? look.edge : look.light
        shadow.isHidden = false
        setCover(image, look: look)
    }

    /// The cover of the same album was asked for again. Without an image yet, the sleeve keeps the one it shows.
    func renew(cover image: CGImage?, coverKey: String?, look: SleeveFlowLook) {
        if self.coverKey != coverKey { blurKey = nil }
        self.coverKey = coverKey
        if let image { setCover(image, look: look) }
    }

    func setCover(_ image: CGImage?, look: SleeveFlowLook) {
        coverImage = image
        if !showsLarge { cover.contents = image ?? look.empty }
    }

    func showLarge(_ image: CGImage) {
        showsLarge = true
        cover.contents = image
    }

    func showSmall() {
        showsLarge = false
        cover.contents = coverImage ?? empty
    }

    /// The blurred copies arrive from another thread, often after the flow has stopped, so they show at once with the
    /// sleeve's last blur.
    func setBlurs(_ pair: SleeveFlowBlurs.Pair, key: String) {
        medium.contents = pair.medium
        heavy.contents = pair.heavy
        blurKey = key
        setBlur(radius)
    }

    func setSheenImage(_ image: CGImage, id: String) {
        sheen.contents = image
        sheenKey = id
        setSheen(sheenOpacity, tilt: sheenTilt, vertical: sheenVertical)
    }

    /// The last blur and sheen that the flow set, for the pictures that arrive after it.
    private var radius: CGFloat = 0
    private var sheenOpacity: Float = 0
    private var sheenTilt: Double = 0
    private var sheenVertical = true

    /// The sheen at `opacity`, slid along the flow by the sleeve's tilt, from -1 to 1, as SleeveSheenBands slides it.
    /// Its picture is twice as long as the sleeve, with the bands in the middle, and the sleeve shows half of it.
    func setSheen(_ opacity: Float, tilt: Double, vertical: Bool) {
        sheenOpacity = opacity
        sheenTilt = tilt
        sheenVertical = vertical
        let value = sheen.contents == nil ? 0 : opacity
        if sheen.opacity != value { sheen.opacity = value }
        guard value > 0 else { return }
        let start = CGFloat(0.25 + tilt * 0.25)
        sheen.contentsRect = vertical ? CGRect(x: 0, y: start, width: 1, height: 0.5) : CGRect(x: start, y: 0, width: 0.5, height: 1)
    }

    /// The open border, the veil of an album that waits for its Mac, and the shade of the stacks. `setBlur` sets their
    /// opacity, which fades with the sharp layers under the heavy blur.
    func setState(open: Bool, waiting isWaiting: Bool, shade amount: Double) {
        let width: CGFloat = open ? 3 : 0
        if border.borderWidth != width { border.borderWidth = width }
        waitingAmount = isWaiting ? Float(1 - SongsSleeve.waitingOpacity) : 0
        shadeAmount = Float(amount)
    }

    private var waitingAmount: Float = 0
    private var shadeAmount: Float = 0

    /// Shows the cover blurred by `radius` points: the medium copy fades in over the cover, and the heavy one, with
    /// the shade of the stacks drawn into it, over the whole sleeve, while the sharp layers under it fade out at the end
    /// so their edge doesn't show through its soft one.
    func setBlur(_ radius: CGFloat) {
        self.radius = radius
        let m = Float(min(max(radius / Self.mediumRadius, 0), 1))
        let h = Float(min(max((radius - Self.mediumRadius) / (Self.heavyRadius - Self.mediumRadius), 0), 1))
        let under: Float = h < 0.6 ? 1 : 1 - (h - 0.6) / 0.4
        let mediumOpacity = medium.contents == nil ? 0 : m * under
        let heavyOpacity = heavy.contents == nil ? 0 : h
        // Without its heavy copy yet, the sleeve stays sharp rather than fading to nothing.
        let base: Float = heavy.contents == nil ? 1 : under
        if medium.opacity != mediumOpacity { medium.opacity = mediumOpacity }
        if heavy.opacity != heavyOpacity { heavy.opacity = heavyOpacity }
        for layer in [cover, light, border] where layer.opacity != base {
            layer.opacity = base
        }
        for (layer, value) in [(shadow, shadowStrength * base), (shade, shadeAmount * base), (waiting, waitingAmount * base)]
            where layer.opacity != value {
            layer.opacity = value
        }
    }

    /// Theme.shadow's strength for the appearance.
    private var shadowStrength: Float = 0
}

/// The blurred copies of a cover for the ends of the column: a medium one as large as the sleeve, and a heavy one with
/// a soft edge around it, more colourful and shaded like the far end of a stack, so the covers don't turn grey.
enum SleeveFlowBlurs {
    final class Pair {
        let medium: CGImage
        let heavy: CGImage
        init(medium: CGImage, heavy: CGImage) {
            self.medium = medium
            self.heavy = heavy
        }
    }

    /// The soft edge of the heavy copy, as a share of the sleeve's side on each side of it.
    static let padShare: CGFloat = 0.16
    /// The shade of the stacks where the heavy copy shows, drawn into it (SleeveFlowGeometry.place gives 0.5 to 0.66).
    static let shade = 0.62

    nonisolated(unsafe) static let cache: NSCache<NSString, Pair> = {
        let cache = NSCache<NSString, Pair>()
        cache.countLimit = 400
        return cache
    }()

    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false, .name: "SleeveFlowBlurs"])

    /// Both copies of `cover`. The blur is set as a share of the side, so one pair serves a sleeve of any size: 6
    /// and 24 points on a side of 400.
    nonisolated static func pair(_ cover: CGImage) -> Pair? {
        guard let medium = blurred(cover, width: 96, sigma: 96 * 6 / 400, pad: 0, saturation: 1.15, shade: 0),
              let heavy = blurred(cover, width: 48, sigma: 48 * 24 / 400, pad: 48 * padShare, saturation: 1.3, shade: shade)
        else { return nil }
        return Pair(medium: medium, heavy: heavy)
    }

    /// The cover filled into a square `width` pixels wide, blurred, and drawn on a canvas with `pad` pixels of room
    /// around it, where the blur spreads out to nothing.
    nonisolated private static func blurred(_ cover: CGImage, width: CGFloat, sigma: CGFloat, pad: CGFloat, saturation: Double,
                                            shade: Double) -> CGImage? {
        let source = CIImage(cgImage: cover)
        let fill = width / min(source.extent.width, source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
        let square = CGRect(x: scaled.extent.midX - width / 2, y: scaled.extent.midY - width / 2, width: width, height: width)
        var image = scaled.cropped(to: square).transformed(by: CGAffineTransform(translationX: -square.minX, y: -square.minY))
        let canvas = CGRect(x: 0, y: 0, width: width, height: width).insetBy(dx: -pad, dy: -pad)
        image = pad > 0 ? image.applyingGaussianBlur(sigma: Double(sigma)).cropped(to: canvas)
            : image.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: canvas)
        let colors = CIFilter.colorControls()
        colors.inputImage = image
        colors.saturation = Float(saturation)
        image = colors.outputImage ?? image
        if shade > 0 {
            let darker = CIFilter.colorMatrix()
            darker.inputImage = image
            let k = CGFloat(1 - shade)
            darker.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
            darker.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
            darker.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
            image = darker.outputImage ?? image
        }
        return context.createCGImage(image.cropped(to: canvas), from: canvas)
    }
}

/// The shrink wrap's sheen as a picture, drawn as SleeveSheenBands draws it, twice as long as the sleeve along the flow
/// with the bands in the middle, so the sleeve shows the half that its tilt slides to.
enum SleeveFlowSheens {
    final class Box {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    nonisolated(unsafe) static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 12
        return cache
    }()

    nonisolated static func draw(_ shape: SleeveSheenShape, side: CGFloat, scale: CGFloat, vertical: Bool) -> CGImage? {
        let size = vertical ? CGSize(width: side, height: side * 2) : CGSize(width: side * 2, height: side)
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0,
              let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Top-left origin in points, with the sleeve's square in the middle of the picture.
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: scale, y: -scale)
        cg.translateBy(x: vertical ? 0 : side / 2, y: vertical ? side / 2 : 0)
        let half = Double(side) / 2
        let n = CGPoint(x: cos(shape.angle), y: sin(shape.angle))
        func band(at: Double, width: CGFloat, _ fill: (CGContext, CGRect) -> Void) {
            let along = at * Double(side) - (half * n.x + half * n.y)
            cg.saveGState()
            cg.translateBy(x: half + n.x * along, y: half + n.y * along)
            cg.rotate(by: shape.angle)
            fill(cg, CGRect(x: -width / 2, y: -side * 1.5, width: width, height: side * 3))
            cg.restoreGState()
        }
        let space = CGColorSpaceCreateDeviceRGB()
        let white = { (alpha: Double) in CGColor(colorSpace: space, components: [1, 1, 1, alpha])! }
        band(at: shape.start + shape.width / 2, width: shape.width * side) { cg, rect in
            let colors = [white(0), white(shape.alpha), white(shape.alpha * 0.4), white(0)] as CFArray
            guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.05, 0.4, 1]) else { return }
            cg.clip(to: rect)
            cg.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: 0), end: CGPoint(x: rect.maxX, y: 0), options: [])
        }
        for streak in shape.streaks {
            band(at: streak.at, width: max(0.5, streak.width * side)) { cg, rect in
                cg.setFillColor(white(streak.alpha))
                cg.fill(rect)
            }
        }
        return cg.makeImage()
    }
}

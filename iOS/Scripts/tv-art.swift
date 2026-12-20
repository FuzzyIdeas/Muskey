#!/usr/bin/env swift
// Draws the Apple TV app's icon and Top Shelf images into the TV target's asset catalog:
//
//     swift iOS/Scripts/tv-art.swift iOS/TV/Assets.xcassets
//
// tvOS wants a layered icon of 5:3 (400 by 240 points on the Home Screen, 1280 by 768 pixels for the App Store), which an
// Icon Composer document can't describe, since its shapes are squares and circles. The layers redraw the iPhone icon
// (muskey.icon): the red background at the back, the record in the middle and the tonearm at the front, so the arm
// moves over the record when the icon is focused. The Top Shelf shows the same record, in muted colours, on the dark
// background of the app.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, a])!
}

/// A canvas whose y grows downwards, as in the drawing of the iPhone icon that the measures come from.
func draw(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.interpolationQuality = .high
    body(context)
    return context.makeImage()!
}

/// The same canvas without its alpha, for the layers and images that tvOS wants opaque.
func opaque(_ image: CGImage) -> CGImage {
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()!
}

func save(_ image: CGImage, _ url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("couldn't write \(url.path)") }
}

func json(_ object: Any, _ url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: url)
}

let info: [String: Any] = ["author": "xcode", "version": 1]

// MARK: The record

struct Palette {
    var vinyl = rgb(24, 24, 24)
    var groove = rgb(255, 255, 255, 0.035)
    var labelTop = rgb(255, 204, 96)
    var labelBottom = rgb(247, 162, 62)
    var labelRing = rgb(214, 150, 60, 0.55)
    /// The dots of the key wheel, from the top and clockwise: the key, the keys a semitone and a whole tone away, and
    /// the rest dimmed.
    var keyDot = rgb(255, 186, 75)
    var nearDot = rgb(237, 63, 75)
    var farDot = rgb(147, 207, 159)
    var otherDot = rgb(255, 255, 255, 0.2)
    var hole = rgb(34, 34, 34)
    var arm = rgb(230, 232, 235)
    var head = rgb(240, 242, 245)
    var pivot = rgb(188, 190, 192)
    var pivotCore = rgb(84, 85, 88)
    var shadow = rgb(0, 0, 0, 0.35)

    /// The Top Shelf's: the same record with a softer label and dots, on a dark background.
    static let muted = Palette(
        vinyl: rgb(20, 19, 20), groove: rgb(255, 255, 255, 0.03),
        labelTop: rgb(226, 186, 120), labelBottom: rgb(204, 150, 88), labelRing: rgb(170, 120, 64, 0.5),
        keyDot: rgb(226, 178, 104), nearDot: rgb(196, 92, 96), farDot: rgb(140, 178, 146), otherDot: rgb(255, 255, 255, 0.14),
        hole: rgb(28, 27, 28), arm: rgb(198, 196, 196), head: rgb(212, 210, 210), pivot: rgb(150, 148, 149),
        pivotCore: rgb(70, 68, 70), shadow: rgb(0, 0, 0, 0.5)
    )
}

func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
}

/// A shadow that falls down the screen by `y`, which CoreGraphics measures upwards whatever the canvas does.
func shadow(_ context: CGContext, y: CGFloat, blur: CGFloat, _ color: CGColor) {
    context.setShadow(offset: CGSize(width: 0, height: -y), blur: blur, color: color)
}

/// The record of the iPhone icon: grooves, two soft sheens, the dots of the key wheel, the label and the hole. The
/// measures are those of the icon, in parts of the record's radius.
func record(_ context: CGContext, center c: CGPoint, radius r: CGFloat, _ p: Palette) {
    context.saveGState()
    shadow(context, y: r * 0.04, blur: r * 0.12, p.shadow)
    context.setFillColor(p.vinyl)
    context.fillEllipse(in: circle(c, r))
    context.restoreGState()

    context.saveGState()
    context.addEllipse(in: circle(c, r))
    context.clip()
    context.setStrokeColor(p.groove)
    context.setLineWidth(max(0.5, r * 0.0035))
    var groove = r * 0.4
    while groove < r * 0.985 {
        context.strokeEllipse(in: circle(c, groove))
        groove += max(1.2, r * 0.0115)
    }
    // The light that the grooves catch, towards one o'clock and seven o'clock, softer towards its edges.
    for middle in [-78.0, 102.0] {
        for step in 0 ..< 10 {
            let half = (16.0 - Double(step) * 1.4) * .pi / 180
            let angle = middle * .pi / 180
            context.move(to: c)
            context.addArc(center: c, radius: r, startAngle: angle - half, endAngle: angle + half, clockwise: false)
            context.closePath()
            context.setFillColor(rgb(255, 255, 255, 0.01))
            context.fillPath()
        }
    }
    context.restoreGState()

    for index in 0 ..< 12 {
        let angle = (-90.0 + Double(index) * 30) * .pi / 180
        let point = CGPoint(x: c.x + cos(angle) * r * 0.56, y: c.y + sin(angle) * r * 0.56)
        let color = switch index {
        case 0: p.keyDot
        case 1, 11: p.nearDot
        case 2, 10: p.farDot
        default: p.otherDot
        }
        context.setFillColor(color)
        context.fillEllipse(in: circle(point, r * 0.046))
    }

    let label = circle(c, r * 0.36)
    context.saveGState()
    context.addEllipse(in: label)
    context.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [p.labelTop, p.labelBottom] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: c.x, y: label.minY), end: CGPoint(x: c.x, y: label.maxY), options: [])
    context.restoreGState()
    context.setStrokeColor(p.labelRing)
    context.setLineWidth(max(0.5, r * 0.008))
    context.strokeEllipse(in: circle(c, r * 0.225))
    context.setFillColor(p.hole)
    context.fillEllipse(in: circle(c, r * 0.048))
}

/// The tonearm of the iPhone icon, for the record at `c` with radius `r`: the pivot at the top right, the arm down to
/// its elbow and back up to the headshell over the grooves.
func tonearm(_ context: CGContext, center c: CGPoint, radius r: CGFloat, _ p: Palette) {
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x * r, y: c.y + y * r) }
    let pivot = at(0.958, -0.96), elbow = at(1.035, -0.18), head = at(0.64, -0.41)

    context.saveGState()
    shadow(context, y: r * 0.03, blur: r * 0.06, rgb(0, 0, 0, 0.3))
    context.beginTransparencyLayer(auxiliaryInfo: nil)

    context.setStrokeColor(p.arm)
    context.setLineWidth(r * 0.058)
    context.setLineJoin(.miter)
    context.move(to: pivot)
    context.addLine(to: elbow)
    context.addLine(to: head)
    context.strokePath()

    let angle = atan2(elbow.y - head.y, elbow.x - head.x)
    context.saveGState()
    context.translateBy(x: head.x, y: head.y)
    context.rotate(by: angle)
    let shell = CGRect(x: -r * 0.1, y: -r * 0.085, width: r * 0.2, height: r * 0.17)
    context.addPath(CGPath(roundedRect: shell, cornerWidth: r * 0.035, cornerHeight: r * 0.035, transform: nil))
    context.setFillColor(p.head)
    context.fillPath()
    context.restoreGState()

    context.setFillColor(p.pivot)
    context.fillEllipse(in: circle(pivot, r * 0.148))
    context.setFillColor(p.pivotCore)
    context.fillEllipse(in: circle(pivot, r * 0.06))

    context.endTransparencyLayer()
    context.restoreGState()
}

// MARK: The images

let catalog = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "iOS/TV/Assets.xcassets")
let brand = catalog.appendingPathComponent("App Icon & Top Shelf Image.brandassets")

/// The record's place on an icon: as tall as in the iPhone icon, with the record and the arm together in the middle.
func iconRecord(_ width: CGFloat, _ height: CGFloat) -> (CGPoint, CGFloat) {
    let radius = height * 0.37
    return (CGPoint(x: width / 2 - radius * 0.06, y: height * 0.52), radius)
}

/// One layered icon: the background, the record and the tonearm, at each scale.
func icon(_ name: String, width: Int, height: Int, scales: [Int]) {
    let stack = brand.appendingPathComponent("\(name).imagestack")
    let layers: [(String, (CGContext, CGFloat, CGFloat) -> Void)] = [
        ("Front", { context, w, h in
            let (c, r) = iconRecord(w, h)
            tonearm(context, center: c, radius: r, Palette())
        }),
        ("Middle", { context, w, h in
            let (c, r) = iconRecord(w, h)
            record(context, center: c, radius: r, Palette())
        }),
        ("Back", { context, _, h in
            let gradient = CGGradient(colorsSpace: space, colors: [rgb(254, 99, 97), rgb(183, 27, 55)] as CFArray, locations: [0, 1])!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }),
    ]
    for (layer, paint) in layers {
        let folder = stack.appendingPathComponent("\(layer).imagestacklayer")
        var images: [[String: Any]] = []
        for scale in scales {
            let file = scale == 1 ? "\(layer.lowercased()).png" : "\(layer.lowercased())@\(scale)x.png"
            let w = width * scale, h = height * scale
            var image = draw(w, h) { paint($0, CGFloat(w), CGFloat(h)) }
            if layer == "Back" { image = opaque(image) }
            save(image, folder.appendingPathComponent("Content.imageset/\(file)"))
            images.append(["idiom": "tv", "scale": "\(scale)x", "filename": file])
        }
        json(["images": images, "info": info], folder.appendingPathComponent("Content.imageset/Contents.json"))
        json(["info": info], folder.appendingPathComponent("Contents.json"))
    }
    json(["info": info, "layers": layers.map { ["filename": "\($0.0).imagestacklayer"] }], stack.appendingPathComponent("Contents.json"))
}

/// A Top Shelf image: the record with its arm on the right, on the app's dark background with a faint warm light
/// behind the record.
func topShelf(_ name: String, width: Int, height: Int) {
    let folder = brand.appendingPathComponent("\(name).imageset")
    var images: [[String: Any]] = []
    for scale in [1, 2] {
        let file = scale == 1 ? "shelf.png" : "shelf@2x.png"
        let w = CGFloat(width * scale), h = CGFloat(height * scale)
        let image = draw(width * scale, height * scale) { context in
            let background = CGGradient(colorsSpace: space, colors: [rgb(33, 29, 31), rgb(17, 15, 16)] as CFArray, locations: [0, 1])!
            context.drawLinearGradient(background, start: .zero, end: CGPoint(x: w * 0.3, y: h), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            // The record sits right of the middle of the standard image, also on the wide one, whose sides tvOS may
            // show or crop.
            let radius = h * 0.36
            let center = CGPoint(x: w / 2 + h * 0.62, y: h * 0.53)
            // The light fades as a bell does, since a straight fade shows a ring where it ends.
            let fade: [Double] = [0.16, 0.12, 0.065, 0.025, 0.006, 0]
            let glow = CGGradient(colorsSpace: space, colors: fade.map { rgb(214, 160, 96, $0) } as CFArray,
                                  locations: [0, 0.2, 0.4, 0.6, 0.8, 1])!
            context.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius * 2.1, options: [])
            record(context, center: center, radius: radius, .muted)
            tonearm(context, center: center, radius: radius, .muted)
        }
        save(opaque(image), folder.appendingPathComponent(file))
        images.append(["idiom": "tv", "scale": "\(scale)x", "filename": file])
    }
    json(["images": images, "info": info], folder.appendingPathComponent("Contents.json"))
}

try? FileManager.default.removeItem(at: brand)
icon("App Icon", width: 400, height: 240, scales: [1, 2])
icon("App Icon - App Store", width: 1280, height: 768, scales: [1])
topShelf("Top Shelf Image", width: 1920, height: 720)
topShelf("Top Shelf Image Wide", width: 2320, height: 720)
json(["assets": [
    ["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
    ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
    ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"],
    ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"],
], "info": info], brand.appendingPathComponent("Contents.json"))
json(["info": info], catalog.appendingPathComponent("Contents.json"))
print("drew the icon and the Top Shelf images into \(brand.path)")

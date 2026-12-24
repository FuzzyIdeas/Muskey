import AppKit
import SwiftUI

/// The different covers of an album's songs as the sleeves of the vinyl cabinet, over the tag sheet. A click on the front
/// one or ↩ makes it the album's cover, ← and → and a scroll riffle through them. Nothing is written until the sheet
/// saves.
struct AlbumCoverPicker: View {
    let table: TagTableModel
    let close: () -> Void
    @StateObject private var flow: CabinetFlow
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 640
    private static let footer: CGFloat = 52
    private var palette: Palette { Palette.of(colorScheme) }
    private var covers: [TagTableModel.AlbumCover] { table.covers }

    /// Opens on the album's cover, or on the cover at `start`.
    init(table: TagTableModel, start: Int? = nil, close: @escaping () -> Void) {
        self.table = table
        self.close = close
        _flow = StateObject(wrappedValue: {
            let flow = CabinetFlow()
            flow.setCount(table.covers.count)
            flow.jump(to: start ?? table.covers.firstIndex { $0.id == table.albumCover?.id } ?? 0)
            return flow
        }())
    }

    var body: some View {
        let layout = CabinetLayout(width: Self.width)
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                sleeves(layout)
                caption(layout)
                if !renderingPreview { CoverPickerInput(flow: flow, layout: layout, count: covers.count, reduceMotion: reduceMotion, pick: pick, close: close)
                    .accessibilityElement()
                    .accessibilityLabel("Covers")
                    .accessibilityValue(front.map { names($0).title + ", \(flow.front + 1) of \(covers.count)" } ?? "")
                    .accessibilityAdjustableAction { flow.step($0 == .increment ? 1 : -1, reduceMotion: reduceMotion) } }
            }
            .frame(width: layout.size.width, height: layout.size.height)
            .clipped()
            // Under the middle of the front sleeve, like its caption. The record that peeks out moves the sleeve to the left.
            button
                .offset(x: layout.front.midX - Self.width / 2)
                .frame(height: Self.footer, alignment: .top)
        }
        .frame(width: Self.width)
        .onDisappear { flow.stop() }
    }

    private var front: TagTableModel.AlbumCover? { covers.indices.contains(flow.front) ? covers[flow.front] : nil }

    private func pick() {
        guard let front else { return }
        table.pickCover(front)
        close()
    }

    @ViewBuilder private var button: some View {
        if front?.id == table.albumCover?.id, table.cover == nil, !table.hasPicture {
            HStack(spacing: 5) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                Text("Current cover")
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(palette.muted)
            .frame(height: 28)
        } else {
            Button(action: pick) {
                Text("Use cover")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 16)
                    .frame(height: 28)
                    .background(Capsule().fill(palette.ink.opacity(0.1)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
    }

    private func sleeves(_ layout: CabinetLayout) -> some View {
        let sides = layout.sides(pos: flow.pos, count: covers.count)
        return ZStack {
            ForEach(Array(covers.enumerated()), id: \.element.id) { index, cover in
                let d = Double(index) - flow.pos
                if abs(d) <= layout.range {
                    let placement = (d < 0 ? sides.before : sides.after).place(d)
                    CabinetSleeve(album: MacAlbum(id: cover.id, title: "", artist: "", songs: [], untagged: false, added: .distantPast),
                                  cover: cover.image, side: layout.side, radius: layout.radius, palette: palette)
                        .equatable()
                        .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .opacity(placement.opacity)
                        .zIndex(placement.zIndex)
                }
            }
            if let front {
                let placement = layout.geometry.place(Double(flow.front) - flow.pos)
                let record = layout.side * 0.92
                CabinetRecord(cover: front.image, size: record)
                    .offset(x: layout.side * (1 + CabinetLayout.peek) - record)
                    .frame(width: layout.side, height: layout.side, alignment: .leading)
                    .projectionEffect(ProjectionTransform(placement.transform))
                    .zIndex(placement.zIndex - 0.5)
            }
        }
        .frame(width: layout.side, height: layout.side)
        .offset(x: layout.front.minX, y: layout.front.minY)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// The song that carries the cover and its artist, or the number of songs and their titles.
    private func names(_ cover: TagTableModel.AlbumCover) -> (title: String, detail: String) {
        let rows = table.rows.filter { cover.rows.contains($0.id) }
        if rows.count == 1 { return (rows[0].value(.title), rows[0].value(.artist)) }
        return ("\(rows.count) songs", rows.prefix(4).map { $0.value(.title) }.joined(separator: ", "))
    }

    private func caption(_ layout: CabinetLayout) -> some View {
        let width = layout.side * 1.6
        return VStack(spacing: 2) {
            if let front {
                let names = names(front)
                Text(names.title).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(palette.ink)
                Text(names.detail).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(palette.muted)
            }
        }
        .lineLimit(1)
        .frame(width: width)
        .offset(x: layout.front.midX - width / 2, y: layout.front.maxY + 12)
        .accessibilityHidden(true)
    }
}

/// Takes the clicks, the scrolls and the keys of the picker.
private struct CoverPickerInput: NSViewRepresentable {
    let flow: CabinetFlow
    let layout: CabinetLayout
    let count: Int
    let reduceMotion: Bool
    let pick: () -> Void
    let close: () -> Void

    func makeNSView(context _: Context) -> CoverPickerInputView {
        let view = CoverPickerInputView()
        update(view)
        return view
    }

    func updateNSView(_ view: CoverPickerInputView, context _: Context) { update(view) }

    private func update(_ view: CoverPickerInputView) {
        view.flow = flow
        view.layout = layout
        view.count = count
        view.reduceMotion = reduceMotion
        view.pick = pick
        view.close = close
        flow.host = view
    }
}

final class CoverPickerInputView: NSView {
    weak var flow: CabinetFlow?
    var layout = CabinetLayout(width: AlbumCoverPicker.width)
    var count = 0
    var reduceMotion = false
    var pick: () -> Void = {}
    var close: () -> Void = {}
    private var scrolling = false
    /// Where a press started, and whether it riffles by now.
    private var press: (x: CGFloat, last: CGFloat, drags: Bool)?
    /// Notches of a wheel mouse, added up until they make a step.
    private var notches: CGFloat = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // After the popover's window became key, which gives the keyboard to its first field otherwise.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 126: flow?.step(-1, reduceMotion: reduceMotion)
        case 124, 125: flow?.step(1, reduceMotion: reduceMotion)
        case 36, 76: pick()
        case 53: close()
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        press = (x, x, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let flow, var press else { return }
        let x = convert(event.locationInWindow, from: nil).x
        if !press.drags, abs(x - press.x) > 4 {
            press.drags = true
            flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            flow.start(after: 0, at: event.timestamp)
        }
        if press.drags { flow.drag(-Double(x - press.last), at: event.timestamp) }
        press.last = x
        self.press = press
    }

    override func mouseUp(with event: NSEvent) {
        guard let flow, let press else { return }
        self.press = nil
        if press.drags { return flow.release(at: event.timestamp) }
        guard let index = layout.sleeve(at: convert(event.locationInWindow, from: nil), pos: flow.pos, count: count) else { return }
        if index != flow.front {
            if reduceMotion { flow.jump(to: index) } else { flow.goTo(index) }
        } else if abs(flow.pos - Double(index)) < 0.12 {
            pick()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let flow, count > 0, event.momentumPhase.isEmpty else { return }
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty else {
            notches += event.hasPreciseScrollingDeltas ? delta / 30 : delta
            guard abs(notches) >= 1 else { return }
            flow.step(notches > 0 ? -1 : 1, reduceMotion: reduceMotion)
            notches = 0
            return
        }
        if event.phase.contains(.began) || (event.phase.contains(.changed) && !scrolling) {
            scrolling = true
            flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            flow.start(after: 0, at: event.timestamp)
        }
        if event.phase.contains(.changed) || event.phase.contains(.began) {
            flow.drag(-Double(delta * sign), at: event.timestamp)
        } else if event.phase.contains(.ended) || event.phase.contains(.cancelled), scrolling {
            scrolling = false
            flow.release(at: event.timestamp)
        }
    }
}

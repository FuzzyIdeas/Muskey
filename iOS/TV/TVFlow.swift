import QuartzCore
import SwiftUI

extension SleeveFlowLayout {
    /// The TV has no mini player under its flow, which stands as a row.
    static var miniPlayerRoom: CGFloat { 0 }
}

/// The iPhone's vinyl cabinet laid out as a row across the whole TV screen, from its left edge to its right: the
/// sleeves that Core Animation draws in the stacks (SleeveFlowStacks), the front sleeve and its neighbours with the
/// record beside it (SleeveFlowStage), the title and artist under the front sleeve (SleeveFlowCaption), and the cover
/// turned over to its tracks (TVCoverBack). The albums of the top shelf come first and the bottom shelf's last, each
/// behind a soft stop. The presets stand before them, the newest nearest, and the Recordings box before the presets, where
/// it turns over to the recordings. The Siri Remote moves it through TVFlowRemote.
struct TVFlow: View {
    let albums: [Album]
    /// The recordings that the box holds, and the box's picture once it is drawn.
    let recordings: Album?
    let boxImage: UIImage?
    /// The presets between the box and the top shelf, which play and never turn over.
    let presets: [SongPreset]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let playingID: String?
    let spinning: Bool
    let backTrack: Int
    let playingEntry: String?
    let covers: any CoverSupply
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    /// The depth of the blur at both ends of the screen, where the stacks go on under it.
    static let edgeBand: CGFloat = 150

    var body: some View {
        let flippedID = flow.flippedID
        // The box is the first sleeve, before the presets.
        let boxPlace = recordings == nil ? nil : -presets.count - 1
        let flipped = flippedID == RecordingsBox.flipID ? boxPlace : flippedID.flatMap { id in albums.firstIndex { $0.id == id } }
        let turned = flipped == nil ? nil : flippedID
        let openers = SleeveFlowOpener.all(box: recordings != nil, boxImage: boxImage, presets: presets, lead: flow.lead, side: layout.side,
                                           scale: displayScale)
        ZStack(alignment: .topLeading) {
            SleeveFlowStacks(albums: albums, flow: flow, layout: layout, near: SleeveFlowStage.rowNear, expandedID: nil, waitingID: nil,
                             flippedID: turned, openers: openers, focus: .bands(start: Self.edgeBand, end: Self.edgeBand), covers: covers, round: covers.coverRound)
                .frame(width: layout.size.width, height: layout.size.height)
                .allowsHitTesting(false)
            SleeveFlowStage(albums: albums, flow: flow, layout: layout, expandedID: nil, playingID: playingID, spinning: spinning,
                            waitingID: nil, flippedID: turned, openers: openers, near: SleeveFlowStage.rowNear,
                            pulse: reduceMotion ? nil : { AnyView(TVGroovePulse(size: $0, paused: flow.fast)) })
                .transaction { $0.animation = nil }
            SleeveFlowCaption(albums: albums, flow: flow, layout: layout, waitingID: nil)
                .opacity(flippedID != nil ? 0 : 1)
                .animation(.easeOut(duration: 0.2), value: flippedID != nil)
            if let flipped, let album = flipped < 0 ? recordings : albums[flipped] {
                TVCoverBack(album: album, index: flipped, flow: flow, layout: layout, track: backTrack, playingEntry: playingEntry,
                            cover: flipped < 0 ? boxImage : nil)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Albums")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        if flow.front < 0 {
            let slot = flow.front + presets.count
            if presets.indices.contains(slot) { return "\(presets[slot].name), Blend" }
            return recordings.map { "Recordings, \($0.artist)" } ?? ""
        }
        return albums.indices.contains(flow.front) ? "\(albums[flow.front].title), \(albums[flow.front].artist)" : ""
    }
}

/// The back of the front cover, turned over to the album's tracks, as the iPhone's riffle turns it (SleeveFlowBack):
/// its title and artist over its tracks, in a well tinted with the cover's colour over the cover blurred under a veil.
/// The clicks up and down on the Siri Remote move the highlight through the tracks, which scroll to keep it in sight.
/// The Recordings box turns over the same way, to its recordings with the day of each under its name.
struct TVCoverBack: View {
    let album: Album
    let index: Int
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let track: Int
    let playingEntry: String?
    /// The picture under the veil in place of the album's cover, as the box's own picture for the recordings.
    var cover: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let angle = flow.turn
        let radians = angle * .pi / 180
        let geometry = layout.geometry
        let placement = geometry.place(Double(index) - flow.pos)
        let shows = cos(radians) < 0
        let ready = flow.backReady
        let transform = reduceMotion ? placement.transform : CATransform3DConcat(geometry.turn(angle - 180), placement.transform)
        TVCoverBackContent(album: album, side: layout.side, radius: layout.radius, track: track, playingEntry: playingEntry, picture: cover)
            .overlay {
                // Shaded as it turns edge-on, like the front.
                if !reduceMotion, !ready {
                    RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                        .fill(.black.opacity(abs(sin(radians)) * 0.35 + placement.shade))
                        .allowsHitTesting(false)
                }
            }
            .projectionEffect(ProjectionTransform(transform))
            .opacity(reduceMotion ? (1 - cos(radians)) / 2 : shows ? placement.opacity : 0)
            .offset(x: layout.front.minX, y: layout.front.minY)
    }
}

/// The back of a cover or of the record: the album's title and artist over its tracks, the highlighted one in sight.
struct TVCoverBackContent: View {
    let album: Album
    let side: CGFloat
    let radius: CGFloat
    let track: Int
    let playingEntry: String?
    let picture: UIImage?
    /// Wider than tall, for the back of the record on Now Playing, which has room on its sides but not under it.
    var width: CGFloat?
    /// The album's title and artist above the songs. Now Playing shows them under the record already, and gives
    /// their room to more songs.
    var header = true
    @Environment(\.covers) private var covers
    @Environment(TVLibrary.self) private var library
    @State private var image: UIImage?
    @State private var position = ScrollPosition(idType: Int.self)

    static let wellInset: CGFloat = 10
    /// A title of 30 points over a line of 24 points, 4 points apart, which a track number's tile is as tall as.
    static let titleSize: CGFloat = 30
    static let lineSize: CGFloat = 24
    static let lineSpacing: CGFloat = 4
    static let tileSize = (UIFont.systemFont(ofSize: titleSize, weight: .semibold).lineHeight + lineSpacing
        + UIFont.systemFont(ofSize: lineSize, weight: .medium).lineHeight).rounded()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let inset = max(28, (side * 0.055).rounded())
        let cover = picture ?? image ?? album.coverSong.flatMap { covers?.artwork.cachedThumbnail($0) }
        let tint = cover?.listTint()
        let well = RoundedRectangle(cornerRadius: max(0, radius + 10 - Self.wellInset), style: .continuous)
        // Every number sits on a tile when some rows name another artist under the title, so the titles line up.
        let tiles = album.severalArtists
        let digits = String(album.songs.map(\.trackNumber).max() ?? 0).count
        ZStack {
            SleeveFlowShadow(width: width ?? side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            VStack(alignment: .leading, spacing: 0) {
                if header {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(album.title)
                            .font(.system(size: 40, weight: .black).width(Font.Width(-0.1)))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text(SleeveFlowCaption.subtitle(album))
                            .font(SleeveArtistStyle.current.font(28))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, inset)
                    .padding(.top, inset)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(album.songs.enumerated()), id: \.offset) { i, song in
                            TVTrackRow(song: song, number: Self.paddedNumber(song.trackNumber, digits: digits),
                                       subtitle: album.otherArtist(of: song), tile: tiles, highlighted: i == track,
                                       playing: playingEntry != nil && library.entry(of: song) == playingEntry, tint: tint)
                                .id(i)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 8)
                }
                .scrollPosition($position, anchor: .center)
                .scrollDisabled(true)
                .scrollIndicators(.hidden)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                           .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .background {
                    well.fill((tint ?? Theme.ink).opacity(tint == nil ? 0.04 : 0.08))
                        .overlay { well.strokeBorder((tint ?? Theme.ink).opacity(tint == nil ? 0.1 : 0.2), lineWidth: 1) }
                }
                .padding(header ? [.horizontal, .bottom] : .all, Self.wellInset)
            }
            .frame(width: width ?? side, height: side)
            .background { CoverBackdrop(cover: cover, size: max(width ?? side, side)) }
            .clipShape(shape)
            // The paper edge of the front.
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 1) }
        }
        .frame(width: width ?? side, height: side)
        .task(id: covers?.coverRequest(album.coverSong) ?? "") {
            guard let song = album.coverSong, let artwork = covers?.artwork else { return }
            image = await artwork.thumbnail(for: song)
        }
        .onAppear { position.scrollTo(id: track, anchor: .center) }
        .onChange(of: track) {
            withAnimation(.spring(duration: 0.35, bounce: 0.1)) { position.scrollTo(id: track, anchor: .center) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
    }

    /// A track number with zeros in front, as wide as the album's largest number and two digits at least: 01, 02, 117.
    static func paddedNumber(_ number: Int, digits: Int) -> String {
        guard number > 0 else { return "·" }
        let text = String(number)
        return String(repeating: "0", count: max(0, max(2, digits) - text.count)) + text
    }
}

/// A track on the back of the cover: its number, on a tile as tall as the title and the line under it when the album
/// names other artists, its title, and its length. The highlighted track has a soft fill, and the one that plays has
/// the playing bars in place of its number and its title in honey.
private struct TVTrackRow: View {
    let song: Song
    let number: String
    let subtitle: String?
    let tile: Bool
    let highlighted: Bool
    let playing: Bool
    let tint: Color?
    @Environment(TVPlayer.self) private var player

    var body: some View {
        HStack(spacing: 22) {
            Group {
                if playing {
                    SongsPlayingBars(playing: player.playing)
                        .scaleEffect(1.6)
                } else {
                    Text(verbatim: number)
                        .font(.system(size: 22, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
            .frame(width: TVCoverBackContent.tileSize, height: tile ? TVCoverBackContent.tileSize : nil)
            .background {
                if tile {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(playing ? Theme.honeyTint : tint?.opacity(0.14) ?? Theme.fill)
                }
            }
            VStack(alignment: .leading, spacing: TVCoverBackContent.lineSpacing) {
                Marquee(active: highlighted) {
                    Text(song.title)
                        .font(.system(size: TVCoverBackContent.titleSize, weight: .semibold))
                        .foregroundStyle(playing ? Theme.honeyText : Theme.ink)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: TVCoverBackContent.lineSize, weight: .medium))
                        .foregroundStyle(Theme.muted.opacity(CoverVeil.mutedOpacity))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if song.duration > 0 {
                Text(TVWaveform.time(song.duration))
                    .font(.system(size: 24, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Theme.ink.opacity(highlighted ? 0.14 : 0))
        }
        .scaleEffect(highlighted ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: highlighted)
        .padding(.horizontal, 8)
    }
}

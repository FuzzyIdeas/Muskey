@testable import Muskey
import SwiftUI
import XCTest

/// The window sizes and size classes that pick the iPhone's layout, Now Playing beside the rail upright, or the lyrics
/// beside the record sideways, the heights that keep the dock open, and the curve that the lyrics start on.
@MainActor
final class PadLayoutRuleTests: XCTestCase {
    private func mode(_ width: CGFloat, _ height: CGFloat) -> PadMode? {
        PadMode(size: CGSize(width: width, height: height), horizontal: .regular, vertical: .regular)
    }

    /// The rail beside Now Playing in a window of that width.
    private func rail(_ width: CGFloat) -> PadRailPlacement {
        PadRailPlacement(trailing: false, width: PadRailState.width(in: width), lyrics: false)
    }

    func testNarrowOrCompactWindowsKeepTheIPhoneLayout() {
        XCTAssertNil(mode(679, 1000))
        XCTAssertNil(PadMode(size: CGSize(width: 1376, height: 1000), horizontal: .compact, vertical: .regular), "Slide Over and narrow Split View")
        XCTAssertNil(PadMode(size: CGSize(width: 1376, height: 1000), horizontal: .regular, vertical: .compact))
        XCTAssertNil(PadMode(size: CGSize(width: 1376, height: 1000), horizontal: nil, vertical: nil))
        XCTAssertNil(PadPlayer(size: CGSize(width: 1376, height: 1000), mode: nil, rail: rail(1376), below: true))
    }

    func testTheWindowsShapePicksTheLayout() {
        XCTAssertEqual(mode(744, 1089)?.upright, true, "iPad mini upright")
        XCTAssertEqual(mode(1032, 1332)?.upright, true, "13-inch iPad upright")
        XCTAssertEqual(mode(688, 1032)?.upright, true, "half of a 13-inch iPad held sideways")
        XCTAssertEqual(mode(1133, 700)?.upright, false, "iPad mini sideways")
        XCTAssertEqual(mode(1376, 988)?.upright, false, "13-inch iPad sideways")
    }

    func testUprightNowPlayingTakesTheRoomBesideTheRail() {
        let size = CGSize(width: 744, height: 1089)
        let pad = PadPlayer(size: size, mode: mode(744, 1089), rail: rail(744), below: true)
        XCTAssertEqual(PadRailState.width(in: 744), 280, "the rail's narrowest")
        XCTAssertEqual(PadRailState.width(in: 1032), 372)
        XCTAssertEqual(pad?.width, 744 - 280 - 10)
        XCTAssertEqual(pad?.lyricsBeside, false, "the rail shows the albums")
        let lyrics = PadRailPlacement(trailing: true, width: 300, lyrics: true)
        XCTAssertEqual(PadPlayer(size: size, mode: mode(744, 1089), rail: lyrics, below: true)?.lyricsBeside, true)
    }

    func testUprightDockStaysOpenUnderASmallerDisc() {
        // The dock starts open in a room of its own on a 13-inch iPad, an 11-inch and an iPad mini, under a disc that
        // gets smaller to make room for it.
        XCTAssertEqual(PadPlayer(size: CGSize(width: 1032, height: 1332), mode: mode(1032, 1332), rail: rail(1032), below: true)?.pinsDock, true)
        XCTAssertEqual(PadPlayer(size: CGSize(width: 820, height: 1180), mode: mode(820, 1180), rail: rail(820), below: true)?.pinsDock, true)
        XCTAssertEqual(PadPlayer(size: CGSize(width: 744, height: 1089), mode: mode(744, 1089), rail: rail(744), below: true)?.pinsDock, true)
        // A window too short for a 300-point disc above the open dock closes the dock to its handle, as on an iPhone.
        XCTAssertEqual(PadPlayer(size: CGSize(width: 820, height: 900), mode: mode(820, 900), rail: rail(820), below: true)?.pinsDock, false)
    }

    func testSidewaysTheLyricsAndTheDockStayBesideTheRecord() {
        let pad = PadPlayer(size: CGSize(width: 1133, height: 700), mode: mode(1133, 700), rail: rail(1133), below: true)
        XCTAssertEqual(pad?.lyricsBeside, true)
        XCTAssertEqual(pad?.pinsDock, true)
        XCTAssertEqual(pad?.width, 1133, "no rail sideways")
        XCTAssertNil(pad?.rail)
    }

    func testSidewaysToolsSitSideBySideBesideTheRecordsColumn() {
        // A 13-inch iPad (a stage of 1310 by 980), an 11-inch (1124 by 768) and an iPad mini (1077 by 720): the column
        // that a one-row panel leaves room for is narrow enough for Tempo beside Instruments.
        XCTAssertTrue(PadSideLayout.toolsRow(width: 1310, height: 980, under: 130))
        XCTAssertTrue(PadSideLayout.toolsRow(width: 1124, height: 768, under: 130))
        XCTAssertTrue(PadSideLayout.toolsRow(width: 1077, height: 720, under: 130))
        // A narrower window stacks them.
        XCTAssertFalse(PadSideLayout.toolsRow(width: 1000, height: 720, under: 130))
    }

    func testSidewaysDiscFitsOverTheDocksCards() {
        // An iPad mini: the height over the cards sets the disc, and the transport keeps its narrowest width.
        let mini = PadSideLayout(width: 1077, height: 420, under: 130, bandBottom: 360, toolsRow: true)
        XCTAssertEqual(mini.disc, 290)
        XCTAssertEqual(mini.column, PadSideLayout.narrowestColumn)
        XCTAssertEqual(mini.font, 22)
        // A 13-inch iPad: the largest disc, and the transport as wide as it.
        let large = PadSideLayout(width: 1320, height: 720, under: 130, bandBottom: 716, toolsRow: true)
        XCTAssertEqual(large.disc, PadSideLayout.largestDisc)
        XCTAssertEqual(large.column, PadSideLayout.largestDisc)
        XCTAssertEqual(large.font, 30)
        // A card of Tempo and Instruments that reaches high under the lyrics makes the ring and its band smaller.
        XCTAssertEqual(PadSideLayout(width: 1320, height: 720, under: 130, bandBottom: 420, toolsRow: true).disc, 400)
    }

    func testLyricsStartAlongACircleAroundTheRing() {
        let curve = LyricsCurve(centre: CGPoint(x: 0, y: 150), radius: 190, least: 69)
        XCTAssertEqual(curve.indent(150), 190, "level with the ring's middle, the furthest from it")
        XCTAssertEqual(curve.indent(150 + 114), 152, accuracy: 0.01)
        XCTAssertEqual(curve.indent(150 - 114), 152, accuracy: 0.01, "the same above the middle as below it")
        XCTAssertEqual(curve.indent(150 + 400), 69, "past the circle, the least indent")
        XCTAssertEqual(curve.lineWidth(in: 900), 900 - 190 - 12)
    }

    func testRailTintIsTheComplementOnThePaintersWheel() {
        func tintHue(_ color: UIColor) -> CGFloat {
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            UIColor(PadRailTint.complement(of: Color(color), dark: false))
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            return hue * 360
        }
        XCTAssertEqual(tintHue(UIColor(hue: 275 / 360, saturation: 0.6, brightness: 0.7, alpha: 1)), 58, accuracy: 6,
                       "violet takes yellow")
        XCTAssertEqual(tintHue(UIColor(hue: 240 / 360, saturation: 0.6, brightness: 0.7, alpha: 1)), 30, accuracy: 4,
                       "blue takes orange")
        XCTAssertEqual(tintHue(UIColor(hue: 0, saturation: 0.6, brightness: 0.7, alpha: 1)), 120, accuracy: 4,
                       "red takes green")
        XCTAssertEqual(tintHue(UIColor(hue: 60 / 360, saturation: 0.6, brightness: 0.7, alpha: 1)), 280, accuracy: 4,
                       "yellow takes violet")
        for hue in stride(from: CGFloat(0), through: 360, by: 15) {
            XCTAssertEqual(PadRailTint.screenHue(of: PadRailTint.painterHue(of: hue)), hue, accuracy: 0.001)
        }
    }

    /// The volume rings of seven instruments never touch in the player's drawer, which leaves 28 points on each side.
    func testInstrumentCirclesFitTheRow() {
        for screen in [320, 375, 390, 393, 402, 440] as [CGFloat] {
            let row = screen - 56, side = InstrumentsSection.side(width: row, columns: 7)
            XCTAssertGreaterThanOrEqual(row / 7 - side * 45 / 48, 4.39, "\(screen) points")
        }
        XCTAssertEqual(InstrumentsSection.side(width: 319, columns: 7), 43.9, accuracy: 0.1, "a 375 point iPhone")
        XCTAssertEqual(InstrumentsSection.side(width: 384, columns: 7), 48, "a 440 point iPhone")
        XCTAssertEqual(InstrumentsSection.side(width: 319, columns: 5), 48)
        XCTAssertEqual(InstrumentsSection.side(width: 0, columns: 7), 48, "before the row is measured")
    }
}

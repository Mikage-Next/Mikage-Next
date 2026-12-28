import XCTest
import UIKit
@testable import Mikage

final class LibraryLayoutTests: XCTestCase {
    private let card = CGSize(width: 160, height: 90)

    func testFillRectCentersWithoutFocusOffset() {
        // 4:3 in 16:9: full width, taller than the card, centered.
        let rect = CardArtwork.fillRect(aspect: 4.0 / 3.0, in: card, focus: CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(rect.width, 160, accuracy: 0.001)
        XCTAssertEqual(rect.height, 120, accuracy: 0.001)
        XCTAssertEqual(rect.minY, -15, accuracy: 0.001)
        XCTAssertEqual(rect.minX, 0, accuracy: 0.001)
    }

    func testFillRectFollowsFocusAndStaysInsideEdges() {
        let high = CardArtwork.fillRect(aspect: 4.0 / 3.0, in: card, focus: CGPoint(x: 0.5, y: 0.3))
        // 45 - 0.3 * 120 would leave a gap above the cover, so it clamps.
        XCTAssertEqual(high.minY, 0, accuracy: 0.001)
        let low = CardArtwork.fillRect(aspect: 4.0 / 3.0, in: card, focus: CGPoint(x: 0.5, y: 1))
        XCTAssertEqual(low.maxY, 90, accuracy: 0.001)
        // A banner wider than the card crops its sides instead.
        let wide = CardArtwork.fillRect(aspect: 3, in: card, focus: CGPoint(x: 0, y: 0.5))
        XCTAssertEqual(wide.height, 90, accuracy: 0.001)
        XCTAssertEqual(wide.minX, 0, accuracy: 0.001)
    }

    func testMasonryPlacesEachCardUnderTheShortestColumn() {
        let heights: [CGFloat] = [100, 50, 60, 40]
        let frames = MasonryLayout.frames(
            width: 212,
            columns: 2,
            spacing: 12,
            heights: heights.map { h in { _ in h } }
        )
        XCTAssertEqual(frames.map(\.width), [100, 100, 100, 100])
        XCTAssertEqual(frames.map(\.minX), [0, 112, 112, 0])
        XCTAssertEqual(frames.map(\.minY), [0, 0, 62, 112])
    }

    func testMasonryColumnsMatchTheFrames() {
        let heights: [(CGFloat) -> CGFloat] = [100, 40, 40, 40, 40].map { height in { _ in height } }
        XCTAssertEqual(
            MasonryLayout.columns(width: 310, count: 2, spacing: 10, heights: heights),
            [[0, 4], [1, 2, 3]]
        )
    }

    func testMasonryColumnCountMatchesAdaptiveGrid() {
        XCTAssertEqual(MasonryLayout.columnCount(width: 358, minimum: 150, spacing: 12), 2)
        XCTAssertEqual(MasonryLayout.columnCount(width: 100, minimum: 150, spacing: 12), 1)
        XCTAssertEqual(MasonryLayout.columnCount(width: 800, minimum: 180, spacing: 12), 4)
    }

    func testCoverLayoutDefaultsToMasonryAndSurvivesUnknownValues() throws {
        XCTAssertEqual(PlayerSettings().coverLayout, .masonry)
        let decoded = try JSONDecoder().decode(PlayerSettings.self, from: Data(#"{"coverLayout":"shelf"}"#.utf8))
        XCTAssertEqual(decoded.coverLayout, .masonry)
        let original = try JSONDecoder().decode(PlayerSettings.self, from: Data(#"{"coverLayout":"original"}"#.utf8))
        XCTAssertEqual(original.coverLayout, .adaptive, "the removed Original layout becomes Adaptive")
    }
}

/// Where the launch stage puts the cover.
final class LaunchPoseTests: XCTestCase {
    private let portrait = CGSize(width: 390, height: 844)
    private let landscape = CGSize(width: 844, height: 390)

    func testTheCoverRestsWholeAndOnScreenBothWaysUp() {
        for aspect in [5.0 / 7.0, 1, 4.0 / 3.0, 16.0 / 9.0, 3] as [CGFloat] {
            for size in [portrait, landscape, CGSize(width: 1194, height: 834)] {
                let pose = LaunchPose.resting(aspect: aspect, in: size)
                XCTAssertEqual(pose.frame.width / pose.frame.height, aspect, accuracy: 0.001)
                XCTAssertEqual(pose.cover.size, pose.frame.size)
                XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8).contains(pose.frame))
                XCTAssertEqual(pose.bottomOverhang, 0)
            }
        }
    }

    func testTheCoverLandsWithItsCardsCorners() {
        let frame = CGRect(x: 16, y: 367, width: 171, height: 96)
        let tile = LaunchPose.onCard(LaunchSpot(frame: frame, topRadius: 20, squareBottom: true), aspect: 5 / 7)
        XCTAssertEqual(tile.frame, frame)
        XCTAssertEqual(tile.radius, 20)
        // The round clip ends below the card's edge, so the bottom is straight.
        XCTAssertEqual(tile.bottomOverhang, 20)
        // Filled around the center, as the card crops it.
        XCTAssertEqual(tile.cover.width, 171, accuracy: 0.001)
        XCTAssertEqual(tile.cover.midY, 48, accuracy: 0.001)

        let row = LaunchPose.onCard(LaunchSpot(frame: frame, topRadius: 10), aspect: 16 / 9)
        XCTAssertEqual(row.bottomOverhang, 0)
    }

    func testVisiblePart() {
        let area = CGRect(x: 0, y: 50, width: 390, height: 700)
        XCTAssertEqual(LaunchSourceFrames.visiblePart(of: CGRect(x: 0, y: 100, width: 100, height: 100), in: area), 1)
        XCTAssertEqual(LaunchSourceFrames.visiblePart(of: CGRect(x: 0, y: 700, width: 100, height: 100), in: area), 0.5)
        XCTAssertEqual(LaunchSourceFrames.visiblePart(of: CGRect(x: 0, y: 900, width: 100, height: 100), in: area), 0)
    }
}

import CoreGraphics
import XCTest
@testable import BigBangCore

final class NotePlacementTests: XCTestCase {
    private let note = CGSize(width: 390, height: 120)
    private let screen = CGRect(x: -1440, y: -180, width: 1440, height: 875)

    private func layout(_ occupied: [CGRect], in bounds: CGRect? = nil) -> NotePlacement {
        NotePlacement(visible: bounds ?? screen, occupied: occupied, headerHeight: 44)
    }

    func testCornerReopenUsesAvailableSpaceAndIgnoresOtherScreens() {
        let pointer = CGPoint(x: screen.maxX - 1, y: screen.minY + 1)
        let first = layout([]).initial(size: note, pointer: pointer)
        XCTAssertEqual(first.maxX, screen.maxX)
        XCTAssertEqual(first.minY, screen.minY)
        var open = [first]
        for _ in 1..<8 {
            let next = layout(open).initial(size: note, pointer: pointer)
            XCTAssertTrue(screen.contains(next))
            XCTAssertFalse(open.contains { $0.intersects(next) })
            open.append(next)
        }
        open.removeFirst()
        let outside = CGRect(x: 0, y: 0, width: 390, height: 320)
        let reopened = layout(open.reversed() + [outside]).initial(size: note, pointer: pointer)
        XCTAssertEqual(reopened, first)
    }

    func testChildUsesParentsTopAndFlipsWhenRightSideIsBusy() {
        let parent = CGRect(x: -920, y: 140, width: 390, height: 320)
        let right = layout([parent]).initial(size: note, pointer: .zero, parent: parent)
        XCTAssertGreaterThan(right.minX, parent.maxX)
        XCTAssertEqual(right.maxY, parent.maxY)
        let left = layout([parent, right]).initial(size: note, pointer: .zero, parent: parent)
        XCTAssertLessThan(left.maxX, parent.minX)
        XCTAssertEqual(left.maxY, parent.maxY)
        XCTAssertEqual(layout([right, parent]).initial(size: note, pointer: .zero, parent: parent), left)
    }

    func testGrowthPreservesTopWhenPossibleAndClearsOtherTitlesWithoutMovingDraggedNotes() {
        let lower = CGRect(x: -920, y: 0, width: 390, height: 120)
        let current = CGRect(x: -920, y: 160, width: 390, height: 120)
        let placement = layout([lower])
        let short = placement.resized(current, height: 145, limit: 520, automatic: true)
        XCTAssertEqual(short.maxY, current.maxY)
        let tall = placement.resized(current, height: 420, limit: 520, automatic: true)
        XCTAssertEqual(tall.minX, current.minX)
        XCTAssertTrue(screen.contains(tall))
        XCTAssertFalse(tall.intersects(lower))
        XCTAssertEqual(placement.resized(tall, height: 120, limit: 520, automatic: true).maxY, tall.maxY)
        let manual = placement.resized(current, height: 200, limit: 520, automatic: false)
        XCTAssertEqual(manual.maxY, current.maxY)
        XCTAssertEqual(manual.minX, current.minX)
    }

    func testGrowthAtBottomAvoidsTitleAboveWhenColumnIsFull() {
        let upper = CGRect(x: -920, y: 80, width: 390, height: 430)
        let bottom = CGRect(origin: CGPoint(x: -920, y: screen.minY), size: note)
        let grown = layout([upper]).resized(bottom, height: 520, limit: 520, automatic: true)
        XCTAssertTrue(screen.contains(grown))
        XCTAssertFalse(grown.intersects(upper))
        XCTAssertEqual(grown.height, 520)
    }

    func testStackingEightTallNotesPreservesAReachablePartOfEveryTitle() {
        for (width, height) in [(1280, 680), (800, 600), (600, 500)] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let pointer = CGPoint(x: bounds.maxX - 2, y: 1)
            var open: [CGRect] = []
            for _ in 0..<8 {
                let next = layout(open, in: bounds).initial(size: CGSize(width: 390, height: 460),
                                                            pointer: pointer, parent: open.last)
                XCTAssertTrue(bounds.contains(next))
                open.append(next)
            }
            for (index, frame) in open.enumerated() {
                let front = open[(index + 1)...]
                let reachable = stride(from: frame.minX, through: frame.maxX - 28, by: 1).contains { x in
                    let handle = CGRect(x: x, y: frame.maxY - 33, width: 28, height: 22)
                    return !front.contains { handle.intersects($0) }
                }
                XCTAssertTrue(reachable, "Title \(index) hidden on \(bounds)")
            }
        }
    }

    func testStreamingDoesNotJumpBetweenNarrowGaps() {
        let pointer = CGPoint(x: screen.maxX - 2, y: screen.minY + 1)
        var open: [CGRect] = []
        for _ in 0..<8 {
            open.append(layout(open).initial(size: CGSize(width: 390, height: 320), pointer: pointer))
        }
        for index in open.indices {
            var others = open
            var frame = others.remove(at: index)
            let placement = layout(others)
            var moves = 0
            for height in stride(from: 337, through: 520, by: 17) {
                let next = placement.resized(frame, height: CGFloat(height), limit: 520, automatic: true)
                if next.minX != frame.minX { moves += 1 }
                XCTAssertTrue(screen.contains(next))
                frame = next
            }
            XCTAssertLessThanOrEqual(moves, 1)
        }
    }

    func testTightDisplayLeavesAHandleWhenFullSeparationIsImpossible() {
        let compact = CGRect(x: 100, y: 100, width: 600, height: 400)
        let large = CGSize(width: 390, height: 320)
        let first = CGRect(origin: compact.origin, size: large)
        let next = layout([first], in: compact).initial(size: large, pointer: .zero, parent: first)
        XCTAssertTrue(compact.contains(next))
        XCTAssertTrue(first.intersects(next))
        let header = first.divided(atDistance: 44, from: .maxYEdge).slice
        XCTAssertLessThanOrEqual(next.intersection(header).width, header.width - 44)
    }
}

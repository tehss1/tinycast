import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

extension WindowManagementSuite.WindowCommandTests {
    @Test func splitCommandsKeepTheGapAndTheRestoreTarget() throws {
        typealias Split = WindowPlacementEngine.Split
        let canvas = CGRect(x: -1430, y: 110, width: 1420, height: 880)
        let left = Split.frame(side: .left, ratio: 0.4, canvas: canvas, gap: 10)
        let right = Split.frame(side: .right, ratio: 0.4, canvas: canvas, gap: 10)
        #expect(left == CGRect(x: -1430, y: 110, width: 563, height: 880), "left split off origin")
        #expect(right == CGRect(x: -857, y: 110, width: 847, height: 880), "right split off origin")
        #expect(right.minX - left.maxX == 10, "split preserves inner gap")
        #expect(Split.stepped(0.4, side: .left, wider: true) == 0.5, "left widen")
        #expect(Split.stepped(0.4, side: .right, wider: true) == 0.3, "right widen")
        #expect(Split.stepped(0.4, side: .left, wider: false) == 0.3, "left narrow")
        #expect(Split.stepped(0.4, side: .right, wider: false) == 0.5, "right narrow")
        #expect(Split.stepped(0.8, side: .left, wider: true) == 0.8, "upper clamp")
        #expect(Split.stepped(0.2, side: .left, wider: false) == 0.2, "lower clamp")
        #expect(Split.normalized(0.43) == 0.4 && Split.normalized(.nan) == 0.5, "snap and invalid ratio")
        #expect(Split.isNeighbour(right, of: left, side: .left, canvas: canvas, gap: 10), "adjacent neighbour")
        #expect(!Split.isNeighbour(right.offsetBy(dx: 30, dy: 0), of: left,
                                  side: .left, canvas: canvas, gap: 10), "reject separated window")
        #expect(Split.side(of: canvas, canvas: canvas, gap: 10) == nil, "maximized is no-op")
        let nextLeft = Split.frame(side: .left, ratio: 0.5, canvas: canvas, gap: 10)
        let nextRight = Split.frame(side: .right, ratio: 0.5, canvas: canvas, gap: 10)
        #expect(nextLeft.minX == left.minX && nextRight.maxX == right.maxX, "outer edges stay put")
        #expect(nextRight.minX - nextLeft.maxX == 10, "neighbour fills remainder")
        #expect(nextLeft.width - left.width == canvas.width * 0.1, "ten percent canvas step")
        #expect(Split.ratio(of: right, side: .right, canvas: canvas, gap: 10) == 0.4, "infer right ratio")
        // A right window whose app stops it short of a 30% step: the left neighbour meets it exactly.
        let stopped = CGRect(x: canvas.maxX - 500, y: canvas.minY, width: 500, height: canvas.height)
        let filled = Split.fill(opposite: stopped, side: .right, canvas: canvas, gap: 10)
        #expect(filled == CGRect(x: canvas.minX, y: canvas.minY, width: canvas.width - 510, height: canvas.height),
                   "neighbour fills to a short-stopped edge")
        #expect(stopped.minX - filled.maxX == 10, "short-stopped split keeps one gap")
        let leftStopped = CGRect(x: canvas.minX, y: canvas.minY, width: 500, height: canvas.height)
        let rightFilled = Split.fill(opposite: leftStopped, side: .left, canvas: canvas, gap: 10)
        #expect(rightFilled.minX - leftStopped.maxX == 10 && rightFilled.maxX == canvas.maxX,
               "right neighbour fills to the far edge")
        #expect(Split.fill(opposite: left, side: .left, canvas: canvas, gap: 10) == right,
                   "fill matches the split frame when the step lands")
        #expect(Split.Side.left.opposite == .right && Split.Side.right.opposite == .left, "opposite side")
        let narrowRight = Split.frame(side: .right, ratio: 0.3, canvas: canvas, gap: 10)
        let stubbornLeft = CGRect(x: canvas.minX, y: canvas.minY, width: 600, height: canvas.height)
        #expect(Split.side(of: stubbornLeft, canvas: canvas, gap: 10) == .left
               && stubbornLeft.maxX > narrowRight.minX, "overlapping left is still docked opposite")
        let pulledIn = Split.yielded(narrowRight, side: .right, to: [stubbornLeft], canvas: canvas, gap: 10)
        #expect(pulledIn == CGRect(x: canvas.minX + 610, y: canvas.minY,
                                             width: canvas.width - 610, height: canvas.height),
                   "focused split yields to a neighbour's minimum width")
        let tighter = CGRect(x: canvas.minX, y: canvas.minY, width: 700, height: canvas.height)
        #expect(Split.yielded(narrowRight, side: .right, to: [stubbornLeft, tighter],
                             canvas: canvas, gap: 10)?.minX == canvas.minX + 710,
               "yield clears the neighbour reaching furthest in")
        let leftFilled = Split.fill(opposite: narrowRight, side: .right, canvas: canvas, gap: 10)
        #expect(Split.yielded(narrowRight, side: .right, to: [leftFilled], canvas: canvas, gap: 10) == nil,
               "no yield when the neighbour took its slot")
        #expect(Split.yielded(narrowRight, side: .right, to: [], canvas: canvas, gap: 10) == nil,
               "no yield without neighbours")
        #expect(WindowCommandCatalog.command(id: .leftSplit)?.cyclesOnRepeat == false)
        let screen = WindowPlacementEngine.Screen(
            id: 7, frame: canvas.insetBy(dx: -10, dy: -10),
            visibleFrame: canvas.insetBy(dx: -10, dy: -10))
        let placed = try #require(WindowPlacementEngine.placement(for: .init(
            command: .leftSplit, windowFrame: left, screens: [screen], gap: 10, splitRatio: 0.4)))
        #expect(placed.frame == left, "command entry point uses persisted ratio")
        let widened = try #require(WindowPlacementEngine.placement(for: .init(
            command: .widenSplit, windowFrame: right, screens: [screen], gap: 10)))
        #expect(widened.frame == Split.frame(side: .right, ratio: 0.3, canvas: canvas, gap: 10),
                   "right command widens toward left")
        #expect(Self.placement(.narrowSplit) == nil, "floating adjustment has no placement")
        var memory = WindowActionMemory<Int>()
        let before = CGRect(x: -1000, y: 200, width: 400, height: 300)
        let now = Date(timeIntervalSince1970: 0)
        let decision = memory.decide(key: 1, command: .leftSplit, currentFrame: before,
                                     currentScreenID: 7, cycleLength: 1, now: now)
        memory.commit(key: 1, command: .leftSplit, decision: decision, appliedFrame: left,
                      screenID: 7, now: now)
        let restore = memory.decide(key: 1, command: .restore, currentFrame: left,
                                    currentScreenID: 7, cycleLength: 1, now: now)
        #expect(restore.restoreFrame == before, "split preserves restore target")
    }
}

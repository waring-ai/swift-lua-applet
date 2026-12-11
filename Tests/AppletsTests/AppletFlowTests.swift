import CoreGraphics
import Testing
@testable import Applets

struct AppletFlowTests {
    @Test func childrenWrapWhenTheNextDoesNotFit() {
        #expect(AppletFlow.lines(widths: [40, 40, 40], spacing: 10, in: 100) == [0..<2, 2..<3])
        #expect(AppletFlow.lines(widths: [45, 45], spacing: 10, in: 100) == [0..<2])
        #expect(AppletFlow.lines(widths: [40, 40, 40], spacing: 10, in: nil) == [0..<3])
        #expect(AppletFlow.lines(widths: [], spacing: 10, in: 100).isEmpty)
    }

    @Test func aChildWiderThanTheFlowTakesALineOfItsOwn() {
        #expect(AppletFlow.lines(widths: [150, 20, 20], spacing: 10, in: 100) == [0..<1, 1..<3])
        #expect(AppletFlow.lines(widths: [20, 150, 20], spacing: 10, in: 100) == [0..<1, 1..<2, 2..<3])
        #expect(AppletFlow.lines(widths: [20, 20], spacing: 10, in: 0) == [0..<1, 1..<2])
    }

    @Test func linesAreCentredAndChildrenSitInTheMiddleOfTheirLine() {
        let sizes = [CGSize(width: 40, height: 20), CGSize(width: 40, height: 10), CGSize(width: 40, height: 20)]
        let plan = AppletFlow.plan(sizes: sizes, spacing: 10, lineSpacing: 5, justify: .center, width: 100)
        #expect(plan.size == CGSize(width: 100, height: 45))
        #expect(plan.frames == [
            CGRect(x: 5, y: 0, width: 40, height: 20),
            CGRect(x: 55, y: 5, width: 40, height: 10),
            CGRect(x: 30, y: 25, width: 40, height: 20),
        ])
    }

    @Test func aLeadingFlowIsAsWideAsItsWidestLine() {
        let sizes = Array(repeating: CGSize(width: 40, height: 20), count: 3)
        let wrapped = AppletFlow.plan(sizes: sizes, spacing: 10, lineSpacing: 5, justify: .leading, width: 100)
        #expect(wrapped.size == CGSize(width: 90, height: 45))
        #expect(wrapped.frames[2].origin == CGPoint(x: 0, y: 25))

        let ideal = AppletFlow.plan(sizes: sizes, spacing: 10, lineSpacing: 5, justify: .trailing, width: nil)
        #expect(ideal.size == CGSize(width: 140, height: 20))
    }
}

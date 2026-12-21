import Testing
@testable import YTBMusic

/// How far the queue goes on past songs that won't play.
struct FailureRunTests {
    private let queue = ["a", "b", "c", "d", "e"]

    @Test func oneThatFailsIsPassedOver() {
        var run = FailureRun()
        run.failed("a", at: 0)
        #expect(run.goesOn(upTo: 3))
    }

    @Test func aRunStopsAndGoesBackToItsFirst() {
        var run = FailureRun()
        for i in 1...3 { run.failed(queue[i], at: i) }
        #expect(!run.goesOn(upTo: 3))
        #expect(run.goesBack(from: 3, in: queue) == 1)
    }

    @Test func aSongHeardEndsTheRun() {
        var run = FailureRun()
        run.failed("a", at: 0)
        run.failed("b", at: 1)
        run.over()
        run.failed("d", at: 3)
        #expect(run.goesOn(upTo: 3))
        #expect(run.first?.index == 3)
    }

    @Test func aSongAloneIsStayedOn() {
        var run = FailureRun()
        run.failed("e", at: 4)
        #expect(run.goesBack(from: 4, in: queue) == nil)
    }

    @Test func aQueueChangedMeanwhileIsLeftWhereItIs() {
        var run = FailureRun()
        for i in 1...3 { run.failed(queue[i], at: i) }
        #expect(run.goesBack(from: 3, in: ["x", "y", "z", "d"]) == nil)
        #expect(run.goesBack(from: 0, in: ["a"]) == nil)
    }
}

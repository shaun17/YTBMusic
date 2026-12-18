import Synchronization
import Testing
@testable import YTBMusic

/// A request lost on a working network (a stale connection back from the
/// background) once took the app offline: every song not cached was then
/// passed over. One probe finding nothing no longer does.
struct ProbeConfirmTests {
    /// Answers in turn, counting the probes asked.
    final class Probes: Sendable {
        private let answers: Mutex<[Bool]>
        private let count = Mutex(0)
        init(_ answers: [Bool]) { self.answers = Mutex(answers) }

        var asked: Int { count.withLock { $0 } }

        func next() -> Bool {
            count.withLock { $0 += 1 }
            return answers.withLock { $0.isEmpty ? false : $0.removeFirst() }
        }
    }

    @Test func oneProbeLostDoesNotTakeTheNetworkForGone() async {
        let probes = Probes([false, true])
        #expect(await AppNetwork.confirm({ probes.next() }, after: .zero))
        #expect(probes.asked == 2)
    }

    @Test func twoInARowDo() async {
        let probes = Probes([false, false])
        #expect(await AppNetwork.confirm({ probes.next() }, after: .zero) == false)
        #expect(probes.asked == 2)
    }

    @Test func oneThatComesThroughIsEnough() async {
        let probes = Probes([true])
        #expect(await AppNetwork.confirm({ probes.next() }, after: .zero))
        #expect(probes.asked == 1)
    }
}

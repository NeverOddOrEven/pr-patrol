import Foundation
import Testing
@testable import PRPatrolCore

@MainActor @Suite struct DelayedActionTests {
    private final class Ran {
        var names: [String] = []
    }

    @Test func anActionThatSchedulesAgainIsNotCancelledByThat() async {
        let timer = DelayedAction()
        let cancelled = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            timer.schedule(after: .milliseconds(10)) {
                timer.schedule(after: .seconds(3600)) {}
                done.resume(returning: Task.isCancelled)
            }
        }
        #expect(!cancelled)
        timer.cancel()
    }

    @Test func schedulingAgainReplacesWhatWasWaitingAndCancellingLeavesNothing() async throws {
        let timer = DelayedAction()
        let ran = Ran()
        timer.schedule(after: .milliseconds(30)) { ran.names.append("first") }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            timer.schedule(after: .milliseconds(60)) {
                ran.names.append("second")
                done.resume()
            }
        }
        timer.schedule(after: .milliseconds(30)) { ran.names.append("third") }
        timer.cancel()
        try await Task.sleep(for: .milliseconds(120))
        #expect(ran.names == ["second"])
    }
}

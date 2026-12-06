import Foundation
import Testing
@testable import PRPatrolCore

private final class FakeAssertions: IdleSleepAsserting {
    var held: Set<UInt32> = []
    var begun: UInt32 = 0
    var refuses = false

    func begin(reason: String) -> UInt32? {
        guard !refuses else { return nil }
        begun += 1
        held.insert(begun)
        return begun
    }

    func end(_ id: UInt32) { held.remove(id) }
}

@Suite struct SleepGuardTests {
    @Test func holdsOneAssertionAsThePolicyAsks() {
        let system = FakeAssertions()
        let sleep = SleepGuard(system: system)
        sleep.apply(.whileRunning, activeSessions: 0)
        sleep.apply(.whileRunning, activeSessions: 2)
        #expect(sleep.isActive && system.held.count == 1 && system.begun == 1)

        sleep.apply(.whileReviewing, activeSessions: 0)
        #expect(!sleep.isActive && system.held.isEmpty)
        sleep.apply(.whileReviewing, activeSessions: 1)
        #expect(sleep.isActive)
        sleep.apply(.never, activeSessions: 1)
        #expect(!sleep.isActive && system.held.isEmpty)

        sleep.apply(.whileRunning, activeSessions: 0)
        sleep.release()
        #expect(system.held.isEmpty)
    }

    @Test func aRefusalIsNotShownAsActiveAndIsRetried() {
        let system = FakeAssertions()
        system.refuses = true
        let sleep = SleepGuard(system: system)
        sleep.apply(.whileRunning, activeSessions: 0)
        #expect(!sleep.isActive)
        system.refuses = false
        sleep.apply(.whileRunning, activeSessions: 0)
        #expect(sleep.isActive)
    }
}

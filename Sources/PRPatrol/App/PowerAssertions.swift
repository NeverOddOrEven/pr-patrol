import IOKit.pwr_mgt
import PRPatrolCore

/// Stops the system idling to sleep. The display is left alone.
struct PowerAssertions: IdleSleepAsserting {
    func begin(reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString, &id
        )
        return result == kIOReturnSuccess ? id : nil
    }

    func end(_ id: UInt32) {
        IOPMAssertionRelease(id)
    }
}

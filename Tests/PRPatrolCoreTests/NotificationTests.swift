import Foundation
import Testing
@testable import PRPatrolCore

private func polled(_ number: Int, _ type: EventType, repo: String = "one", actor: String? = "sam") -> PolledEvent {
    PolledEvent(
        pr: PRRef(repo: RepoRef(host: "github.com", owner: "org", name: repo), number: number), title: "Title \(number)",
        event: PatrolEvent(type, actor: actor, summary: "words")
    )
}

@Suite struct NotificationTests {
    private var on: NotificationConfig {
        var config = NotificationConfig()
        config.systemNotifications = true
        return config
    }

    @Test func silentUnlessAskedFor() {
        #expect(NotificationPlanner.plan([polled(1, .mentioned)], config: NotificationConfig()).isEmpty)
        #expect(NotificationPlanner.plan([polled(1, .findingsReady), polled(1, .closed)], config: on).isEmpty)
        var config = on
        config.events.mentioned = false
        #expect(NotificationPlanner.plan([polled(1, .mentioned)], config: config).isEmpty)
    }

    @Test func oneEventSaysWhatHappened() {
        let plans = NotificationPlanner.plan([polled(3, .threadReply)], config: on)
        #expect(plans == [NotificationPlan(title: "org/one#3", body: "sam replied: words\nTitle 3", prKey: "github.com/org/one#3", offersReview: true)])
    }

    @Test func coalescesPerRepository() {
        let plans = NotificationPlanner.plan(
            [polled(2, .newEligible), polled(1, .updated), polled(2, .mentioned), polled(5, .newEligible, repo: "two")], config: on
        )
        #expect(plans.map(\.title) == ["org/one", "org/two#5"])
        #expect(plans[0].body == "3 updates on #1, #2")
        #expect(!plans[0].offersReview)
    }

    @Test func aFirstSyncIsQuiet() {
        var result = RepoPollResult(repo: RepoRef(host: "github.com", owner: "org", name: "one"))
        result.events = [polled(1, .newEligible)]
        result.isFirstSync = true
        #expect(NotificationPlanner.plan([result], config: on).isEmpty)
        result.isFirstSync = false
        #expect(NotificationPlanner.plan([result], config: on).count == 1)
    }
}

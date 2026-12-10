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

    @Test func theRecheckActionIsOfferedOnlyWhenAPushIsAllThatHappenedOnOnePR() {
        #expect(NotificationPlanner.plan([polled(1, .updated)], config: on).first?.offersRecheck == true)
        #expect(NotificationPlanner.plan([polled(1, .updated), polled(1, .mentioned)], config: on).first?.offersRecheck == false)
        #expect(NotificationPlanner.plan([polled(1, .threadReply)], config: on).first?.offersRecheck == false)
        #expect(NotificationPlanner.plan([polled(1, .updated), polled(2, .updated)], config: on).first?.offersRecheck == false)
    }

    @Test func coalescesPerRepository() {
        let plans = NotificationPlanner.plan(
            [polled(2, .newEligible), polled(1, .updated), polled(2, .mentioned), polled(5, .newEligible, repo: "two")], config: on
        )
        #expect(plans.map(\.title) == ["org/one", "org/two#5"])
        #expect(plans[0].body == "3 updates on #1, #2")
        #expect(!plans[0].offersReview)
    }

    @Test func reviewAndFeedbackFollowThreadRepliesUntilTheyHaveAValueOfTheirOwn() {
        var config = on
        #expect(!NotificationPlanner.plan([polled(1, .reviewSubmitted), polled(2, .newFeedback)], config: config).isEmpty)
        config.events.threadReply = false
        #expect(NotificationPlanner.plan([polled(1, .reviewSubmitted), polled(2, .newFeedback)], config: config).isEmpty)
        config.events.reviewSubmitted = true
        #expect(NotificationPlanner.plan([polled(1, .reviewSubmitted)], config: config).count == 1)
        #expect(NotificationPlanner.plan([polled(2, .newFeedback)], config: config).isEmpty)
    }

    @Test func anApprovalCanBeSilentWhileRepliesAreNot() {
        var config = on
        config.events.reviewSubmitted = false
        #expect(NotificationPlanner.plan([polled(1, .reviewSubmitted)], config: config).isEmpty)
        #expect(NotificationPlanner.plan([polled(1, .threadReply)], config: config).count == 1)
    }

    @Test func existingConfigsKeepTheirMeaningAndAbsentKeysStayAbsent() throws {
        let text = try ConfigCodec.encode(Config())
        #expect(!text.contains("reviewSubmitted"))
        #expect(!text.contains("newFeedback"))
        var config = try ConfigCodec.decode(text)
        #expect(config.notifications.events.notifiesOnReviewSubmitted)
        config.notifications.events.notifiesOnReviewSubmitted = false
        let saved = try ConfigCodec.decode(ConfigCodec.encode(config))
        #expect(saved.notifications.events.reviewSubmitted == false)
        #expect(saved.notifications.events.newFeedback == nil)
    }

    @Test func aCoalescedNotificationCoversEveryPRItNames() {
        let plans = NotificationPlanner.plan([polled(2, .newEligible), polled(1, .updated), polled(2, .mentioned)], config: on)
        #expect(plans.count == 1)
        #expect(plans[0].prKeys == ["github.com/org/one#1", "github.com/org/one#2"])
        #expect(plans[0].prKey == plans[0].prKeys[0])
    }

    @Test func theDigestAfterAnUnlockOffersASweepWhenSomethingIsUnreviewed() {
        var result = RepoPollResult(repo: RepoRef(host: "github.com", owner: "org", name: "one"))
        result.events = [polled(1, .newEligible), polled(5, .newEligible, repo: "two")]
        let with = NotificationPlanner.plan([result], config: on, digest: true, unreviewed: 3)
        #expect(with.count == 1 && with[0].sweepCount == 3)
        #expect(with[0].body.hasSuffix("· 3 not reviewed yet"))
        let without = NotificationPlanner.plan([result], config: on, digest: true, unreviewed: 0)
        #expect(without[0].sweepCount == 0 && !without[0].body.contains("not reviewed"))
        // Not a digest, nothing offered: it is a poll's own news.
        #expect(NotificationPlanner.plan([result], config: on, digest: false, unreviewed: 3).allSatisfy { $0.sweepCount == 0 })
        // No news, no notification to carry it.
        #expect(NotificationPlanner.plan([RepoPollResult(repo: RepoRef(host: "github.com", owner: "org", name: "one"))], config: on, digest: true, unreviewed: 3).isEmpty)
    }

    @Test func aDigestJoinsRepositoriesOnlyWhenThereIsMoreThanOne() {
        let polls = [polled(1, .newEligible), polled(5, .newEligible, repo: "two"), polled(6, .updated, repo: "two")]
        var result = RepoPollResult(repo: RepoRef(host: "github.com", owner: "org", name: "one"))
        result.events = polls
        let digest = NotificationPlanner.plan([result], config: on, digest: true)
        #expect(digest.count == 1)
        #expect(digest[0].body == "News on 3 pull requests in 2 repositories")
        #expect(digest[0].prKeys.count == 3)
        #expect(!digest[0].offersReview)
        let single = NotificationPlanner.plan([polled(1, .newEligible)].map { event in
            var one = RepoPollResult(repo: RepoRef(host: "github.com", owner: "org", name: "one"))
            one.events = [event]
            return one
        }, config: on, digest: true)
        #expect(single.count == 1)
        #expect(single[0].offersReview)
        #expect(NotificationPlanner.plan([result], config: on, digest: false).count == 2)
    }

    @Test func aDigestStillRespectsFirstSyncAndTheMasterSwitch() {
        var result = RepoPollResult(repo: RepoRef(host: "github.com", owner: "org", name: "one"))
        result.events = [polled(1, .newEligible), polled(2, .newEligible, repo: "two")]
        result.isFirstSync = true
        #expect(NotificationPlanner.plan([result], config: on, digest: true).isEmpty)
        result.isFirstSync = false
        #expect(NotificationPlanner.plan([result], config: NotificationConfig(), digest: true).isEmpty)
    }

    @Test func aClickShowsTheOpenPRsAmongThoseNamed() {
        func overview(_ number: Int, state: PullRequestState = .open) -> PROverview {
            let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "one"), number: number)
            var pr = PRRecord(
                ref: ref, summary: PullRequestSummary(number: number, title: "T", author: "a"),
                eligibility: Eligibility(isMine: false, exclusion: nil)
            )
            pr.state = state
            return PROverview(pr: pr, unseen: [], latestRun: nil, trackedThreads: [])
        }
        let all = [overview(1), overview(2, state: .merged), overview(3)]
        let keys = all.map(\.id)
        #expect(NotificationLanding.resolve(keys, in: all) == .list([keys[0], keys[2]]))
        #expect(NotificationLanding.resolve([keys[0], keys[1]], in: all) == .pr(keys[0]))
        #expect(NotificationLanding.resolve([keys[1]], in: all) == nil)
        #expect(PRFilter.keys([keys[0], keys[1]]).includes(all[0], hasSession: false))
        #expect(!PRFilter.keys([keys[0], keys[1]]).includes(all[1], hasSession: false))
        #expect(!PRFilter.keys([keys[0]]).includes(all[2], hasSession: false))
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

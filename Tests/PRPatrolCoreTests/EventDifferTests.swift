import Foundation
import Testing
@testable import PRPatrolCore

private func comment(_ id: String, _ author: String, _ body: String = "text", review: Int? = nil) -> ThreadComment {
    ThreadComment(id: id, author: author, body: body, reviewDatabaseId: review)
}

private let marker = Marker(runID: "r1", findingID: "F1", fingerprint: "abc").text

private func run(
    threads: [ReviewThread] = [], comments: [ThreadComment] = [], reviews: [SubmittedReview] = [],
    isMine: Bool = false, eligible: Bool = true, known: [TrackedThread] = [], seen: Set<String> = [],
    baseline: Date? = nil, resolvedByUs: Set<String> = []
) -> EventDiffer.Output {
    EventDiffer.diff(.init(
        detail: PullRequestDetail(number: 1, threads: threads, comments: comments, reviews: reviews),
        viewer: "me", isMine: isMine, isEligible: eligible,
        known: Dictionary(uniqueKeysWithValues: known.map { ($0.threadID, $0) }),
        seen: seen, baseline: baseline, resolvedByPRPatrol: resolvedByUs
    ))
}

@Suite struct EventDifferTests {
    @Test func tracksPRPatrolThreadsHandWrittenThreadsAndMentions() {
        let output = run(threads: [
            ReviewThread(id: "patrol", comments: [comment("1", "me", "finding \(marker)")]),
            ReviewThread(id: "manual", comments: [comment("2", "me")]),
            ReviewThread(id: "mention", comments: [comment("3", "other", "what do you think @Me?")]),
            ReviewThread(id: "unrelated", comments: [comment("4", "other")]),
        ])
        #expect(output.tracked.map(\.origin) == [.prpatrol, .mine, .mention])
        #expect(output.events.map(\.type) == [.mentioned])
    }

    @Test func aMarkerPastedBySomeoneElseIsNotTrusted() {
        let output = run(threads: [ReviewThread(id: "t", comments: [comment("1", "other", marker)])])
        #expect(output.tracked.isEmpty)
    }

    @Test func repliesFromOthersInTrackedThreadsAreNews() {
        let thread = ReviewThread(id: "t", comments: [comment("1", "me", marker), comment("2", "other"), comment("3", "me")])
        let output = run(threads: [thread], known: [.init(threadID: "t", origin: .prpatrol, isResolved: false)], seen: ["1"])
        #expect(output.events.map(\.type) == [.threadReply])
        #expect(output.seen == ["1", "2", "3"])
        let again = run(threads: [thread], known: output.tracked, seen: output.seen)
        #expect(again.events.isEmpty)
    }

    @Test(arguments: [("other", [EventType.threadResolved]), ("me", [])])
    func resolutionByOthersIsNews(resolver: String, expected: [EventType]) {
        let thread = ReviewThread(id: "t", isResolved: true, resolvedBy: resolver, comments: [comment("1", "me")])
        let output = run(threads: [thread], known: [.init(threadID: "t", origin: .mine, isResolved: false)], seen: ["1"])
        #expect(output.events.map(\.type) == expected)
    }

    @Test func ourOwnResolutionIsQuietAndReopeningIsNot() {
        let resolved = ReviewThread(id: "t", isResolved: true, comments: [comment("1", "me")])
        #expect(run(threads: [resolved], known: [.init(threadID: "t", origin: .prpatrol, isResolved: false)], seen: ["1"], resolvedByUs: ["t"]).events.isEmpty)
        let reopened = ReviewThread(id: "t", comments: [comment("1", "me")])
        #expect(run(threads: [reopened], known: [.init(threadID: "t", origin: .mine, isResolved: true)], seen: ["1"]).events.map(\.type) == [.threadUnresolved])
    }

    @Test func historyBeforeTheBaselineIsNotNews() {
        let old = ThreadComment(id: "1", author: "other", body: "@me", createdAt: Date(timeIntervalSince1970: 10))
        let new = ThreadComment(id: "2", author: "other", body: "@me", createdAt: Date(timeIntervalSince1970: 30))
        let output = run(comments: [old, new], baseline: Date(timeIntervalSince1970: 20))
        #expect(output.events.count == 1)
        #expect(output.seen == ["1", "2"])
        #expect(run(comments: [old, new], baseline: .distantFuture).events.isEmpty)
    }

    @Test func mentionsOnIneligiblePRsAreIgnored() {
        let output = run(comments: [comment("1", "other", "@me")], eligible: false)
        #expect(output.events.isEmpty)
    }

    @Test(arguments: [
        ("@me please", true), ("hi @ME.", true), ("(@me)", true),
        ("@meredith", false), ("mail@me.example", false), ("@me-bot", false), ("@org/me", false), ("me", false),
    ])
    func mentionDetection(body: String, expected: Bool) {
        #expect(EventDiffer.mentions("me", in: body) == expected)
    }

    @Test func onMyPRsEveryThreadCommentAndReviewIsFeedback() {
        let output = run(
            threads: [ReviewThread(id: "t", comments: [comment("1", "reviewer", review: 5)])],
            comments: [comment("2", "reviewer")],
            reviews: [SubmittedReview(id: "v", databaseId: 5, author: "reviewer", state: "CHANGES_REQUESTED")],
            isMine: true
        )
        #expect(output.events.map(\.type) == [.newFeedback, .newFeedback, .reviewSubmitted])
        #expect(output.events.last?.summary == "reviewer requested changes")
        #expect(output.tracked.map(\.origin) == [.feedbackOnMyPR])
    }

    @Test func aReviewThatOnlyCarriesRepliesIsReportedOnce() {
        let thread = ReviewThread(id: "t", comments: [comment("1", "me", review: 1), comment("2", "reviewer", review: 2)])
        let output = run(
            threads: [thread],
            reviews: [SubmittedReview(id: "v", databaseId: 2, author: "reviewer")],
            isMine: true, seen: ["1"]
        )
        #expect(output.events.map(\.type) == [.threadReply])
    }

    @Test func myOwnActionsNeverCreateEvents() {
        let output = run(
            threads: [ReviewThread(id: "t", comments: [comment("1", "me", "@me")])],
            comments: [comment("2", "ME", "@me")],
            reviews: [SubmittedReview(id: "v", author: "me", body: "@me")],
            isMine: true
        )
        #expect(output.events.isEmpty)
    }
}

@Suite struct MarkerTests {
    @Test func roundTripsAndCannotBeBrokenOutOf() {
        let hostile = Marker(runID: "a --> b", findingID: "F 1\n<!--", fingerprint: "ff")
        let parsed = Marker.parse("body\n\(hostile.text)")
        #expect(parsed == hostile)
        #expect(!hostile.text.dropLast(3).contains("-->"))
    }

    @Test func theLastMarkerWins() {
        let quoted = Marker(runID: "old", findingID: "F1", fingerprint: "1")
        let own = Marker(runID: "new", findingID: "F2", fingerprint: "2")
        #expect(Marker.parse("> \(quoted.text)\n\(own.text)") == own)
    }
}

import Foundation
import Testing
@testable import PRPatrolCore

/// What PR Patrol keeps across a quit or a crash, each tested as a fresh store on the same file would find it.
private func run(_ id: String = "r1") -> RunRecord {
    RunRecord(
        id: id, prKey: "github.com/o/r#1", harnessId: "h", agent: .claude, mode: .interactive,
        startedAt: Date(timeIntervalSince1970: 100), headSha: "abc"
    )
}

@Suite struct KeptPostingOutcomeTests {
    @Test func whyAPostDidNotHappenSurvivesARestart() async throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("state.sqlite")
        do {
            let store = try StateStore(path: file)
            try await store.save(run())
            try await store.notePosting(runID: "r1", "You have a pending review on this pull request.", at: Date(timeIntervalSince1970: 200))
        }
        let reopened = try StateStore(path: file)
        let kept = try #require(try await reopened.run("r1"))
        #expect(kept.postNote == "You have a pending review on this pull request.")
        #expect(kept.postNoteAt == Date(timeIntervalSince1970: 200))
    }

    @Test func aLaterOutcomeReplacesTheEarlierAndNilClearsIt() async throws {
        let store = try StateStore()
        try await store.save(run())
        try await store.notePosting(runID: "r1", "first", at: Date())
        try await store.notePosting(runID: "r1", "second", at: Date())
        #expect(try await store.run("r1")?.postNote == "second")
        try await store.notePosting(runID: "r1", nil, at: Date())
        #expect(try await store.run("r1")?.postNote == nil)
        #expect(try await store.run("r1")?.postNoteAt == nil)
    }

    @Test func aDismissedBannerStaysDismissedForTheSameFindingsOnly() async throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("state.sqlite")
        let finding = ReviewFinding(id: "F1", path: "a.swift", line: 3, quote: "x()", finding: "Bad", problem: "p", consequence: "c", recommendation: "r")
        let shown = FindingsDocument(summary: "s", findings: [finding])
        do {
            let store = try StateStore(path: file)
            try await store.save(run())
            try await store.dismissBanner(runID: "r1", digest: shown.digest)
        }
        let kept = try #require(try await StateStore(path: file).run("r1")?.bannerDismissed)
        #expect(kept == shown.digest)
        var rewritten = shown
        rewritten.findings[0].finding = "Worse"
        #expect(rewritten.digest != shown.digest)
        // The same findings, read again, have the same digest.
        #expect(FindingsDocument(summary: "s", findings: [finding]).digest == shown.digest)
    }
}

@Suite struct KeptReviewQueueTests {
    private func request(_ key: String, mode: SessionMode? = nil) -> RunRequest {
        RunRequest(
            prKey: key, harnessID: "h", overrides: SettingsOverride(agent: .claude, mode: mode, postMode: .triage),
            excludedInstructions: ["AGENTS.md"], stackAware: true, brief: false, attended: true
        )
    }

    @Test func theQueueSurvivesARestartInOrderWithWhatWasAskedFor() async throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("state.sqlite")
        do {
            let store = try StateStore(path: file)
            try await store.saveReviewQueue([request("github.com/o/r#3"), request("github.com/o/r#1", mode: .headless), request("github.com/o/r#2")])
        }
        let kept = try await StateStore(path: file).reviewQueue()
        #expect(kept.map(\.prKey) == ["github.com/o/r#3", "github.com/o/r#1", "github.com/o/r#2"])
        let second = kept[1]
        #expect(second.harnessID == "h")
        #expect(second.overrides == SettingsOverride(agent: .claude, mode: .headless, postMode: .triage))
        #expect(second.excludedInstructions == ["AGENTS.md"])
        #expect(second.stackAware == true)
        #expect(second.brief == false)
        #expect(second.attended)
    }

    @Test func savingReplacesWhatWasKeptAndAnEmptyQueueClearsIt() async throws {
        let store = try StateStore()
        try await store.saveReviewQueue([request("github.com/o/r#1"), request("github.com/o/r#2")])
        try await store.saveReviewQueue([request("github.com/o/r#2")])
        #expect(try await store.reviewQueue().map(\.prKey) == ["github.com/o/r#2"])
        try await store.saveReviewQueue([])
        #expect(try await store.reviewQueue().isEmpty)
    }

    @Test func aPullRequestIsKeptOnce() async throws {
        let store = try StateStore()
        try await store.saveReviewQueue([request("github.com/o/r#1"), request("github.com/o/r#1", mode: .headless)])
        #expect(try await store.reviewQueue().count == 1)
    }

    @Test func aRowThatCannotBeReadIsLeftOutAndTheRestAreKept() async throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("state.sqlite")
        let store = try StateStore(path: file)
        try await store.saveReviewQueue([request("github.com/o/r#1"), request("github.com/o/r#2")])
        try await store.database.write {
            try $0.execute(sql: "UPDATE reviewQueue SET request = ? WHERE prKey = ?", arguments: [Data("not json".utf8), "github.com/o/r#1"])
        }
        #expect(try await store.reviewQueue().map(\.prKey) == ["github.com/o/r#2"])
    }
}

import Foundation
import Testing
@testable import PRPatrolCore

private func finding(_ id: String = "F1") -> ReviewFinding {
    ReviewFinding(id: id, path: "a.swift", line: 3, quote: "x()", finding: "Bad", problem: "p", consequence: "c", recommendation: "r")
}

private func dismissal(_ pr: String = "pr1", fingerprint: String = "fp", reason: String? = nil) -> DismissalRecord {
    DismissalRecord(
        prKey: pr, fingerprint: fingerprint, path: "a.swift", quote: "x()", findingText: "Bad", reason: reason, runId: "run1",
        createdAt: Date(timeIntervalSince1970: 100)
    )
}

@Suite struct TriageStoreTests {
    @Test func triageChoicesSurviveARestart() async throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("state.sqlite")
        var triage = Triage()
        var edited = finding()
        edited.finding = "Reworded"
        triage.choose(about: finding()) { $0.excludedFindings.insert("F1") }
        triage.choose(about: finding("F2")) { $0.edits["F2"] = edited }
        triage.excludedResolutions.insert("thread")
        do {
            let store = try StateStore(path: file)
            try await store.saveTriage(triage, runID: "run1", at: Date())
        }
        let reopened = try StateStore(path: file)
        let loaded = try #require(try await reopened.triage(runID: "run1"))
        #expect(loaded == triage)
        // What was chosen about a finding still lapses if the finding is later rewritten.
        let document = FindingsDocument(summary: "", findings: [{ var f = finding(); f.finding = "Rewritten"; return f }()])
        #expect(loaded.current(for: document).excludedFindings.isEmpty)
        #expect(try await reopened.triage(runID: "other") == nil)
    }

    @Test func savingTriageAgainReplacesIt() async throws {
        let store = try StateStore()
        var triage = Triage()
        triage.excludedFindings = ["A"]
        try await store.saveTriage(triage, runID: "r", at: Date())
        triage.excludedFindings = ["B"]
        try await store.saveTriage(triage, runID: "r", at: Date())
        #expect(try await store.triage(runID: "r")?.excludedFindings == ["B"])
    }

    @Test func dismissalsAreKeptPerPullRequestAndCanBeUndone() async throws {
        let store = try StateStore()
        let first = try await store.dismiss(dismissal(reason: "intentional"))
        _ = try await store.dismiss(dismissal("pr2", fingerprint: "other"))
        #expect(try await store.activeDismissals(prKey: "pr1").map(\.fingerprint) == ["fp"])
        #expect(try await store.activeDismissals(prKey: "pr1").first?.reason == "intentional")

        try await store.undoDismissal(id: try #require(first.id), at: Date())
        #expect(try await store.activeDismissals(prKey: "pr1").isEmpty)
        #expect(try await store.activeDismissals(prKey: "pr2").count == 1)
        // Undoing doesn't forget: a new dismissal is a new row, and the old one stays as history.
        _ = try await store.dismiss(dismissal())
        #expect(try await store.activeDismissals(prKey: "pr1").count == 1)
    }

    @Test func dismissingTheSameFindingTwiceIsOneDismissal() async throws {
        let store = try StateStore()
        let first = try await store.dismiss(dismissal())
        let second = try await store.dismiss(dismissal(reason: "later"))
        #expect(first.id == second.id)
        #expect(try await store.activeDismissals(prKey: "pr1").count == 1)
    }

    @Test func whatTheAgentIsToldIsShortAndOneLine() {
        var record = dismissal(reason: "line one\nline two")
        record.findingText = String(repeating: "word\n", count: 200)
        let told = DismissedContext(record)
        #expect(!told.finding.contains("\n"))
        #expect(told.finding.count <= 300)
        #expect(told.reason == "line one line two")
        #expect(told.fingerprint == "fp")
        #expect(DismissedContext(dismissal(reason: "  ")).reason == nil)
    }
}

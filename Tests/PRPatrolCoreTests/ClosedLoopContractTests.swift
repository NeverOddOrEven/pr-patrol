import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct CheckAndAnswerTests {
    private func document(finding: String = "") -> Data {
        let findings = finding.isEmpty ? "" : """
            {"id":"F1","path":"a.swift","line":3,"quote":"x","severity":"high","finding":"f","problem":"p",
             "consequence":"c","recommendation":"r","category":"correctness"\(finding)}
            """
        return Data(#"{"schemaVersion":1,"summary":"s","findings":[\#(findings)],"resolutions":[]}"#.utf8)
    }

    private func resolution(status: String, answer: String?) -> Data {
        let tail = answer.map { #","answer":\#($0)"# } ?? ""
        return Data(
            #"{"schemaVersion":1,"summary":"s","findings":[],"resolutions":[{"threadId":"T1","status":"\#(status)","evidence":"e"\#(tail)}]}"#.utf8
        )
    }

    private func answer(_ verdict: String, _ reply: String) -> String {
        #"{"verdict":"\#(verdict)","reply":\#(String(decoding: try! JSONEncoder().encode(reply), as: UTF8.self))}"#
    }

    @Test func aFindingKeepsItsCheckTrimmedAndAnEmptyOneIsNone() throws {
        let kept = try FindingsParser.parse(document(finding: #","check":"  Run the parser tests.  ""#))
        #expect(kept.findings.first?.check == "Run the parser tests.")
        for value in [#","check":"   ""#, #","check":null"#, ""] {
            #expect(try FindingsParser.parse(document(finding: value)).findings.first?.check == nil)
        }
    }

    @Test func aFindingWithoutACheckStillRoundTrips() throws {
        let parsed = try FindingsParser.parse(document(finding: ""))
        let again = try JSONDecoder().decode(FindingsDocument.self, from: JSONEncoder().encode(parsed))
        #expect(again == parsed)
    }

    @Test func anAnswerThatFitsItsStatusIsKept() throws {
        let cases = [("resolve", "fixed"), ("counter", "still_present"), ("counter", "unclear"), ("concede", "fixed"),
                     ("concede", "still_present"), ("concede", "unclear")]
        for (verdict, status) in cases {
            let parsed = try FindingsParser.parse(resolution(status: status, answer: answer(verdict, "  Done.  ")))
            #expect(parsed.resolutions.first?.answer == ThreadAnswer(verdict: ThreadAnswer.Verdict(rawValue: verdict)!, reply: "Done."), "\(verdict) \(status)")
            #expect(parsed.notes.isEmpty)
        }
    }

    @Test func anAnswerThatDoesNotFitIsSetAsideAndTheResolutionStays() throws {
        let cases = [("resolve", "still_present"), ("resolve", "unclear"), ("counter", "fixed")]
        for (verdict, status) in cases {
            let parsed = try FindingsParser.parse(resolution(status: status, answer: answer(verdict, "Reply.")))
            let first = try #require(parsed.resolutions.first)
            #expect(first.answer == nil, "\(verdict) \(status)")
            #expect(first.status.rawValue == status)
            #expect(parsed.notes.count == 1 && parsed.notes[0].contains("T1") && parsed.notes[0].contains("set aside"))
        }
    }

    @Test func anEmptyOrTooLongReplyIsSetAside() throws {
        let empty = try FindingsParser.parse(resolution(status: "fixed", answer: answer("resolve", "  \n ")))
        #expect(empty.resolutions.first?.answer == nil && empty.notes.count == 1)
        let limit = String(repeating: "a", count: ThreadAnswer.replyLimit)
        let exact = try FindingsParser.parse(resolution(status: "fixed", answer: answer("resolve", limit)))
        #expect(exact.resolutions.first?.answer?.reply == limit && exact.notes.isEmpty)
        let over = try FindingsParser.parse(resolution(status: "fixed", answer: answer("resolve", limit + "a")))
        #expect(over.resolutions.first?.answer == nil)
        #expect(over.notes.first?.contains("4000") == true)
    }

    @Test func anAnswerThatCannotBeReadCostsTheAnswerNotTheFile() throws {
        for bad in [#"{"verdict":"agree","reply":"x"}"#, #"{"verdict":"resolve"}"#, #""fixed in abc""#, "[]"] {
            let parsed = try FindingsParser.parse(resolution(status: "fixed", answer: bad))
            #expect(parsed.resolutions.count == 1 && parsed.resolutions[0].answer == nil, "\(bad)")
            #expect(parsed.notes.count == 1, "\(bad)")
        }
        let nothing = try FindingsParser.parse(resolution(status: "fixed", answer: "null"))
        #expect(nothing.resolutions.first?.answer == nil && nothing.notes.isEmpty)
    }

    @Test func anAnswerForAThreadThatWasNotWaitingIsSetAside() throws {
        let parsed = try FindingsParser.parse(resolution(status: "fixed", answer: answer("resolve", "Done.")))
        let kept = parsed.settingAsideAnswers(forThreadsNotIn: ["T1"])
        #expect(kept.resolutions.first?.answer?.reply == "Done." && kept.notes.isEmpty)
        let dropped = parsed.settingAsideAnswers(forThreadsNotIn: ["T2"])
        #expect(dropped.resolutions.first?.answer == nil && dropped.resolutions.first?.status == .fixed)
        #expect(dropped.notes.count == 1 && dropped.notes[0].contains("T1") && dropped.notes[0].contains("wasn't waiting"))
    }

    @Test func aResolutionWithNoAnswerIsAsItWas() throws {
        let parsed = try FindingsParser.parse(resolution(status: "fixed", answer: nil))
        #expect(parsed.resolutions.first?.answer == nil && parsed.notes.isEmpty)
    }
}

@Suite struct InterDiffTests {
    private let initial = ["a.txt": "1\n2\n3\n", "b.txt": "x\n"]

    private func start(_ remote: FakeRemote, pr: [String: String] = ["feature.txt": "one\n"]) async throws -> String {
        try await remote.write(initial)
        try await remote.commit("init")
        let reviewed = try await remote.openPR(1, files: pr)
        _ = try await remote.prepare(1)
        return reviewed
    }

    private func again(_ remote: FakeRemote, reviewed: String?) async throws -> PreparedWorktree {
        try await remote.worktrees.prepare(
            PRRef(repo: remote.repo, number: 1), host: remote.host, context: remote.context(1), threads: [], reviewed: reviewed
        )
    }

    private func context(_ prepared: PreparedWorktree, _ name: String) -> String? {
        try? String(contentsOf: prepared.url.appending(path: ".prpatrol/context/\(name)"), encoding: .utf8)
    }

    private func push(_ remote: FakeRemote, _ files: [String: String]) async throws -> String {
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.write(files)
        let head = try await remote.commit("more")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        return head
    }

    @Test func aPlainPushGivesTheDiffOfWhatWasPushed() async throws {
        let remote = try await FakeRemote()
        let reviewed = try await start(remote)
        let head = try await push(remote, ["feature.txt": "one\ntwo\n"])
        let prepared = try await again(remote, reviewed: reviewed)
        let summary = try #require(prepared.sinceReview)
        #expect(summary.reviewed == reviewed && summary.head == head && !summary.rebased && summary.patch)
        let patch = try #require(context(prepared, "since-review.patch"))
        #expect(patch.contains("+two") && !patch.contains("+one"))
        let written = try JSONDecoder().decode(InterDiff.Summary.self, from: Data(try #require(context(prepared, "since-review.json")).utf8))
        #expect(written == summary)
    }

    @Test func aRebaseLeavesOutWhatTheBaseBroughtIn() async throws {
        let remote = try await FakeRemote()
        let reviewed = try await start(remote)
        try await remote.write(["b.txt": "x\nupstream\n"])
        try await remote.commit("upstream")
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.run("rebase", "--quiet", "main")
        try await remote.write(["feature.txt": "one\ntwo\n"])
        try await remote.commit("more")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")

        let prepared = try await again(remote, reviewed: reviewed)
        let summary = try #require(prepared.sinceReview)
        #expect(summary.rebased && summary.patch && summary.note?.contains("base moved") == true)
        let patch = try #require(context(prepared, "since-review.patch"))
        #expect(patch.contains("+two"))
        #expect(!patch.contains("upstream") && !patch.contains("b.txt"))
        // The diff the review is of is still merge base to head.
        #expect(try #require(context(prepared, "diff.patch")).contains("+two"))
    }

    @Test func aRebaseThatOnlyMovedTheBaseHasNoChangeToShow() async throws {
        let remote = try await FakeRemote()
        let reviewed = try await start(remote)
        try await remote.write(["b.txt": "x\nupstream\n"])
        try await remote.commit("upstream")
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.run("rebase", "--quiet", "main")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")

        let prepared = try await again(remote, reviewed: reviewed)
        let summary = try #require(prepared.sinceReview)
        #expect(summary.rebased && !summary.patch)
        #expect(summary.note?.contains("No file differs") == true)
        #expect(context(prepared, "since-review.patch") == nil)
        #expect(context(prepared, "since-review.json") != nil)
    }

    @Test func aReviewedChangeThatNoLongerReplaysCleanlyGivesNoPatchAndSaysWhere() async throws {
        let remote = try await FakeRemote()
        try await remote.write(initial)
        try await remote.commit("init")
        let reviewed = try await remote.openPR(1, files: ["a.txt": "1\nmine\n3\n"])
        _ = try await remote.prepare(1)
        try await remote.write(["a.txt": "1\ntheirs\n3\n"])
        try await remote.commit("upstream")
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.run("merge", "--quiet", "-s", "ours", "main", "-m", "merge")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")

        let prepared = try await again(remote, reviewed: reviewed)
        let summary = try #require(prepared.sinceReview)
        #expect(summary.rebased && !summary.patch)
        #expect(summary.note?.contains("a.txt") == true && summary.note?.contains("git diff \(reviewed)") == true)
        #expect(context(prepared, "since-review.patch") == nil)
    }

    @Test func aReviewedCommitThatIsGoneSaysSoAndTheReviewStillStarts() async throws {
        let remote = try await FakeRemote()
        _ = try await start(remote)
        _ = try await push(remote, ["feature.txt": "one\ntwo\n"])
        let prepared = try await again(remote, reviewed: String(repeating: "1", count: 40))
        let summary = try #require(prepared.sinceReview)
        #expect(!summary.patch && summary.note?.contains("no longer in the repository") == true)
        #expect(context(prepared, "diff.patch") != nil)
    }

    @Test func aPatchOverTheCapIsLeftOutWithHowToSeeIt() async throws {
        let remote = try await FakeRemote()
        let reviewed = try await start(remote)
        let big = (0..<40_000).map { "line number \($0) of a long file\n" }.joined()
        #expect(big.utf8.count > InterDiff.patchLimit)
        _ = try await push(remote, ["big.txt": big])
        let prepared = try await again(remote, reviewed: reviewed)
        let summary = try #require(prepared.sinceReview)
        #expect(!summary.patch && summary.note?.contains("too large") == true)
        #expect(context(prepared, "since-review.patch") == nil)
    }

    @Test func nothingIsWrittenForTheFirstReviewOrAHeadThatHasNotMoved() async throws {
        let remote = try await FakeRemote()
        let reviewed = try await start(remote)
        let first = try await again(remote, reviewed: nil)
        #expect(first.sinceReview == nil && context(first, "since-review.json") == nil)
        let same = try await again(remote, reviewed: reviewed)
        #expect(same.sinceReview == nil && context(same, "since-review.json") == nil)
    }

    @Test func anIdThatIsNotACommitIsRefusedWithoutRunningGit() async {
        let result = await InterDiff.compute(
            git: GitRunner(), mirror: URL(filePath: "/nonexistent"), reviewed: "--output=/tmp/x", head: String(repeating: "a", count: 40),
            base: String(repeating: "b", count: 40)
        )
        #expect(result.patch == nil && result.summary.note?.contains("isn't a commit id") == true)
    }
}

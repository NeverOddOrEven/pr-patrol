import Foundation
import Testing
@testable import PRPatrolCore

private let original = "alpha\nbeta()\ngamma\ndelta\n"

@Suite struct AfterPushTests {
    /// A pull request with one open PR Patrol thread on `beta()`, reviewed at its first head.
    private func world() async throws -> (FakeRemote, StateStore, String, PRRecord) {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": original, "other.txt": "x\n"])
        try await remote.commit("base")
        let head = try await remote.openPR(1, files: ["f.txt": original.replacingOccurrences(of: "gamma", with: "GAMMA")])
        let fetched = try await remote.mirrors.update(PRRef(repo: remote.repo, number: 1), host: remote.host, baseRef: "main")
        #expect(fetched.headSha == head)
        let store = try StateStore()
        var pr = PRRecord(
            ref: PRRef(repo: remote.repo, number: 1),
            summary: PullRequestSummary(number: 1, title: "t", author: "a", headOid: head, baseRefName: "main", baseOid: fetched.baseSha),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        pr.url = "https://github.com/org/repo/pull/1"
        try await store.commit(pr: pr, threads: [], seen: [], events: [], at: Date())
        try await store.save(ThreadRecord(threadId: "T1", prKey: pr.key, origin: .prpatrol, isResolved: false))
        try await store.save([FindingRecord(
            runId: "run", findingId: "F1", prKey: pr.key, fingerprint: "fp", path: "f.txt", requestedLine: 2, postedLine: 2,
            severity: .high, category: "correctness", quote: "beta()", status: .posted, commentId: 1, threadId: "T1"
        )])
        return (remote, store, head, pr)
    }

    private func forcePush(_ remote: FakeRemote, files: [String: String]) async throws -> String {
        try await remote.run("checkout", "--quiet", "pr-1")
        // A rewrite from the base, so the earlier head is no longer on any branch of the pull request.
        try await remote.run("reset", "--quiet", "--hard", "main")
        try await remote.write(files)
        let head = try await remote.commit("rewritten")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        try await remote.run("reflog", "expire", "--expire=now", "--all")
        return head
    }

    @Test func listsTheFilesChangedSinceTheReviewedHeadEvenAfterAForcePushBecauseThatHeadIsPinned() async throws {
        let (remote, store, reviewed, pr) = try await world()
        try await remote.mirrors.pinReviewed(pr.ref, sha: reviewed)
        let newHead = try await forcePush(remote, files: ["f.txt": original.replacingOccurrences(of: "beta()", with: "BETA()"), "new.txt": "n\n"])
        let fetched = try await remote.mirrors.update(pr.ref, host: remote.host, baseRef: "main")
        #expect(fetched.headSha == newHead)

        var updated = pr
        updated.headSha = newHead
        updated.lastReviewedSha = reviewed
        try await store.commit(pr: updated, threads: [], seen: [], events: [], at: Date())
        try await store.markReviewedForTest(prKey: pr.key, sha: reviewed)

        let summary = try #require(try await AfterPush(state: store, mirrors: remote.mirrors).summary(prKey: pr.key))
        #expect(summary.reviewedSha == reviewed)
        let changes = try #require(summary.changes)
        #expect(Set(changes.files.map(\.path)) == ["f.txt", "new.txt"])
        #expect(changes.files.first { $0.path == "new.txt" }?.status == "A")
        #expect(summary.compare?.absoluteString == "https://github.com/org/repo/compare/\(reviewed)...\(newHead)")
    }

    @Test func labelsEachOpenThreadByWhetherItsQuotedCodeChanged() async throws {
        let (remote, store, reviewed, pr) = try await world()
        let newHead = try await forcePush(remote, files: ["f.txt": original.replacingOccurrences(of: "beta()", with: "BETA()")])
        _ = try await remote.mirrors.update(pr.ref, host: remote.host, baseRef: "main")
        var updated = pr
        updated.headSha = newHead
        try await store.commit(pr: updated, threads: [], seen: [], events: [], at: Date())
        let changed = try await AfterPush(state: store, mirrors: remote.mirrors).threadChanges(updated)
        #expect(changed.map(\.label) == ["quoted code changed"])

        // The same thread with its code left alone.
        let kept = try await forcePush(remote, files: ["f.txt": original.replacingOccurrences(of: "alpha", with: "ALPHA")])
        _ = try await remote.mirrors.update(pr.ref, host: remote.host, baseRef: "main")
        updated.headSha = kept
        try await store.commit(pr: updated, threads: [], seen: [], events: [], at: Date())
        #expect(try await AfterPush(state: store, mirrors: remote.mirrors).threadChanges(updated).map(\.label) == ["untouched"])
        _ = reviewed
    }

    @Test func aRemovedFileAndAResolvedThreadAreHandled() async throws {
        let (remote, store, _, pr) = try await world()
        let gone = try await forcePush(remote, files: ["f.txt": original])
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.run("rm", "--quiet", "f.txt")
        let removed = try await remote.commit("remove")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        _ = gone
        _ = try await remote.mirrors.update(pr.ref, host: remote.host, baseRef: "main")
        var updated = pr
        updated.headSha = removed
        try await store.commit(pr: updated, threads: [], seen: [], events: [], at: Date())
        #expect(try await AfterPush(state: store, mirrors: remote.mirrors).threadChanges(updated).map(\.state) == [.fileRemoved])

        try await store.save(ThreadRecord(threadId: "T1", prKey: pr.key, origin: .prpatrol, isResolved: true))
        #expect(try await AfterPush(state: store, mirrors: remote.mirrors).threadChanges(updated).isEmpty)
    }

    @Test func onlyAPinnedHeadSurvivesTheMirrorBeingCleanedUpAfterAForcePush() async throws {
        for pinned in [true, false] {
            let (remote, _, reviewed, pr) = try await world()
            if pinned { try await remote.mirrors.pinReviewed(pr.ref, sha: reviewed) }
            let newHead = try await forcePush(remote, files: ["f.txt": "other\n"])
            _ = try await remote.mirrors.update(pr.ref, host: remote.host, baseRef: "main")
            let mirror = remote.paths.mirror(for: remote.repo)
            // The clone also took the source's branch, which would keep the old head reachable here but not for a real fork.
            _ = try await remote.git.run(["--git-dir", mirror.path, "update-ref", "-d", "refs/heads/pr-1"])
            _ = try await remote.git.run(["--git-dir", mirror.path, "reflog", "expire", "--expire=now", "--all"])
            _ = try await remote.git.run(["--git-dir", mirror.path, "gc", "--prune=now", "--quiet"])
            let changes = try await remote.mirrors.changedFiles(in: remote.repo, from: reviewed, to: newHead)
            #expect((changes != nil) == pinned, "pinned: \(pinned)")
        }
    }

    @Test func thereIsNothingToSummarizeUntilTheHeadDiffersFromTheReviewedOne() async throws {
        let (remote, store, reviewed, pr) = try await world()
        try await store.markReviewedForTest(prKey: pr.key, sha: reviewed)
        #expect(try await AfterPush(state: store, mirrors: remote.mirrors).summary(prKey: pr.key) == nil)
        #expect(try await AfterPush(state: store, mirrors: remote.mirrors).summary(prKey: "github.com/none/none#1") == nil)
    }

    @Test func aMissingReviewedCommitIsReportedAsUnavailableNotAsAnError() async throws {
        let (remote, store, _, pr) = try await world()
        try await store.markReviewedForTest(prKey: pr.key, sha: String(repeating: "a", count: 40))
        var updated = pr
        updated.headSha = String(repeating: "b", count: 40)
        try await store.commit(pr: updated, threads: [], seen: [], events: [], at: Date())
        let summary = try #require(try await AfterPush(state: store, mirrors: remote.mirrors).summary(prKey: pr.key))
        #expect(summary.changes == nil)
        #expect(summary.compare != nil)
    }

    @Test func changedFileListsAreCappedAndParseRenames() {
        let raw = Data("R100\0old.txt\0new.txt\0M\0a.txt\0D\0b.txt\0".utf8)
        let parsed = ChangedFiles.parse(raw)
        #expect(parsed.files == [
            .init(status: "R", path: "new.txt", oldPath: "old.txt"), .init(status: "M", path: "a.txt", oldPath: nil),
            .init(status: "D", path: "b.txt", oldPath: nil),
        ])
        let many = Data((0..<250).map { "M\0f\($0)\0" }.joined().utf8)
        let capped = ChangedFiles.parse(many)
        #expect(capped.files.count == ChangedFiles.limit)
        #expect(capped.truncated)
    }
}

@Suite struct ReviewedRefTests {
    @Test func theReviewedCommitSurvivesAForcePushAndTheRefGoesWithThePR() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": "1\n"])
        try await remote.commit("base")
        let first = try await remote.openPR(1, files: ["f.txt": "2\n"])
        let ref = PRRef(repo: remote.repo, number: 1)
        _ = try await remote.mirrors.update(ref, host: remote.host, baseRef: "main")
        try await remote.mirrors.pinReviewed(ref, sha: first)

        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.run("reset", "--quiet", "--hard", "main")
        try await remote.write(["f.txt": "3\n"])
        _ = try await remote.commit("rewritten")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        _ = try await remote.mirrors.update(ref, host: remote.host, baseRef: "main")

        let mirror = remote.paths.mirror(for: remote.repo)
        let kept = try await remote.git.text(["--git-dir", mirror.path, "rev-parse", "refs/prpatrol/reviewed/1"])
        #expect(kept == first)
        #expect(try await remote.mirrors.referencedPRs(in: remote.repo) == [1])

        // Everything kept for the PR goes together.
        try await remote.mirrors.exclusively(remote.repo) { try await remote.mirrors.deleteRefs(for: ref) }
        #expect(try await remote.mirrors.referencedPRs(in: remote.repo).isEmpty)
    }

    @Test func aSweepKeepsTheRefsOfOpenPRsAndRemovesThoseOfClosedOnes() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": "1\n"])
        try await remote.commit("base")
        let open = try await remote.openPR(1, files: ["f.txt": "2\n"])
        let closed = try await remote.openPR(2, files: ["g.txt": "2\n"])
        for (number, sha) in [(1, open), (2, closed)] {
            let ref = PRRef(repo: remote.repo, number: number)
            _ = try await remote.mirrors.update(ref, host: remote.host, baseRef: "main")
            try await remote.mirrors.pinReviewed(ref, sha: sha)
        }
        #expect(try await remote.mirrors.referencedPRs(in: remote.repo) == [1, 2])
        _ = try await remote.worktrees.sweep(repo: remote.repo, keeping: [1], unless: { _ in false })
        #expect(try await remote.mirrors.referencedPRs(in: remote.repo) == [1])
        let mirror = remote.paths.mirror(for: remote.repo)
        #expect(try await remote.git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "refs/prpatrol/reviewed/1"]) == open)
    }

    @Test func onlyACommitIdCanBePinned() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": "1\n"])
        try await remote.commit("base")
        await #expect(throws: GitFailure.self) {
            try await remote.mirrors.pinReviewed(PRRef(repo: remote.repo, number: 1), sha: "--delete")
        }
    }
}

extension StateStore {
    /// Marks a pull request as reviewed at a head, as posting does.
    func markReviewedForTest(prKey: String, sha: String) async throws {
        guard var pr = try await pr(prKey) else { return }
        pr.lastReviewedSha = sha
        try await save(pr)
    }
}

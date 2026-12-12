import Foundation
import Testing
@testable import PRPatrolCore

private func file(_ threads: String) -> Data {
    Data("{\"schemaVersion\":1,\"threads\":[\(threads)]}".utf8)
}

private func entry(
    _ id: String = "T1", outcome: String = "fixed", commit: String? = "abc1234", reply: String = "Done, thanks."
) -> String {
    "{\"threadId\":\"\(id)\",\"outcome\":\"\(outcome)\",\"commitSha\":\(commit.map { "\"\($0)\"" } ?? "null"),\"reply\":\"\(reply)\"}"
}

@Suite struct AnswersFileTests {
    @Test func aWholeFileMakesOneEntryPerThreadWithTheCommitOfAFixedOneOnly() throws {
        let parsed = try PostFixAnswers.parse(
            file(entry("T1", commit: "ABC1234") + "," + entry("T2", outcome: "declined", commit: "deadbeef", reply: "It is by design.")),
            threads: ["T1", "T2"]
        )
        #expect(parsed.notes.isEmpty)
        #expect(parsed.entries == [
            PostFixAnswers.Entry(threadId: "T1", outcome: .fixed, commit: "abc1234", reply: "Done, thanks."),
            PostFixAnswers.Entry(threadId: "T2", outcome: .declined, commit: nil, reply: "It is by design."),
        ])
    }

    @Test func aFileThatIsNotWholeJSONOrNotOfTheShapeIsRefused() {
        for data in [
            Data("{\"schemaVersion\":1,\"threads\":[{\"threadId\":\"T1\",\"outc".utf8),
            Data("[]".utf8),
            Data("{\"schemaVersion\":2,\"threads\":[]}".utf8),
            Data("{\"schemaVersion\":1}".utf8),
            Data(repeating: 0x20, count: PostFixAnswers.fileLimit + 1),
        ] {
            #expect(throws: PostFixAnswers.Refused.self) { try PostFixAnswers.parse(data, threads: ["T1"]) }
        }
        #expect(throws: PostFixAnswers.Refused.self) { try PostFixAnswers.parse(Data(), threads: []) }
    }

    @Test func anEntryThatFailsIsSetAsideWithANoteAndTheRestStand() throws {
        let long = String(repeating: "x", count: PostFixAnswers.replyLimit + 1)
        let parsed = try PostFixAnswers.parse(
            file([
                entry("T1"),
                entry("TX"),
                entry("T2", outcome: "maybe"),
                entry("T3", reply: "  "),
                entry("T4", reply: long),
                entry("T5", commit: nil),
                entry("T6", commit: "not a sha"),
                entry("T1", reply: "Again."),
                "{\"outcome\":\"fixed\"}",
            ].joined(separator: ",")),
            threads: ["T1", "T2", "T3", "T4", "T5", "T6"]
        )
        #expect(parsed.entries.map(\.threadId) == ["T1"])
        #expect(parsed.entries.first?.reply == "Done, thanks.")
        #expect(parsed.notes.count == 8)
        #expect(parsed.notes.contains { $0.contains("TX isn't one of the open threads") })
        #expect(parsed.notes.contains { $0.contains("T5") && $0.contains("needs the commit") })
        #expect(parsed.notes.contains { $0.contains("T1 is listed twice") })
    }

    @Test func aDeclinedThreadNeedsNoCommit() throws {
        let parsed = try PostFixAnswers.parse(file(entry("T1", outcome: "declined", commit: nil)), threads: ["T1"])
        #expect(parsed.entries.map(\.outcome) == [.declined] && parsed.notes.isEmpty)
    }

    @Test func theNoticeSaysHowManyWaitOrWhyNoneDo() {
        #expect(PostFixAnswers.notice(.init(made: 1, notes: [], missing: false)) == "1 answer ready to post.")
        #expect(PostFixAnswers.notice(.init(made: 4, notes: ["T9 isn't one."], missing: false)) == "4 answers ready to post. T9 isn't one.")
        #expect(PostFixAnswers.notice(.init(made: 0, notes: [], missing: true)).hasPrefix("The session wrote no .prpatrol/answers.json"))
        #expect(PostFixAnswers.notice(.init(made: 0, notes: [], missing: false)) == "Nothing new to post from .prpatrol/answers.json.")
        #expect(PostFixAnswers.notice(.init(made: 0, notes: ["answers.json isn't valid JSON."], missing: false)) == "answers.json isn't valid JSON.")
    }
}

@Suite(.serialized) struct PostFixSweepTests {
    private struct World {
        let run: RunWorld
        let queue: HeldPosts

        init(prs: [Int] = [1]) async throws {
            run = try await RunWorld(prs: prs)
            queue = HeldPosts(state: run.state, handlers: [
                ResolutionAnswers(
                    paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github),
                    mirrors: run.remote.mirrors
                ),
            ])
        }

        func worktree(_ number: Int = 1) async throws -> URL {
            run.remote.paths.fixWorktree(for: try #require(try await run.state.pr(run.key(number))).ref)
        }

        /// What a fix session leaves in a pull request's worktree: the feedback it was given, and optionally its answers.
        func leave(
            _ number: Int = 1, answers: String?, threads: [(id: String, raisedBy: String)] = [("T1", "prpatrol")], modified: Date? = nil
        ) async throws {
            let directory = try await worktree(number)
            try FileManager.default.createDirectory(at: directory.appending(path: ".prpatrol/context"), withIntermediateDirectories: true)
            let feedback = FeedbackContext(threads: threads.map { thread in
                FeedbackContext.Thread(
                    threadId: thread.id, findingId: nil, raisedBy: thread.raisedBy, path: "a.txt", line: 1, isOutdated: false,
                    comments: [
                        FeedbackContext.Comment(author: thread.raisedBy == "prpatrol" ? "me" : thread.raisedBy, body: "Problem.", url: "u"),
                        FeedbackContext.Comment(author: "ana", body: "Why?", url: "u"),
                    ]
                )
            }, reviews: [], conversation: [])
            try JSONEncoder().encode(feedback).write(to: directory.appending(path: ".prpatrol/context/feedback.json"))
            let target = directory.appending(path: PostFixAnswers.path)
            try? FileManager.default.removeItem(at: target)
            if let answers {
                try Data(answers.utf8).write(to: target)
                if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path) }
            }
        }

        @discardableResult
        func session(
            _ id: String = "fix-1", kind: SessionKind = .fix, number: Int = 1, holding: [Int] = [], status: BranchSessionStatus = .ended,
            startedAgo: TimeInterval = 120
        ) async throws -> BranchSessionRecord {
            var record = BranchSessionRecord(
                id: id, prKey: run.key(number), prKeys: [run.key(number)] + holding.map { run.key($0) }, kind: kind, agent: .claude,
                sessionId: nil, model: "m", effort: "high", context: "default", worktrees: [], status: status,
                startedAt: Date().addingTimeInterval(-startedAgo)
            )
            if status != .running { record.endedAt = Date() }
            try await run.state.save(record)
            return record
        }

        func sweep(_ number: Int = 1) async -> PostFixAnswers.Result {
            await PostFixAnswers.sweep(prKey: run.key(number), state: run.state, paths: run.remote.paths, at: Date())
        }

        func items(_ number: Int = 1) async throws -> [HeldPostRecord] {
            try await run.state.heldPosts(prKey: run.key(number), kind: .resolution)
        }
    }

    @Test func aSessionsAnswersBecomeItemsThatAlwaysAskFirstAndASecondPassMakesNone() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(answers: String(decoding: file(entry("T1", commit: "abc1234")), as: UTF8.self))
        let result = await world.sweep()
        #expect(result.made == 1 && !result.missing && result.notes.isEmpty)
        let item = try #require(try await world.items().first)
        #expect(item.reason == .askFirst && item.threadId == "T1" && item.status == .waiting && item.runId == nil)
        let payload = try #require(ResolutionPayload(json: item.payload))
        #expect(payload.sessionID == "fix-1" && payload.outcome == .fixed && payload.commit == "abc1234" && payload.canResolve)
        #expect(payload.replyTo == "ana" && payload.path == "a.txt" && payload.line == 1)
        #expect(try await world.queue.waiting().map(\.text) == ["Fixed and resolve: reply to @ana on `a.txt:1`"])
        #expect(await world.sweep().made == 0)
        #expect(try await world.items().count == 1)
        #expect(PostFixAnswers.notice(result) == "1 answer ready to post.")
    }

    @Test func rowsSayWhatTheyWillDo() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(
            answers: String(decoding: file([entry("T1"), entry("T2"), entry("T3", outcome: "declined", commit: nil)].joined(separator: ",")), as: UTF8.self),
            threads: [("T1", "prpatrol"), ("T2", "ana"), ("T3", "me")]
        )
        _ = await world.sweep()
        #expect(try await world.queue.waiting().map(\.text).sorted() == [
            "Declined: reply to @ana on `a.txt:1`", "Fixed and resolve: reply to @ana on `a.txt:1`", "Fixed: reply to @ana on `a.txt:1`",
        ].sorted())
    }

    @Test func aSessionStillRunningIsLeftAloneSinceTheAgentMayBeWritingItAndAnInterruptedOneIsRead() async throws {
        let world = try await World()
        try await world.session(status: .running)
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        #expect(await world.sweep().made == 0)
        try await world.session(status: .interrupted)
        #expect(await world.sweep().made == 1)
    }

    @Test func aSessionThatWroteNothingSaysSo() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(answers: nil)
        let result = await world.sweep()
        #expect(result.made == 0 && result.missing)
        #expect(PostFixAnswers.notice(result).hasPrefix("The session wrote no .prpatrol/answers.json"))
        #expect(try await world.items().isEmpty)
    }

    @Test func aFileCutShortWritingDraftsNothingAndSaysWhy() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(answers: "{\"schemaVersion\":1,\"threads\":[{\"threadId\":\"T1\",\"outc")
        let result = await world.sweep()
        #expect(result.made == 0 && !result.missing)
        #expect(PostFixAnswers.notice(result).contains("isn't valid JSON"))
        #expect(try await world.items().isEmpty)
    }

    @Test func aContinuedSessionThatRewritesTheFileSupersedesItsWaitingItemsAndAPostedOneIsNotDraftedAgain() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(answers: String(decoding: file(entry("T1", reply: "First.") + "," + entry("T2", reply: "Other.")), as: UTF8.self), threads: [("T1", "prpatrol"), ("T2", "prpatrol")])
        _ = await world.sweep()
        let posted = try #require(try await world.items().first { $0.threadId == "T2" })
        try await world.run.state.markHeldPostPosted(id: try #require(posted.id), at: Date())

        // The same session is continued and writes the file again.
        try await world.leave(answers: String(decoding: file(entry("T1", reply: "Second.") + "," + entry("T2", reply: "Changed my mind.")), as: UTF8.self), threads: [("T1", "prpatrol"), ("T2", "prpatrol")])
        #expect(await world.sweep().made == 1)
        let all = try await world.items()
        #expect(all.filter { $0.threadId == "T1" }.map(\.status) == [.superseded, .waiting])
        #expect(ResolutionPayload(json: all.last { $0.threadId == "T1" }?.payload)?.drafted == "Second.")
        #expect(all.filter { $0.threadId == "T2" }.map(\.status) == [.posted])
        // And once more, with nothing changed.
        #expect(await world.sweep().made == 0)
    }

    @Test func aItemTheUserClosedIsNotMadeAgainForTheSameAnswer() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        _ = await world.sweep()
        try await world.run.state.settleHeldPost(id: try #require(try await world.items().first?.id), as: .closed, at: Date())
        #expect(await world.sweep().made == 0)
        #expect(try await world.items().map(\.status) == [.closed])
    }

    @Test func theFileBelongsToTheNewestSessionThatBeganBeforeItWasWritten() async throws {
        let world = try await World()
        try await world.session("fix-1", startedAgo: 1_000)
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self), modified: Date().addingTimeInterval(-500))
        // A later session began and has written nothing.
        try await world.session("fix-2", startedAgo: 100)
        #expect(await world.sweep().made == 1)
        #expect(ResolutionPayload(json: try await world.items().first?.payload)?.sessionID == "fix-1")
    }

    @Test func aFileWrittenBeforeAnySessionBeganBelongsToNone() async throws {
        let world = try await World()
        try await world.session(startedAgo: 100)
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self), modified: Date().addingTimeInterval(-500))
        #expect(await world.sweep().made == 0)
    }

    @Test func aFixStackSessionAnswersEachOfItsPullRequestsFromThatOnesWorktree() async throws {
        let world = try await World(prs: [1, 2])
        try await world.session("fixstack-1", kind: .fixStack, number: 1, holding: [2])
        try await world.leave(1, answers: String(decoding: file(entry("T1")), as: UTF8.self))
        try await world.leave(2, answers: String(decoding: file(entry("T2", outcome: "declined", commit: nil)), as: UTF8.self), threads: [("T2", "prpatrol")])
        let session = try #require(try await world.run.state.branchSession("fixstack-1"))
        let result = await PostFixAnswers.sweep(session: session, state: world.run.state, paths: world.run.remote.paths, at: Date())
        #expect(result.made == 2)
        #expect(try await world.items(1).map(\.threadId) == ["T1"])
        #expect(try await world.items(2).map(\.threadId) == ["T2"])
        #expect(await PostFixAnswers.sweepAll(state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
    }

    @Test func aSessionOfAnotherKindMakesNoAnswers() async throws {
        let world = try await World()
        let rebase = try await world.session("rebase-1", kind: .rebase)
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        #expect(await PostFixAnswers.sweep(session: rebase, state: world.run.state, paths: world.run.remote.paths, at: Date()).made == 0)
        #expect(await world.sweep().made == 0)
    }

    @Test func aThreadIsResolvedOnlyWhereItIsPRPatrolsOrTheUsers() async throws {
        let world = try await World()
        try await world.run.github.set(viewer: "me")
        try await world.run.state.save(RepoRecord(key: world.run.remote.repo.key, host: world.run.remote.repo.host, name: world.run.remote.repo.fullName, viewerLogin: "me"))
        try await world.session()
        try await world.leave(
            answers: String(decoding: file([entry("T1"), entry("T2"), entry("T3")].joined(separator: ",")), as: UTF8.self),
            threads: [("T1", "prpatrol"), ("T2", "me"), ("T3", "ana")]
        )
        _ = await world.sweep()
        let can = try await world.items().compactMap { item in ResolutionPayload(json: item.payload).map { (item.threadId ?? "", $0.canResolve) } }
        #expect(can.sorted { $0.0 < $1.0 }.map(\.1) == [true, true, false])
    }

    @Test func nothingIsMadeForAPullRequestThatIsClosed() async throws {
        let world = try await World()
        try await world.session()
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        try await world.run.state.modifyPR(world.run.key()) { $0.state = .merged }
        #expect(await world.sweep().made == 0)
    }

    @Test func theNewerOfARunsAnswerAndAFixSessionsAnswerToAThreadIsTheOneThatWaits() async throws {
        let world = try await World()
        try await world.session(startedAgo: 120)
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        _ = await world.sweep()
        let counter = HeldPostRecord(
            prKey: world.run.key(), kind: .reply, runId: "r-later", reason: .askFirst, headSha: "h", createdAt: Date(), threadId: "T1", payload: "{}"
        )
        // A run that began before the session: its answer is the older, and isn't made.
        #expect(try await world.run.state.insertAnswer(counter, runStartedAt: Date().addingTimeInterval(-600), at: Date()) == nil)
        #expect(try await world.items().map(\.status) == [.waiting])
        // A run that began after it: the fix answer is superseded by it.
        #expect(try await world.run.state.insertAnswer(counter, runStartedAt: Date(), at: Date()) != nil)
        #expect(try await world.items().map(\.status) == [.superseded])
        #expect(try await world.run.state.heldPosts(prKey: world.run.key(), kind: .reply, threadId: "T1").map(\.status) == [.waiting])
    }

    @Test func anAnswerThatWasSupersededByANewerOneIsNotMadeAgainBySweepingAgain() async throws {
        let world = try await World()
        try await world.session(startedAgo: 120)
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        _ = await world.sweep()
        // A later run answered the thread, which superseded the session's answer.
        var run = RunRecord(
            id: "r-later", prKey: world.run.key(), harnessId: "h", agent: .claude, mode: .headless, effort: "default", context: "default",
            postMode: .comment, status: .posted, startedAt: Date(), headSha: "h"
        )
        run.trigger = .autopilot
        try await world.run.state.save(run)
        let counter = HeldPostRecord(
            prKey: world.run.key(), kind: .reply, runId: "r-later", reason: .askFirst, headSha: "h", createdAt: Date(), threadId: "T1", payload: "{}"
        )
        #expect(try await world.run.state.insertAnswer(counter, runStartedAt: run.startedAt, at: Date()) != nil)
        #expect(try await world.items().map(\.status) == [.superseded])
        // Starting again must not bring the session's answer back, over the newer one.
        #expect(await world.sweep().made == 0)
        #expect(await PostFixAnswers.sweepAll(state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
        #expect(try await world.items().map(\.status) == [.superseded])
        #expect(try await world.run.state.heldPosts(prKey: world.run.key(), kind: .reply, threadId: "T1").map(\.status) == [.waiting])
    }

    @Test func aFixAnswerMakesAWaitingCounterOrConcessionForTheThreadObsolete() async throws {
        let world = try await World()
        try await world.session()
        _ = try await world.run.state.insert(HeldPostRecord(
            prKey: world.run.key(), kind: .reply, runId: "r1", reason: .askFirst, headSha: "h", createdAt: Date(), threadId: "T1", payload: "{}"
        ))
        try await world.leave(answers: String(decoding: file(entry()), as: UTF8.self))
        _ = await world.sweep()
        #expect(try await world.run.state.heldPosts(prKey: world.run.key(), kind: .reply, threadId: "T1").map(\.status) == [.superseded])
    }
}

@Suite(.serialized) struct ResolutionPostingTests {
    private struct World {
        let run: RunWorld
        let queue: HeldPosts
        let head: String

        init() async throws {
            run = try await RunWorld()
            queue = HeldPosts(state: run.state, handlers: [
                ResolutionAnswers(
                    paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github),
                    mirrors: run.remote.mirrors
                ),
            ])
            head = try #require(try await run.state.pr(run.key())).headSha
            try await run.state.save(BranchSessionRecord(
                id: "fix-1", prKey: run.key(), prKeys: [run.key()], kind: .fix, agent: .claude, sessionId: nil, model: "m", effort: "high",
                context: "default", worktrees: [], status: .ended, startedAt: Date().addingTimeInterval(-600)
            ))
            let marker = Marker(runID: "r0", findingID: "F1", fingerprint: "fp1").text
            let detail = PullRequestDetail(number: 1, threads: [ReviewThread(id: "T1", path: "a.txt", line: 1, comments: [
                ThreadComment(id: "c1", databaseId: 501, author: "me", body: "**high** Something is wrong\n\n" + marker, createdAt: Date().addingTimeInterval(-3_000)),
                ThreadComment(id: "c2", databaseId: 502, author: "ana", body: "Why?", createdAt: Date().addingTimeInterval(-2_000)),
            ])])
            await run.github.set(detail: detail)
            try await run.state.modifyPR(run.key()) { $0.detail = detail }
        }

        /// The item a session's answer makes, as the sweep would have.
        @discardableResult
        func item(
            outcome: PostFixAnswers.Outcome = .fixed, commit: String? = nil, canResolve: Bool = true, drafted: String = "Done, thanks."
        ) async throws -> Int64 {
            let payload = ResolutionPayload(
                sessionID: "fix-1", outcome: outcome, commit: outcome == .fixed ? commit ?? head : nil, drafted: drafted,
                path: "a.txt", line: 1, replyTo: "ana", canResolve: canResolve
            )
            let record = HeldPostRecord(
                prKey: run.key(), kind: .resolution, runId: nil, reason: .askFirst, headSha: head, createdAt: Date(), threadId: "T1",
                payload: payload.json
            )
            return try #require(try await run.state.insertResolution(record, sessionStartedAt: Date().addingTimeInterval(-600), at: Date()).flatMap(\.id))
        }

        func row(_ id: Int64) async throws -> HeldPostRecord { try #require(try await run.state.heldPost(id: id)) }
    }

    @Test func aFixedAnswerRepliesToTheThreadsFirstCommentWithTheCommitAndResolvesIt() async throws {
        let world = try await World()
        let id = try await world.item()
        try await world.queue.post(id: id)
        let replies = await world.run.github.replies
        #expect(replies.count == 1 && replies[0].comment == 501)
        #expect(replies[0].body.hasPrefix("✅ Fixed in \(shortSHA(world.head)): Done, thanks."))
        #expect(Marker.all(replies[0].body).contains(Marker(runID: "fix-1", findingID: "resolution", fingerprint: "T1")))
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.row(id).status == .posted)
        #expect(ResolutionPayload(json: try await world.row(id).payload)?.attempt?.ended == true)
    }

    @Test(arguments: [PostFixAnswers.Outcome.fixed, .declined])
    func anAnswerThatWouldLoadAnImageSaysSoInItsPreview(outcome: PostFixAnswers.Outcome) async throws {
        let world = try await World()
        let id = try await world.item(outcome: outcome, drafted: missedByTheSafeguards)
        #expect(try await world.queue.preview(id: id).safeguards.wouldLoad == ["evil.test"])
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.count == 1)
    }

    @Test func aDeclinedAnswerRepliesAsWrittenAndLeavesTheThreadOpen() async throws {
        let world = try await World()
        let id = try await world.item(outcome: .declined, drafted: "That is by design.")
        try await world.queue.post(id: id)
        let reply = try #require(await world.run.github.replies.first)
        #expect(reply.body.hasPrefix("That is by design.") && !reply.body.contains("Fixed in"))
        #expect(await world.run.github.resolved.isEmpty)
    }

    @Test func aThreadThatIsNotPRPatrolsOrTheUsersIsRepliedToButNotResolved() async throws {
        let world = try await World()
        let id = try await world.item(canResolve: false)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.count == 1)
        #expect(await world.run.github.resolved.isEmpty)
    }

    @Test func aCommitThatIsNotPushedIsNeverPostedWhateverTheUserSays() async throws {
        let world = try await World()
        let id = try await world.item(commit: "deadbeef1234")
        let preview = try await world.queue.preview(id: id)
        guard case .moved(let why) = preview.headCheck else {
            Issue.record("not held back: \(preview.headCheck)")
            return
        }
        #expect(why.hasPrefix("Not pushed yet: deadbee isn't on the pull request's branch on GitHub."))
        #expect(!preview.canPostAnyway)
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: id) }
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: id, allowMovedHead: true) }
        #expect(await world.run.github.replies.isEmpty)
        #expect(try await world.row(id).status == .waiting)
        let all = await world.queue.postAll()
        #expect(all.posted == 0 && all.left.count == 1 && all.left[0].contains("Not pushed yet"))
    }

    @Test func aPushedCommitPassesAndADeclinedAnswerNeedsNone() async throws {
        let world = try await World()
        let pushed = try await world.queue.preview(id: try await world.item())
        #expect(pushed.headCheck == .current && pushed.canPostAnyway)
        #expect(try await world.queue.preview(id: try await world.item(outcome: .declined)).headCheck == .current)
    }

    @Test func thePreviewShowsTheThreadAndWhatWillBeSentAndAnEditIsWhatIsSent() async throws {
        let world = try await World()
        let id = try await world.item()
        let preview = try await world.queue.preview(id: id)
        #expect(preview.context?.contains("@ana wrote:\nWhy?") == true)
        #expect(preview.drafted == "Done, thanks." && !preview.isEdited && preview.text.contains("✅ Fixed in"))
        try await world.queue.edit(id: id, body: "Fixed, @ana: see the new guard.")
        #expect(try await world.queue.preview(id: id).text.contains("Fixed, @ana: see the new guard."))
        try await world.run.config.update { $0.review.allowMentions = false }
        let edited = try await world.queue.preview(id: id)
        #expect(edited.isEdited && edited.text.contains("Fixed, @\u{200B}ana: see the new guard.") && edited.safeguards.mentions == 1)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.first?.body.contains("see the new guard.") == true)
    }

    @Test func anItemIsEditableAndCanBeClosedUnsentAndTheThreadShowsTheUsersWordsOrElseTheDraft() async throws {
        let world = try await World()
        let id = try await world.item()
        let listed = try #require(try await world.queue.waiting().first)
        #expect(listed.isEditable)
        #expect(listed.record.answerText == "Done, thanks.")
        try await world.queue.edit(id: id, body: "Fixed it.")
        #expect(try await world.row(id).answerText == "Fixed it.")
        #expect(try await world.queue.close(id: id))
        #expect(try await world.row(id).status == .closed)
        #expect(await world.run.github.replies.isEmpty)
        // Closed already: nothing more to close.
        #expect(try await world.queue.close(id: id) == false)
    }

    @Test func aReplyThatAlreadyLandedIsNotSentAgainButTheThreadIsStillResolved() async throws {
        let world = try await World()
        let id = try await world.item()
        let text = try await world.queue.preview(id: id).text
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: text))
        await world.run.github.set(detail: detail)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.row(id).status == .posted)
    }

    @Test func aPostThatFailsHalfwayKeepsWhatLandedAndPostingAgainFinishesWithoutASecondReply() async throws {
        let world = try await World()
        let id = try await world.item()
        await world.run.github.set(resolveError: .validationFailed("no"))
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: id) }
        #expect(await world.run.github.replies.count == 1)
        let row = try await world.row(id)
        #expect(row.status == .waiting && row.detail == "Replied; not resolved yet")
        #expect(ResolutionPayload(json: row.payload)?.attempt?.done == [.reply])
        // It failed, it wasn't cut short: a restart has nothing to read back and no quit to report.
        #expect(await world.queue.recoverInterrupted().isEmpty)

        // A poll in between must not take the reply for the user's own, typed by hand.
        let detail = try #require(await world.run.github.detail(1))
        await AnswerPlanner.settle(prKey: world.run.key(), detail: detail, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.row(id).status == .waiting)

        await world.run.github.set(resolveError: nil)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.count == 1)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.row(id).status == .posted)
    }

    @Test func aThreadThatLeftThePullRequestCantBePostedTo() async throws {
        let world = try await World()
        let id = try await world.item()
        await world.run.github.set(detail: PullRequestDetail(number: 1, threads: []))
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: id) }
        #expect(await world.run.github.replies.isEmpty)
    }

    // MARK: A quit in the middle

    private func cutShort(_ world: World, _ id: Int64) async throws {
        var row = try await world.row(id)
        var payload = try #require(ResolutionPayload(json: row.payload))
        payload.attempt = ResolutionPayload.Attempt(startedAt: Date(), steps: payload.steps, done: [], ended: false)
        row.payload = payload.json
        try await world.run.state.update(row)
    }

    @Test func aRowWhosePostWasCutShortIsReadBackAtStartAndSaysWhatLanded() async throws {
        let world = try await World()
        let id = try await world.item()
        try await cutShort(world, id)
        let text = try await world.queue.preview(id: id).text
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: text))
        await world.run.github.set(detail: detail)
        let found = await world.queue.recoverInterrupted()
        #expect(found.count == 1 && found[0].note.contains("Replied; not resolved yet") && found[0].note.contains("Post finishes it"))
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved.isEmpty)
        #expect(await world.queue.recoverInterrupted().isEmpty)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved == ["T1"])
    }

    @Test func aRowWhosePostReachedGitHubWholeIsRecordedAsPostedAndOneThatNeverBeganIsLeftForAClick() async throws {
        let world = try await World()
        let whole = try await world.item()
        try await cutShort(world, whole)
        let text = try await world.queue.preview(id: whole).text
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: text))
        detail.threads[0].isResolved = true
        await world.run.github.set(detail: detail)
        let found = await world.queue.recoverInterrupted()
        #expect(found.first?.note.contains("recorded as posted") == true)
        #expect(try await world.row(whole).status == .posted)

        let none = try await World()
        let id = try await none.item()
        try await cutShort(none, id)
        #expect(await none.queue.recoverInterrupted().first?.note.contains("before anything reached GitHub") == true)
        #expect(try await none.row(id).status == .waiting)
        #expect(await none.run.github.replies.isEmpty)
    }

    // MARK: Closing

    @Test func anItemIsClosedWhenTheThreadIsResolvedOrTheUserRepliesByHandAfterItWasMade() async throws {
        let resolved = try await World()
        let first = try await resolved.item()
        var detail = try #require(await resolved.run.github.detail(1))
        detail.threads[0].isResolved = true
        await AnswerPlanner.settle(prKey: resolved.run.key(), detail: detail, viewer: "me", state: resolved.run.state, at: Date())
        #expect(try await resolved.row(first).status == .closed)

        let byHand = try await World()
        let second = try await byHand.item()
        var typed = try #require(await byHand.run.github.detail(1))
        typed.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: "I'll do it.", createdAt: Date().addingTimeInterval(60)))
        await AnswerPlanner.settle(prKey: byHand.run.key(), detail: typed, viewer: "me", state: byHand.run.state, at: Date())
        #expect(try await byHand.row(second).status == .closed)
    }

    @Test func theUsersEarlierCommentOrABotsOrTheSameAnswerSentIsNotTheUserReplyingByHand() async throws {
        let world = try await World()
        let id = try await world.item()
        // PR Patrol's own finding is the user's comment, and was there first.
        let detail = try #require(await world.run.github.detail(1))
        var onlyOwn = detail
        onlyOwn.threads[0].comments.removeLast()
        await AnswerPlanner.settle(prKey: world.run.key(), detail: onlyOwn, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.row(id).status == .waiting)

        var bot = detail
        bot.threads[0].comments.append(ThreadComment(id: "cb", databaseId: 510, author: "github-actions", body: "CI", createdAt: Date().addingTimeInterval(60), isBot: true))
        await AnswerPlanner.settle(prKey: world.run.key(), detail: bot, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.row(id).status == .waiting)
    }
}

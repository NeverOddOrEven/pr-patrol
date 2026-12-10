import Foundation
import Testing
@testable import PRPatrolCore

private func comment(_ id: String, _ author: String, bot: Bool = false) -> ThreadComment {
    ThreadComment(id: id, author: author, body: "text \(id)", isBot: bot)
}

private func run(_ id: String, status: RunStatus = .finished, asked: [String: String]? = nil) -> RunRecord {
    var record = RunRecord(
        id: id, prKey: "github.com/o/r#1", harnessId: "h", agent: .claude, mode: .headless, effort: "high", context: "default",
        postMode: .comment, status: status, startedAt: Date(), headSha: "abc"
    )
    record.repliesAsked = asked
    return record
}

@Suite struct ThreadRoundsTests {
    @Test func aRunOfCommentsByOthersAnsweredByTheUserIsOneRound() {
        let comments = [
            comment("c1", "me"), comment("c2", "ana"), comment("c3", "ana"), comment("c4", "ben"), comment("c5", "me"),
        ]
        #expect(ThreadRounds.count(comments, viewer: "me") == 1)
        #expect(ThreadRounds.count(comments + [comment("c6", "ana"), comment("c7", "me")], viewer: "me") == 2)
    }

    @Test func aReplyNobodyAnsweredIsNotARoundYet() {
        #expect(ThreadRounds.count([comment("c1", "me"), comment("c2", "ana")], viewer: "me") == 0)
        #expect(ThreadRounds.count([comment("c1", "me")], viewer: "me") == 0)
        #expect(ThreadRounds.count([], viewer: "me") == 0)
    }

    @Test func botsAreSkippedAndTheLoginIsComparedWithoutCase() {
        let comments = [
            comment("c1", "Me"), comment("c2", "github-actions", bot: true), comment("c3", "ana"),
            comment("c4", "github-actions", bot: true), comment("c5", "me"),
        ]
        #expect(ThreadRounds.count(comments, viewer: "ME") == 1)
        // A bot between the user's two comments isn't someone who spoke.
        #expect(ThreadRounds.count([comment("c1", "me"), comment("c2", "ci", bot: true), comment("c3", "me")], viewer: "me") == 0)
    }

    @Test func aWaitingReplyIsTheLastWordOfAPerson() {
        let comments = [comment("c1", "me"), comment("c2", "ana")]
        let standing = ThreadRounds.standing(of: comments, viewer: "me", answeredUpTo: nil, limit: 2)
        #expect(standing.waiting)
        #expect(standing.reply?.id == "c2")
        #expect(!standing.talkToAuthor)
        #expect(standing.rounds == 0)
    }

    @Test func aBotAfterTheReplyDoesNotHideItAndAloneIsNotOne() {
        let hidden = [comment("c1", "me"), comment("c2", "ana"), comment("c3", "ci", bot: true)]
        #expect(ThreadRounds.standing(of: hidden, viewer: "me", answeredUpTo: nil, limit: 2).reply?.id == "c2")
        let alone = [comment("c1", "me"), comment("c2", "ci", bot: true)]
        let standing = ThreadRounds.standing(of: alone, viewer: "me", answeredUpTo: nil, limit: 2)
        #expect(standing.reply == nil && !standing.waiting)
    }

    @Test func nothingWaitsOnceTheUserHasTheLastWord() {
        let comments = [comment("c1", "me"), comment("c2", "ana"), comment("c3", "me")]
        let standing = ThreadRounds.standing(of: comments, viewer: "me", answeredUpTo: nil, limit: 2)
        #expect(!standing.waiting && standing.reply == nil)
        #expect(standing.rounds == 1)
    }

    @Test func aReplyAnAttemptWasAskedAboutDoesNotWaitAgainButANewerOneDoes() {
        let comments = [comment("c1", "me"), comment("c2", "ana")]
        #expect(!ThreadRounds.standing(of: comments, viewer: "me", answeredUpTo: "c2", limit: 2).waiting)
        let more = comments + [comment("c3", "ana")]
        #expect(ThreadRounds.standing(of: more, viewer: "me", answeredUpTo: "c2", limit: 2).waiting)
        // An id that is no longer in the thread counts for nothing.
        #expect(ThreadRounds.standing(of: comments, viewer: "me", answeredUpTo: "gone", limit: 2).waiting)
    }

    @Test func atTheLimitTheRowSaysTalkToTheAuthorInsteadOfWaiting() {
        let comments = [
            comment("c1", "me"), comment("c2", "ana"), comment("c3", "me"), comment("c4", "ana"), comment("c5", "me"), comment("c6", "ana"),
        ]
        let standing = ThreadRounds.standing(of: comments, viewer: "me", answeredUpTo: nil, limit: 2)
        #expect(standing.rounds == 2)
        #expect(standing.talkToAuthor && !standing.waiting)
        let looser = ThreadRounds.standing(of: comments, viewer: "me", answeredUpTo: nil, limit: 3)
        #expect(looser.waiting && !looser.talkToAuthor)
    }

    @Test func answeredUpToIsTheNewestCommentByPlaceNotById() {
        let thread = ReviewThread(id: "T", comments: [comment("z9", "me"), comment("a1", "ana"), comment("m5", "ana")])
        let runs = [run("r1", asked: ["T": "a1"]), run("r2", asked: ["T": "m5"])]
        #expect(ThreadRounds.answeredUpTo(runs: runs, threads: [thread]) == ["T": "m5"])
        #expect(ThreadRounds.answeredUpTo(runs: [run("r1", asked: ["T": "a1"])], threads: [thread]) == ["T": "a1"])
    }

    @Test func aRunCutShortByAQuitIsNotAnAttemptButAFailedOneIs() {
        let thread = ReviewThread(id: "T", comments: [comment("c1", "me"), comment("c2", "ana")])
        #expect(ThreadRounds.answeredUpTo(runs: [run("r1", status: .interrupted, asked: ["T": "c2"])], threads: [thread]).isEmpty)
        #expect(ThreadRounds.answeredUpTo(runs: [run("r1", status: .failed, asked: ["T": "c2"])], threads: [thread]) == ["T": "c2"])
        #expect(ThreadRounds.answeredUpTo(runs: [run("r1", status: .cancelled, asked: ["T": "c2"])], threads: [thread]) == ["T": "c2"])
    }

    @Test func aCommentThatLeftTheThreadAndAThreadThatLeftCountForNothing() {
        let thread = ReviewThread(id: "T", comments: [comment("c1", "me")])
        let runs = [run("r1", asked: ["T": "deleted", "U": "c9"])]
        #expect(ThreadRounds.answeredUpTo(runs: runs, threads: [thread]).isEmpty)
        #expect(ThreadRounds.answeredUpTo(runs: [run("r2")], threads: [thread]).isEmpty)
    }
}

@Suite struct ThreadContextAnswerTests {
    private let marker = "\n\n" + Marker(runID: "r1", findingID: "F1", fingerprint: "fp").text

    private func detail(_ threads: [ReviewThread]) -> PullRequestDetail { PullRequestDetail(number: 1, threads: threads) }

    @Test func onlyAnOpenPRPatrolThreadWithAReplyWaits() throws {
        let ours = ReviewThread(id: "T1", comments: [comment("c1", "me"), comment("c2", "ana")])
        let someonesElse = ReviewThread(id: "T2", comments: [comment("d1", "ben"), comment("d2", "ana")])
        let resolved = ReviewThread(id: "T3", isResolved: true, comments: [comment("e1", "me"), comment("e2", "ana")])
        let tracked = [
            ThreadRecord(threadId: "T1", prKey: "k", origin: .prpatrol, isResolved: false),
            ThreadRecord(threadId: "T2", prKey: "k", origin: .mention, isResolved: false),
            ThreadRecord(threadId: "T3", prKey: "k", origin: .prpatrol, isResolved: true),
        ]
        let list = ThreadContext.list(
            detail: detail([ours, someonesElse, resolved]), tracked: tracked, viewer: "me", answering: .init()
        )
        let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.threadId, $0) })
        #expect(byID["T1"]?.awaitingAnswer == true)
        #expect(byID["T1"]?.replyCommentId == "c2")
        #expect(byID["T2"]?.awaitingAnswer == false)
        #expect(byID["T3"]?.awaitingAnswer == false)
    }

    @Test func nothingWaitsOnTheUsersOwnPullRequest() {
        let ours = ReviewThread(id: "T1", comments: [comment("c1", "me"), comment("c2", "ana")])
        let tracked = [ThreadRecord(threadId: "T1", prKey: "k", origin: .prpatrol, isResolved: false)]
        let list = ThreadContext.list(detail: detail([ours]), tracked: tracked, viewer: "me", answering: nil)
        #expect(list.first?.awaitingAnswer == false)
        #expect(list.first?.rounds == 0)
    }

    @Test func aThreadPostedSinceTheLastPollIsRecognisedFromItsMarker() {
        var first = comment("c1", "me")
        first.body = "Finding." + marker
        let thread = ReviewThread(id: "T1", comments: [first, comment("c2", "ana")])
        let list = ThreadContext.list(detail: detail([thread]), tracked: [], viewer: "me", answering: .init())
        #expect(list.first?.awaitingAnswer == true)
        #expect(list.first?.findingId == "F1")
    }

    @Test func theLimitAndTheAnsweredCommentComeFromTheCaller() {
        let comments = [comment("c1", "me"), comment("c2", "ana"), comment("c3", "me"), comment("c4", "ana")]
        let tracked = [ThreadRecord(threadId: "T1", prKey: "k", origin: .prpatrol, isResolved: false)]
        let thread = ReviewThread(id: "T1", comments: comments)
        let limited = ThreadContext.list(detail: detail([thread]), tracked: tracked, viewer: "me", answering: .init(limit: 1))
        #expect(limited.first?.talkToAuthor == true && limited.first?.awaitingAnswer == false)
        let answered = ThreadContext.list(
            detail: detail([thread]), tracked: tracked, viewer: "me", answering: .init(answeredUpTo: ["T1": "c4"])
        )
        #expect(answered.first?.awaitingAnswer == false && answered.first?.talkToAuthor == false)
    }

    @Test func theFileCarriesTheFieldsButNotTheCommentId() throws {
        let thread = ReviewThread(id: "T1", comments: [comment("c1", "me"), comment("c2", "ci", bot: true), comment("c3", "ana")])
        let tracked = [ThreadRecord(threadId: "T1", prKey: "k", origin: .prpatrol, isResolved: false)]
        let list = ThreadContext.list(detail: detail([thread]), tracked: tracked, viewer: "me", answering: .init())
        let object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(list)) as? [[String: Any]]
        ).first
        #expect(object?["awaitingAnswer"] as? Bool == true)
        #expect(object?["rounds"] as? Int == 0)
        #expect(object?["talkToAuthor"] as? Bool == false)
        #expect(object?["replyCommentId"] == nil)
        let comments = object?["comments"] as? [[String: Any]]
        #expect(comments?.map { $0["isBot"] as? Bool } == [false, true, false])
    }

    @Test func aFileWrittenBeforeTheseFieldsStillReads() throws {
        let old = #"[{"threadId":"T","origin":"prpatrol","path":"a","isResolved":false,"isOutdated":false,"comments":[{"author":"me","body":"b"}]}]"#
        let list = try JSONDecoder().decode([ThreadContext].self, from: Data(old.utf8))
        #expect(list.first?.awaitingAnswer == false && list.first?.rounds == 0 && list.first?.comments.first?.isBot == false)
    }
}

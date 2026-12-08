import Foundation
import Testing
@testable import PRPatrolCore

/// A kind that posts into a list, and whose head check fails for the heads named.
private actor FakeKind: HeldPostKindHandler {
    nonisolated let kind = HeldPostKind.splitProposal
    let movedHeads: Set<String>
    let delay: Duration?
    var posted: [Int64] = []

    init(movedHeads: Set<String> = [], delay: Duration? = nil) {
        self.movedHeads = movedHeads
        self.delay = delay
    }

    nonisolated func rowText(_ item: HeldPostRecord) async -> String { "Item \(item.headSha)" }

    func preview(_ item: HeldPostRecord) async throws -> HeldPostPreview {
        HeldPostPreview(text: "body \(item.headSha)", headCheck: movedHeads.contains(item.headSha) ? .moved("It moved.") : .current)
    }

    func post(_ item: HeldPostRecord, allowMovedHead: Bool) async throws {
        if movedHeads.contains(item.headSha), !allowMovedHead { throw HeldPostError("It moved.", moved: true) }
        if item.headSha == "broken" { throw HeldPostError("GitHub said no.") }
        if let delay { try await Task.sleep(for: delay) }
        posted.append(item.id ?? 0)
    }
}

@Suite struct HeldPostsTests {
    private let start = Date(timeIntervalSince1970: 2_000_000)

    private func hold(_ state: StateStore, pr: String = "k", head: String, run: String? = "r", minute: Double = 0) async throws -> HeldPostRecord {
        try await state.insert(HeldPostRecord(
            prKey: pr, kind: .splitProposal, runId: run, reason: .askFirst, headSha: head, createdAt: start.addingTimeInterval(minute * 60)
        ))
    }

    @Test func itemsWaitUntilPostedAndAreListedOldestFirst() async throws {
        let state = try StateStore()
        let kind = FakeKind()
        let queue = HeldPosts(state: state, handlers: [kind], now: { [start] in start })
        let second = try await hold(state, head: "b", minute: 2)
        let first = try #require(try await hold(state, head: "a", minute: 1).id)
        #expect(try await queue.waiting().map(\.text) == ["Item a", "Item b"])
        #expect(try await queue.preview(id: first) == HeldPostPreview(text: "body a", headCheck: .current))

        try await queue.post(id: first)
        #expect(await kind.posted == [first])
        #expect(try await queue.waiting().map(\.record.id) == [second.id])
        let settled = try #require(try await state.heldPost(id: first))
        #expect(settled.status == .posted && settled.settledAt == start)
        // Settled once: posting it again is refused.
        await #expect(throws: HeldPostError.self) { try await queue.post(id: first) }
    }

    @Test func aMovedItemIsPostedOnlyWhenAskedAndPostAllLeavesIt() async throws {
        let state = try StateStore()
        let kind = FakeKind(movedHeads: ["old"])
        let queue = HeldPosts(state: state, handlers: [kind])
        let moved = try #require(try await hold(state, pr: "k1", head: "old").id)
        _ = try await hold(state, pr: "k2", head: "new")
        _ = try await hold(state, pr: "k3", head: "broken")

        let result = await queue.postAll()
        #expect(result.posted == 1)
        #expect(result.left == ["Item old (It moved.)"])
        #expect(result.failed == ["Item broken: GitHub said no."])
        #expect(result.summary == "Posted 1. Left 1 for you: Item old (It moved.) 1 failed: Item broken: GitHub said no.")
        #expect(try await queue.waiting().map(\.record.prKey) == ["k1", "k3"])

        try await queue.post(id: moved, allowMovedHead: true)
        #expect(try await queue.waiting().map(\.record.prKey) == ["k3"])
    }

    @Test func aLaterItemReplacesTheWaitingOnesAndDeletingTheRunClosesItsOwn() async throws {
        let state = try StateStore()
        let queue = HeldPosts(state: state, handlers: [FakeKind()])
        let old = try #require(try await hold(state, head: "a").id)
        try await state.settleHeldPosts(prKey: "k", kind: .splitProposal, as: .superseded, at: start)
        _ = try await hold(state, head: "b", run: "r2")
        #expect(try await state.heldPost(id: old)?.status == .superseded)
        // Settling again changes nothing.
        #expect(try await state.settleHeldPost(id: old, as: .posted, at: start) == false)

        var run = RunRecord(id: "r2", prKey: "k", harnessId: "h", agent: .claude, mode: .headless, status: .finished, startedAt: start, headSha: "b")
        run.brief = true
        try await state.save(run)
        try await state.deleteRun("r2")
        #expect(try await queue.waiting().isEmpty)
        #expect(try await state.heldPosts(prKey: "k", kind: .splitProposal).map(\.status) == [.superseded, .closed])
    }

    @Test func anItemBeingPostedIsntPostedAgainMeanwhile() async throws {
        let state = try StateStore()
        let kind = FakeKind(delay: .milliseconds(300))
        let queue = HeldPosts(state: state, handlers: [kind])
        let id = try #require(try await hold(state, head: "a").id)
        async let first: Void = queue.post(id: id)
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: HeldPostError.self) { try await queue.post(id: id) }
        try await first
        #expect(await kind.posted == [id])
    }

    @Test func anItemOfAKindNotKnownHereIsNotListed() async throws {
        let state = try StateStore()
        _ = try await hold(state, head: "a")
        #expect(try await HeldPosts(state: state).waiting().isEmpty)
    }
}

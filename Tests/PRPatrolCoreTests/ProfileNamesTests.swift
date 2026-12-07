import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct ProfileNamesTests {
    @Test func looksEachLoginUpAtMostWeekly() async throws {
        let store = try StateStore()
        let github = MockGitHub()
        await github.set(names: ["alice": "Alice Liddell"])
        let names = ProfileNames(store: store)
        let start = Date(timeIntervalSince1970: 1_000_000)

        let first = try await names.refresh(["Alice", "bob"], host: "GitHub.com", client: github, now: start)
        #expect(first == .init(names: ["alice": "Alice Liddell"], unanswered: []))
        #expect(await github.nameRequests == [["alice", "bob"]])
        // Bob has no name, and is remembered as such until a week has passed.
        _ = try await names.refresh(["alice", "bob"], host: "github.com", client: github, now: start.addingTimeInterval(86_400))
        #expect(await github.nameRequests.count == 1)
        await github.set(names: ["alice": "Alice Liddell", "bob": "Bob"])
        let later = try await names.refresh(["bob"], host: "github.com", client: github, now: start.addingTimeInterval(ProfileNames.freshness))
        #expect(later.names == ["alice": "Alice Liddell", "bob": "Bob"])
        #expect(await github.nameRequests.last == ["bob"])
        #expect(try await names.refresh([], host: "github.example.com", client: github, now: start).names.isEmpty)
    }

    @Test func aFailedLookupIsReportedAndTriedAgain() async throws {
        let store = try StateStore()
        let github = MockGitHub()
        await github.set(names: ["alice": "Alice Liddell", "carol": "Carol"])
        let names = ProfileNames(store: store)
        let start = Date(timeIntervalSince1970: 1_000_000)
        _ = try await names.refresh(["alice"], host: "github.com", client: github, now: start)

        await github.set(nameError: .rateLimited(resetAt: nil))
        let failed = try await names.refresh(["alice", "Carol"], host: "github.com", client: github, now: start)
        #expect(failed == .init(names: ["alice": "Alice Liddell"], unanswered: ["carol"]))

        await github.set(nameError: nil)
        let retried = try await names.refresh(["carol"], host: "github.com", client: github, now: start)
        #expect(retried == .init(names: ["alice": "Alice Liddell", "carol": "Carol"], unanswered: []))
    }
}

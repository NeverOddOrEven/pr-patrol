import Foundation

/// GitHub users' profile names, looked up at most once a week each.
public struct ProfileNames: Sendable {
    public static let freshness: TimeInterval = 7 * 86_400

    private let store: StateStore

    public init(store: StateStore) {
        self.store = store
    }

    public struct Lookup: Equatable, Sendable {
        /// Every name known on the host, keyed by lowercase login.
        public var names: [String: String]
        /// The lowercase logins that were due and couldn't be looked up, to ask about again.
        public var unanswered: Set<String>
    }

    /// Looks up the logins not checked within a week. A failed lookup leaves what was known and is tried again
    /// next time.
    public func refresh(
        _ logins: Set<String>, host: String, client: any GitHubClient, now: Date = Date()
    ) async throws -> Lookup {
        var known = Dictionary(try await store.people(host: host).map { ($0.login, $0) }, uniquingKeysWith: { first, _ in first })
        let due = Set(logins.map { $0.lowercased() }).filter { login in
            known[login].map { now.timeIntervalSince($0.checkedAt) >= Self.freshness } ?? true
        }
        var unanswered: Set<String> = []
        if !due.isEmpty {
            if let found = try? await client.profileNames(of: due.sorted()) {
                let names = Dictionary(found.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
                let checked = due.map { PersonRecord(host: host, login: $0, name: names[$0], checkedAt: now) }
                try await store.save(checked)
                for person in checked { known[person.login] = person }
            } else {
                unanswered = due
            }
        }
        return Lookup(names: known.compactMapValues(\.name), unanswered: unanswered)
    }
}

import Foundation

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse("not HTTP") }
        return (data, http)
    }
}

public actor LiveGitHubClient: GitHubClient {
    private let host: GitHubHost
    private let endpoints: GitHubEndpoints
    private let tokens: any TokenProviding
    private let transport: any HTTPTransport
    private var latestRateLimit: RateLimit?
    private var cachedLogin: String?
    private var lastWrite: ContinuousClock.Instant?
    private let writeSpacing: Duration

    static let detailBatchSize = 5

    public init(
        host: GitHubHost,
        tokens: any TokenProviding,
        transport: any HTTPTransport = URLSessionTransport(),
        writeSpacing: Duration = .seconds(1)
    ) {
        self.host = host
        endpoints = GitHubEndpoints(host: host.host)
        self.tokens = tokens
        self.transport = transport
        self.writeSpacing = writeSpacing
    }

    public func rateLimit() -> RateLimit? { latestRateLimit }

    public func viewerLogin() async throws -> String {
        if let cachedLogin { return cachedLogin }
        struct Response: Decodable {
            struct Viewer: Decodable { let login: String }
            let viewer: Viewer
        }
        let response: Response = try await graphQL("query { viewer { login } }", variables: [:])
        cachedLogin = response.viewer.login
        return response.viewer.login
    }

    public func profileNames(of logins: [String]) async throws -> [String: String] {
        struct Person: Decodable {
            let login: String
            let name: String?
        }
        // Anything else, such as an app's `name[bot]`, can't be a user's login. A managed user's ends in `_shortcode`.
        let valid = Set(logins.filter { $0.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{0,38}/) != nil }).sorted()
        var names: [String: String] = [:]
        for start in stride(from: 0, to: valid.count, by: 50) {
            let batch = Array(valid[start..<min(start + 50, valid.count)])
            let parameters = batch.indices.map { "$l\($0): String!" }.joined(separator: ", ")
            let fields = batch.indices.map { "u\($0): user(login: $l\($0)) { login name }" }.joined(separator: " ")
            var variables: [String: GraphQLValue] = [:]
            for (index, login) in batch.enumerated() { variables["l\(index)"] = .string(login) }
            // A login that no longer exists comes back as null with a NOT_FOUND error.
            let people: [String: Person?] = try await graphQL(
                "query(\(parameters)) { \(fields) }", variables: variables, tolerating: ["NOT_FOUND"]
            )
            for case let person? in people.values {
                if let name = person.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    names[person.login] = name
                }
            }
        }
        return names
    }

    public func serverVersion() async throws -> String? {
        guard endpoints.isEnterprise else { return nil }
        struct Meta: Decodable { let installed_version: String? }
        let meta: Meta = try await rest("GET", "meta")
        return meta.installed_version
    }

    // MARK: Reading

    public func tokenScopes() async throws -> [String]? {
        guard let url = URL(string: "\(endpoints.rest.absoluteString)/user") else { throw GitHubError.invalidResponse("bad path user") }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (_, response) = try await exchange(request, describing: "user")
        return response.value(forHTTPHeaderField: "X-OAuth-Scopes").map {
            $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    public func checkContentsAccess(in repo: RepoRef) async throws {
        struct Commit: Decodable {}
        do {
            let _: [Commit] = try await rest("GET", "repos/\(repo.owner)/\(repo.name)/commits?per_page=1")
        } catch GitHubError.server(status: 409, _) {
            // An empty repository, which can still be read.
        }
    }

    public func openPullRequests(in repo: RepoRef) async throws -> RepositorySnapshot {
        var pullRequests: [PullRequestSummary] = []
        var permission: String?
        var cursor: String?
        repeat {
            let response: Wire.ListResponse = try await graphQL(
                Queries.openPullRequests,
                variables: ["owner": .string(repo.owner), "name": .string(repo.name), "cursor": .optional(cursor)]
            )
            latestRateLimit = response.rateLimit?.value ?? latestRateLimit
            guard let repository = response.repository else { throw GitHubError.notFound(repo.fullName) }
            permission = repository.viewerPermission
            pullRequests += repository.pullRequests.nodes.map(\.summary)
            cursor = repository.pullRequests.pageInfo.nextCursor
        } while cursor != nil
        return RepositorySnapshot(viewerPermission: permission, pullRequests: pullRequests)
    }

    public func pullRequestDetails(_ numbers: [Int], in repo: RepoRef) async throws -> [PullRequestDetail] {
        var details: [PullRequestDetail] = []
        for start in stride(from: 0, to: numbers.count, by: Self.detailBatchSize) {
            let batch = numbers[start..<min(start + Self.detailBatchSize, numbers.count)]
            let response: Wire.DetailResponse = try await graphQL(
                Queries.details(Array(batch)),
                variables: ["owner": .string(repo.owner), "name": .string(repo.name)]
            )
            latestRateLimit = response.rateLimit?.value ?? latestRateLimit
            guard let repository = response.repository else { throw GitHubError.notFound(repo.fullName) }
            for number in batch {
                guard let node = repository["pr\(number)"] ?? nil else { continue }
                details.append(try await complete(node, repo: repo))
            }
        }
        return details
    }

    /// Follows every connection that didn't fit in the first page.
    private func complete(_ node: Wire.Detail, repo: RepoRef) async throws -> PullRequestDetail {
        var threads = node.reviewThreads.nodes
        var cursor = node.reviewThreads.pageInfo.nextCursor
        while let after = cursor {
            let response: Wire.PagedPullRequest = try await graphQL(
                Queries.moreThreads, variables: pageVariables(repo, node.number, after)
            )
            guard let page = response.repository?.pullRequest?.reviewThreads else { break }
            threads += page.nodes
            cursor = page.pageInfo.nextCursor
        }

        var completedThreads: [ReviewThread] = []
        for thread in threads {
            var comments = thread.comments.nodes.map(\.comment)
            var next = thread.comments.pageInfo.nextCursor
            while let after = next {
                let response: Wire.ThreadPage = try await graphQL(
                    Queries.moreThreadComments, variables: ["id": .string(thread.id), "cursor": .string(after)]
                )
                guard let page = response.node?.comments else { break }
                comments += page.nodes.map(\.comment)
                next = page.pageInfo.nextCursor
            }
            completedThreads.append(thread.thread(comments: comments))
        }

        var conversation = node.comments.nodes.map(\.comment)
        var before = node.comments.pageInfo.previousCursor
        while let current = before {
            let response: Wire.PagedPullRequest = try await graphQL(
                Queries.earlierComments, variables: pageVariables(repo, node.number, current)
            )
            guard let page = response.repository?.pullRequest?.comments else { break }
            conversation = page.nodes.map(\.comment) + conversation
            before = page.pageInfo.previousCursor
        }

        var reviews = node.reviews.nodes.map(\.review)
        var earlier = node.reviews.pageInfo.previousCursor
        while let current = earlier {
            let response: Wire.PagedPullRequest = try await graphQL(
                Queries.earlierReviews, variables: pageVariables(repo, node.number, current)
            )
            guard let page = response.repository?.pullRequest?.reviews else { break }
            reviews = page.nodes.map(\.review) + reviews
            earlier = page.pageInfo.previousCursor
        }

        return PullRequestDetail(
            number: node.number, state: node.state, body: node.body,
            threads: completedThreads, comments: conversation, reviews: reviews, closedBy: node.closedBy
        )
    }

    private func pageVariables(_ repo: RepoRef, _ number: Int, _ cursor: String) -> [String: GraphQLValue] {
        ["owner": .string(repo.owner), "name": .string(repo.name), "number": .int(number), "cursor": .string(cursor)]
    }

    // MARK: Writing

    private struct RESTReview: Decodable {
        struct User: Decodable { let login: String }
        let id: Int
        let state: String
        let html_url: String?
        let user: User?
    }

    private struct RESTComment: Decodable {
        let id: Int
        let node_id: String
        let body: String
        var posted: PostedComment { PostedComment(databaseId: id, nodeID: node_id, body: body) }
    }

    private func path(_ pr: PRRef) -> String {
        "repos/\(pr.repo.owner)/\(pr.repo.name)/pulls/\(pr.number)"
    }

    public func pendingReviewID(on pr: PRRef, by login: String) async throws -> Int? {
        var page = 1
        while true {
            let reviews: [RESTReview] = try await rest("GET", "\(path(pr))/reviews?per_page=100&page=\(page)")
            if let pending = reviews.first(where: {
                $0.state == "PENDING" && $0.user?.login.caseInsensitiveCompare(login) == .orderedSame
            }) {
                return pending.id
            }
            if reviews.count < 100 { return nil }
            page += 1
        }
    }

    public func createReview(_ request: ReviewRequest, on pr: PRRef) async throws -> CreatedReview {
        try await spaceWrites()
        let review: RESTReview = try await rest("POST", "\(path(pr))/reviews", body: try JSONEncoder().encode(request))
        return CreatedReview(databaseId: review.id, url: review.html_url ?? "", state: review.state)
    }

    public func comments(inReview reviewID: Int, on pr: PRRef) async throws -> [PostedComment] {
        var all: [PostedComment] = []
        var page = 1
        while true {
            let comments: [RESTComment] = try await rest(
                "GET", "\(path(pr))/reviews/\(reviewID)/comments?per_page=100&page=\(page)"
            )
            all += comments.map(\.posted)
            if comments.count < 100 { return all }
            page += 1
        }
    }

    public func commitAuthors(of pr: PRRef) async throws -> [String: String] {
        struct RESTCommit: Decodable {
            // An empty object when the commit's email belongs to no GitHub account.
            struct Author: Decodable { let login: String? }
            let sha: String
            let author: Author?
        }
        var logins: [String: String] = [:]
        // GitHub stops at 250 commits, which is three pages.
        for page in 1...3 {
            let commits: [RESTCommit] = try await rest("GET", "\(path(pr))/commits?per_page=100&page=\(page)")
            for commit in commits {
                if let login = commit.author?.login { logins[commit.sha] = login }
            }
            if commits.count < 100 { break }
        }
        return logins
    }

    public func reply(toComment commentID: Int, body: String, on pr: PRRef) async throws -> PostedComment {
        try await spaceWrites()
        let comment: RESTComment = try await rest(
            "POST", "\(path(pr))/comments/\(commentID)/replies", body: try JSONEncoder().encode(["body": body])
        )
        return comment.posted
    }

    public func createIssueComment(_ body: String, on pr: PRRef) async throws -> PostedComment {
        try await spaceWrites()
        let comment: RESTComment = try await rest(
            "POST", "repos/\(pr.repo.owner)/\(pr.repo.name)/issues/\(pr.number)/comments",
            body: try JSONEncoder().encode(["body": body])
        )
        return comment.posted
    }

    public func createPullRequest(
        head: String, base: String, title: String, body: String, draft: Bool, in repo: RepoRef
    ) async throws -> CreatedPullRequest {
        try await spaceWrites()
        struct Request: Encodable {
            let head: String
            let base: String
            let title: String
            let body: String
            let draft: Bool
        }
        struct Response: Decodable {
            let number: Int
            let html_url: String?
        }
        let response: Response = try await rest(
            "POST", "repos/\(repo.owner)/\(repo.name)/pulls",
            body: try JSONEncoder().encode(Request(head: head, base: base, title: title, body: body, draft: draft))
        )
        return CreatedPullRequest(number: response.number, url: response.html_url ?? "")
    }

    public func updatePullRequest(_ pr: PRRef, title: String, body: String) async throws {
        try await spaceWrites()
        struct Response: Decodable { let number: Int }
        let _: Response = try await rest("PATCH", path(pr), body: try JSONEncoder().encode(["title": title, "body": body]))
    }

    public func resolveThread(id: String) async throws {
        try await spaceWrites()
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Thread: Decodable { let isResolved: Bool }
                let thread: Thread
            }
            let resolveReviewThread: Payload
        }
        let response: Response = try await graphQL(Queries.resolveThread, variables: ["id": .string(id)])
        guard response.resolveReviewThread.thread.isResolved else {
            throw GitHubError.invalidResponse("the thread is still unresolved")
        }
    }

    public func rebaseBranch(of pr: PRRef, expectedHead: String) async throws -> String {
        let node = try await pullRequestHead(pr)
        try await spaceWrites()
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Head: Decodable { let headRefOid: String }
                let pullRequest: Head?
            }
            let updatePullRequestBranch: Payload
        }
        let response: Response = try await graphQL(
            Queries.rebaseBranch, variables: ["id": .string(node.id), "head": .string(expectedHead)]
        )
        return response.updatePullRequestBranch.pullRequest?.headRefOid ?? expectedHead
    }

    public func headSha(of pr: PRRef) async throws -> String {
        try await pullRequestHead(pr).headRefOid
    }

    private func pullRequestHead(_ pr: PRRef) async throws -> (id: String, headRefOid: String) {
        struct Response: Decodable {
            struct Repository: Decodable {
                struct PullRequest: Decodable {
                    let id: String
                    let headRefOid: String
                }
                let pullRequest: PullRequest?
            }
            let repository: Repository?
        }
        let response: Response = try await graphQL(
            Queries.pullRequestHead,
            variables: ["owner": .string(pr.repo.owner), "name": .string(pr.repo.name), "number": .int(pr.number)]
        )
        guard let found = response.repository?.pullRequest else { throw GitHubError.notFound("\(pr.repo.fullName)#\(pr.number)") }
        return (found.id, found.headRefOid)
    }

    // Secondary rate limits punish bursts of writes.
    private func spaceWrites() async throws {
        let clock = ContinuousClock()
        while let last = lastWrite, clock.now - last < writeSpacing {
            try await clock.sleep(until: last + writeSpacing)
        }
        lastWrite = clock.now
    }

    // MARK: Transport

    private func rest<Response: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> Response {
        guard let url = URL(string: "\(endpoints.rest.absoluteString)/\(path)") else {
            throw GitHubError.invalidResponse("bad path \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let data = try await send(request, describing: path)
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw GitHubError.invalidResponse("\(path): \(error)")
        }
    }

    /// - Parameter tolerated: Error types that still leave the rest of the data good to use.
    private func graphQL<Response: Decodable>(
        _ query: String, variables: [String: GraphQLValue], tolerating tolerated: Set<String> = []
    ) async throws -> Response {
        var request = URLRequest(url: endpoints.graphQL)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(GraphQLRequest(query: query, variables: variables))
        let data = try await send(request, describing: "GraphQL")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope: GraphQLEnvelope<Response>
        do {
            envelope = try decoder.decode(GraphQLEnvelope<Response>.self, from: data)
        } catch {
            if let failures = try? decoder.decode(GraphQLEnvelope<Empty>.self, from: data).errors, !failures.isEmpty {
                throw Self.graphQLError(failures.map { ($0.type, $0.message) })
            }
            throw GitHubError.invalidResponse("\(error)")
        }
        if let failures = envelope.errors, !failures.isEmpty,
           envelope.data == nil || !failures.allSatisfy({ tolerated.contains($0.type ?? "") }) {
            throw Self.graphQLError(failures.map { ($0.type, $0.message) })
        }
        guard let payload = envelope.data else { throw GitHubError.invalidResponse("no data") }
        return payload
    }

    static func graphQLError(_ failures: [(type: String?, message: String)]) -> GitHubError {
        if failures.contains(where: { $0.message.contains("SAML enforcement") }) { return .ssoRequired(url: nil) }
        if failures.contains(where: { $0.type == "RATE_LIMITED" }) { return .rateLimited(resetAt: nil) }
        if let missing = failures.first(where: { $0.type == "NOT_FOUND" }) { return .notFound(missing.message) }
        if let refused = failures.first(where: { $0.type == "FORBIDDEN" }) { return .forbidden(refused.message) }
        if let unknown = failures.first(where: { $0.message.contains("doesn't exist on type") }) {
            return .unsupported("This GitHub server lacks something PR Patrol needs, so it is probably too old: \(unknown.message)")
        }
        return .graphQL(failures.map(\.message))
    }

    private func send(_ request: URLRequest, describing what: String) async throws -> Data {
        try await exchange(request, describing: what).0
    }

    private func exchange(_ request: URLRequest, describing what: String) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("PRPatrol", forHTTPHeaderField: "User-Agent")
        var retried = false
        while true {
            let token = try await tokens.token(for: host)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport.send(request)
            if (200..<300).contains(response.statusCode) { return (data, response) }
            if response.statusCode == 401, !retried {
                // gh may have rotated the token since it was cached.
                retried = true
                await tokens.invalidate(host: host.host)
                continue
            }
            throw Self.error(for: response, data: data, host: host.host, what: what)
        }
    }

    static func error(for response: HTTPURLResponse, data: Data, host: String, what: String) -> GitHubError {
        struct Message: Decodable {
            let message: String?
            let errors: [Detail]?
            enum Detail: Decodable {
                case text(String)
                init(from decoder: any Decoder) throws {
                    if let text = try? decoder.singleValueContainer().decode(String.self) {
                        self = .text(text)
                    } else {
                        let fields = try decoder.singleValueContainer().decode([String: String?].self)
                        self = .text(fields.compactMap { key, value in value.map { "\(key): \($0)" } }.sorted().joined(separator: ", "))
                    }
                }
                var value: String { if case .text(let text) = self { text } else { "" } }
            }
        }
        let decoded = try? JSONDecoder().decode(Message.self, from: data)
        let message = ([decoded?.message] + (decoded?.errors?.map(\.value) ?? []))
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "; ")
        let sso = response.value(forHTTPHeaderField: "X-GitHub-SSO")
        switch response.statusCode {
        case 401:
            return .unauthorized(host: host)
        case 403, 429:
            if let sso, sso.hasPrefix("required") {
                return .ssoRequired(url: sso.components(separatedBy: "url=").dropFirst().first)
            }
            if response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                || response.statusCode == 429 || message.localizedCaseInsensitiveContains("rate limit") {
                let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init)
                return .rateLimited(resetAt: reset.map { Date(timeIntervalSince1970: $0) })
            }
            return .forbidden(message)
        case 404:
            return .notFound(what)
        case 422:
            return .validationFailed(message)
        default:
            return .server(status: response.statusCode, message: message)
        }
    }
}

private struct GraphQLRequest: Encodable {
    let query: String
    let variables: [String: GraphQLValue]
}

private struct GraphQLEnvelope<Payload: Decodable>: Decodable {
    struct Failure: Decodable {
        let message: String
        let type: String?
    }
    let data: Payload?
    let errors: [Failure]?
}

private struct Empty: Decodable {}

enum GraphQLValue: Encodable, Sendable {
    case string(String), int(Int), null

    static func optional(_ value: String?) -> GraphQLValue { value.map(GraphQLValue.string) ?? .null }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

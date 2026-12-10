import Foundation
import Testing
@testable import PRPatrolCore

private struct StaticTokens: TokenProviding {
    let value: @Sendable (GitHubHost) -> String
    func token(for host: GitHubHost) -> String { value(host) }
    func invalidate(host: String) {}
}

private actor StubTransport: HTTPTransport {
    private var responses: [(Int, [String: String], String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, [String: String], String)]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !responses.isEmpty else { throw GitHubError.invalidResponse("unexpected request") }
        let (status, headers, body) = responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (Data(body.utf8), response)
    }
}

private func client(_ transport: StubTransport, host: String = "github.com") -> LiveGitHubClient {
    LiveGitHubClient(
        host: GitHubHost(host: host), tokens: StaticTokens { "token-for-\($0.host)" },
        transport: transport, writeSpacing: .zero
    )
}

private let repo = RepoRef(host: "github.com", owner: "o", name: "r")

@Suite struct GitHubClientTests {
    @Test func derivesEnterpriseURLs() {
        let cloud = GitHubEndpoints(host: "github.com")
        #expect(cloud.rest.absoluteString == "https://api.github.com")
        #expect(cloud.graphQL.absoluteString == "https://api.github.com/graphql")
        let enterprise = GitHubEndpoints(host: "github.example.com")
        #expect(enterprise.rest.absoluteString == "https://github.example.com/api/v3")
        #expect(enterprise.graphQL.absoluteString == "https://github.example.com/api/graphql")
        #expect(enterprise.cloneURL(for: repo) == "https://github.example.com/o/r.git")
    }

    @Test func profileNamesSkipLoginsThatAreGoneOrHaveNoName() async throws {
        let transport = StubTransport([(200, [:], #"""
        {"data":{"u0":{"login":"Alice","name":"Alice Liddell"},"u1":null,"u2":{"login":"bob","name":""}},
         "errors":[{"type":"NOT_FOUND","message":"Could not resolve to a User with the login of 'gone'."}]}
        """#)])
        let names = try await client(transport).profileNames(of: ["Alice", "gone", "bob", "dependabot[bot]"])
        #expect(names == ["Alice": "Alice Liddell"])
    }

    @Test func otherErrorsInANameLookupStillFail() async {
        let transport = StubTransport([(200, [:], #"{"data":{"u0":null},"errors":[{"type":"FORBIDDEN","message":"no"}]}"#)])
        await #expect(throws: GitHubError.self) { try await client(transport).profileNames(of: ["alice"]) }
    }

    @Test func anOlderServerIsNamedAsSuch() async {
        let transport = StubTransport([
            (200, [:], #"{"errors":[{"extensions":{"code":"undefinedField"},"message":"Field 'x' doesn't exist on type 'PullRequest'"}]}"#),
        ])
        await #expect {
            try await client(transport).viewerLogin()
        } throws: {
            if case GitHubError.unsupported = $0 { true } else { false }
        }
    }

    @Test(arguments: [
        (#""state":"MERGED","mergedBy":{"login":"merger"},"timelineItems":{"nodes":[]}"#, "merger"),
        (#""state":"CLOSED","mergedBy":null,"timelineItems":{"nodes":[{"actor":{"login":"closer"}}]}"#, "closer"),
        (#""state":"OPEN","mergedBy":null,"timelineItems":{"nodes":[{"actor":{"login":"closer"}}]}"#, nil),
    ])
    func saysWhoClosedAPullRequest(fields: String, login: String?) async throws {
        let empty = #"{"pageInfo":{},"nodes":[]}"#
        let detail = #"{"number":1,"body":"",\#(fields),"reviewThreads":\#(empty),"comments":\#(empty),"reviews":\#(empty)}"#
        let transport = StubTransport([(200, [:], #"{"data":{"repository":{"pr1":\#(detail)}}}"#)])
        #expect(try await client(transport).pullRequestDetails([1], in: repo).map(\.closedBy) == [login])
    }

    @Test func saysWhichCommentsInAThreadAreBots() async throws {
        func comment(_ id: String, _ author: String) -> String {
            #"{"id":"\#(id)","databaseId":1,"author":\#(author),"body":"b","createdAt":"2026-01-01T00:00:00Z","url":"u","pullRequestReview":null}"#
        }
        let comments = [
            comment("c1", #"{"login":"github-actions","__typename":"Bot"}"#),
            comment("c2", #"{"login":"ana","__typename":"User"}"#),
            comment("c3", "null"),
            comment("c4", #"{"login":"old"}"#),
        ].joined(separator: ",")
        let thread = #"{"id":"T1","isResolved":false,"isOutdated":false,"path":"a","line":1,"diffSide":"RIGHT","resolvedBy":null,"comments":{"pageInfo":{},"nodes":[\#(comments)]}}"#
        let empty = #"{"pageInfo":{},"nodes":[]}"#
        let detail = #"{"number":1,"body":"","state":"OPEN","mergedBy":null,"timelineItems":{"nodes":[]},"reviewThreads":{"pageInfo":{},"nodes":[\#(thread)]},"comments":\#(empty),"reviews":\#(empty)}"#
        let transport = StubTransport([(200, [:], #"{"data":{"repository":{"pr1":\#(detail)}}}"#)])
        let found = try await client(transport).pullRequestDetails([1], in: repo).first?.threads.first?.comments
        #expect(found?.map(\.isBot) == [true, false, false, false])
        #expect(found?.map(\.author) == ["github-actions", "ana", "ghost", "old"])
        let sent = try #require(await transport.requests.first?.httpBody)
        #expect(String(decoding: sent, as: UTF8.self).contains("author { login __typename }"))
    }

    @Test func anEmptyRepositoryCanStillBeRead() async throws {
        let transport = StubTransport([
            (409, [:], #"{"message":"Git Repository is empty."}"#),
            (403, [:], #"{"message":"Resource not accessible by personal access token"}"#),
        ])
        let github = client(transport)
        try await github.checkContentsAccess(in: repo)
        await #expect(throws: GitHubError.self) { try await github.checkContentsAccess(in: repo) }
    }

    @Test func eachHostHasItsOwnTokenAndIdentity() async throws {
        let transport = StubTransport([
            (200, [:], #"{"data":{"viewer":{"login":"cloud-me"}}}"#),
            (200, [:], #"{"data":{"viewer":{"login":"work-me"}}}"#),
        ])
        #expect(try await client(transport).viewerLogin() == "cloud-me")
        #expect(try await client(transport, host: "ghe.example.com").viewerLogin() == "work-me")
        let requests = await transport.requests
        #expect(requests.map { $0.url?.host } == ["api.github.com", "ghe.example.com"])
        #expect(requests.map { $0.value(forHTTPHeaderField: "Authorization") } == [
            "Bearer token-for-github.com", "Bearer token-for-ghe.example.com",
        ])
    }

    @Test func paginatesThePullRequestList() async throws {
        func page(_ number: Int, next: Bool) -> String {
            """
            {"data":{"repository":{"viewerPermission":"WRITE","pullRequests":{
              "pageInfo":{"hasNextPage":\(next),"endCursor":"c\(number)"},
              "nodes":[{"number":\(number),"title":"t","url":"u","author":null,"isDraft":false,
                "labels":{"nodes":[{"name":"x"}]},"headRefOid":"h","headRefName":"f","baseRefName":"main",
                "baseRefOid":"b","baseRef":\(number == 1 ? #"{"target":{"oid":"tip"}}"# : "null"),
                "updatedAt":"2026-01-01T00:00:00Z","createdAt":"2026-01-01T00:00:00Z",
                "headRepository":null,"reviewDecision":null}]}},
              "rateLimit":{"remaining":42,"resetAt":"2026-01-01T01:00:00Z","cost":1}}}
            """
        }
        let transport = StubTransport([(200, [:], page(1, next: true)), (200, [:], page(2, next: false))])
        let subject = client(transport)
        let snapshot = try await subject.openPullRequests(in: repo)
        #expect(snapshot.pullRequests.map(\.number) == [1, 2])
        #expect(snapshot.pullRequests[0].author == "ghost")
        // The base branch's tip where it still exists, since `baseRefOid` doesn't follow the branch.
        #expect(snapshot.pullRequests.map(\.baseOid) == ["tip", "b"])
        #expect(await subject.rateLimit()?.remaining == 42)
        let second = try #require(await transport.requests.last?.httpBody)
        #expect(String(decoding: second, as: UTF8.self).contains(#""cursor":"c1""#))
    }

    @Test func retriesOnceWithAFreshTokenAfter401() async throws {
        let transport = StubTransport([(401, [:], "{}"), (401, [:], "{}")])
        await #expect(throws: GitHubError.unauthorized(host: "github.com")) {
            try await client(transport).viewerLogin()
        }
        #expect(await transport.requests.count == 2)
    }

    @Test func recognizesSingleSignOnRateLimitAndValidationFailures() async {
        let cases: [(Int, [String: String], String, GitHubError)] = [
            (403, ["X-GitHub-SSO": "required; url=https://sso.example"], "{}", .ssoRequired(url: "https://sso.example")),
            (403, ["X-RateLimit-Remaining": "0"], "{}", .rateLimited(resetAt: nil)),
            (403, [:], #"{"message":"no"}"#, .forbidden("no")),
            (422, [:], #"{"message":"Unprocessable","errors":["line must be part of the diff"]}"#, .validationFailed("Unprocessable; line must be part of the diff")),
            (200, [:], #"{"data":null,"errors":[{"message":"Resource protected by organization SAML enforcement.","type":"FORBIDDEN"}]}"#, .ssoRequired(url: nil)),
        ]
        for (status, headers, body, expected) in cases {
            await #expect(throws: expected) {
                try await client(StubTransport([(status, headers, body)])).viewerLogin()
            }
        }
    }

    @Test func sendsTheReviewPayloadAsGitHubExpectsIt() async throws {
        let transport = StubTransport([(200, [:], #"{"id":7,"state":"COMMENTED","html_url":"u"}"#)])
        let request = ReviewRequest(commitID: "abc", body: "b", event: "COMMENT", comments: [
            ReviewCommentDraft(path: "f", line: 3, side: "RIGHT", startLine: 2, startSide: "RIGHT", body: "c"),
        ])
        let created = try await client(transport).createReview(request, on: PRRef(repo: repo, number: 5))
        #expect(created.databaseId == 7)
        let sent = try #require(await transport.requests.first)
        #expect(sent.url?.absoluteString == "https://api.github.com/repos/o/r/pulls/5/reviews")
        let json = try #require(try JSONSerialization.jsonObject(with: sent.httpBody!) as? [String: Any])
        #expect(json["commit_id"] as? String == "abc")
        let comment = try #require((json["comments"] as? [[String: Any]])?.first)
        #expect(comment["start_line"] as? Int == 2)
        #expect(comment["start_side"] as? String == "RIGHT")
    }

    @Test func aPullRequestIsCreatedAndEditedAsGitHubDocumentsIt() async throws {
        let transport = StubTransport([
            (201, [:], #"{"number":12,"html_url":"https://github.com/o/r/pull/12"}"#),
            (200, [:], #"{"number":5}"#),
        ])
        let live = client(transport)
        let created = try await live.createPullRequest(head: "f-part-2", base: "f", title: "T", body: "B", draft: true, in: repo)
        #expect(created == CreatedPullRequest(number: 12, url: "https://github.com/o/r/pull/12"))
        try await live.updatePullRequest(PRRef(repo: repo, number: 5), title: "New", body: "Body")
        let requests = await transport.requests
        #expect(requests.map(\.httpMethod) == ["POST", "PATCH"])
        #expect(requests.map { $0.url?.absoluteString } == ["https://api.github.com/repos/o/r/pulls", "https://api.github.com/repos/o/r/pulls/5"])
        let create = try #require(try JSONSerialization.jsonObject(with: requests[0].httpBody!) as? [String: Any])
        #expect(create["head"] as? String == "f-part-2" && create["base"] as? String == "f" && create["draft"] as? Bool == true)
        #expect(create["title"] as? String == "T" && create["body"] as? String == "B")
        let edit = try #require(try JSONSerialization.jsonObject(with: requests[1].httpBody!) as? [String: String])
        #expect(edit == ["title": "New", "body": "Body"])
    }

    @Test func aConversationCommentGoesToTheIssuesEndpoint() async throws {
        let transport = StubTransport([(201, [:], #"{"id":9,"node_id":"IC_9","body":"hello","html_url":"u"}"#)])
        let posted = try await client(transport).createIssueComment("hello", on: PRRef(repo: repo, number: 5))
        #expect(posted == PostedComment(databaseId: 9, nodeID: "IC_9", body: "hello"))
        let sent = try #require(await transport.requests.first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.absoluteString == "https://api.github.com/repos/o/r/issues/5/comments")
        let json = try #require(try JSONSerialization.jsonObject(with: sent.httpBody!) as? [String: String])
        #expect(json == ["body": "hello"])
    }
}

@Suite struct ProcessRunnerTests {
    private let runner = SystemProcessRunner()

    @Test func passesArgumentsWithoutAShell() async throws {
        let result = try await runner.run(ProcessSpec(executable: "/bin/echo", arguments: ["$(id)", "; true"]))
        #expect(result.outputText == "$(id) ; true\n")
        #expect(result.succeeded)
    }

    @Test func capturesStatusInputAndLargeOutput() async throws {
        let input = Data(String(repeating: "x", count: 1_000_000).utf8)
        let result = try await runner.run(ProcessSpec(executable: "/bin/cat", input: input))
        #expect(result.standardOutput == input)
        #expect(try await runner.run(ProcessSpec(executable: "/usr/bin/false")).status == 1)
    }

    @Test func timesOutAndTakesTheWholeGroupWithIt() async throws {
        let started = ContinuousClock.now
        let result = try await runner.run(
            ProcessSpec(executable: "/bin/sh", arguments: ["-c", "sleep 30 & sleep 30"]), timeout: .milliseconds(300)
        )
        #expect(result.timedOut)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func killsWhatOutlivesItsGroupLeader() async throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("pid")
        // The child ignores SIGTERM and holds none of the leader's pipes.
        let script = #"(trap '' TERM; exec sleep 30) </dev/null >/dev/null 2>&1 & echo $! > "$0"; wait"#
        let result = try await runner.run(
            ProcessSpec(executable: "/bin/sh", arguments: ["-c", script, file.path]), timeout: .milliseconds(500)
        )
        #expect(result.timedOut)
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let child = try #require(pid_t(text))
        for _ in 0..<100 where kill(child, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(kill(child, 0) == -1)
    }

    @Test func quittingDoesNotLeaveAGracePeriodUnfinished() async throws {
        let temporary = try TemporaryDirectory()
        let ready = temporary.path("ready")
        let process = try SystemProcessRunner().spawn(
            ProcessSpec(executable: "/bin/sh", arguments: ["-c", #"trap '' TERM; : > "$0"; sleep 30"#, ready.path])
        ) { _, _ in }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        process.terminate(grace: .seconds(60))
        ProcessGroup.killUnfinished()
        #expect(await process.wait() == 128 + SIGKILL)
    }

    // `killAll` itself isn't called here: it would take other tests' processes with it.
    @Test func aSpawnedProcessIsKnownForAsLongAsItRuns() async throws {
        let process = try SystemProcessRunner().spawn(ProcessSpec(executable: "/bin/sleep", arguments: ["30"])) { _, _ in }
        #expect(ProcessGroup.isRunning(process.pid))
        process.terminate()
        _ = await process.wait()
        #expect(!ProcessGroup.isRunning(process.pid))
    }

    @Test func refusesToRunWhenTheDirectoryIsMissing() async {
        await #expect(throws: ProcessFailure.self) {
            try await runner.run(ProcessSpec(executable: "/bin/pwd", currentDirectory: URL(filePath: "/nonexistent-dir")))
        }
    }

    @Test func parsesOutputBetweenMarkers() {
        #expect(LoginShell.between("M", in: "Restored session\nMvalueM\nSaving") == "value")
        #expect(LoginShell.between("M", in: "noise M only") == nil)
    }

    @Test func findsExecutablesThroughTheLoginShell() async {
        let shell = LoginShell(shell: "/bin/zsh")
        #expect(await shell.locate("git")?.hasSuffix("/git") == true)
        #expect(await shell.locate("definitely-not-a-command-xyz") == nil)
        #expect(await shell.environment()["PATH"]?.isEmpty == false)
    }
}

@Suite struct WriteAccessTests {
    @Test func readsAClassicTokensScopesAndNoneForAFineGrainedOne() async throws {
        let transport = StubTransport([
            (200, ["X-OAuth-Scopes": "gist, read:org, repo, workflow"], "{}"),
            (200, [:], "{}"),
        ])
        let live = client(transport)
        #expect(try await live.tokenScopes() == ["gist", "read:org", "repo", "workflow"])
        #expect(try await live.tokenScopes() == nil)
        #expect(await transport.requests.first?.url?.absoluteString == "https://api.github.com/user")
    }

    @Test func saysWhatTheTokenLacksForWriting() {
        #expect(WriteAccess.describe(scopes: ["repo"], host: "github.com").contains("covers posting"))
        #expect(WriteAccess.describe(scopes: ["public_repo"], host: "github.com").contains("public repositories only"))
        let missing = WriteAccess.describe(scopes: ["read:org"], host: "ghe.example.com")
        #expect(missing.contains("lacks the repo scope"))
        #expect(missing.contains("gh auth refresh --hostname ghe.example.com --scopes repo"))
        #expect(WriteAccess.describe(scopes: nil, host: "github.com").contains("Pull requests: write"))
    }
}

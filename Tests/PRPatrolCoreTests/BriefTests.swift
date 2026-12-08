import Foundation
import Testing
@testable import PRPatrolCore

private func brief(_ fields: [String: Any]) throws -> Data {
    var document: [String: Any] = [
        "schemaVersion": 1, "overview": "Adds bulk import.", "claims": [], "map": [],
    ]
    document.merge(fields) { _, new in new }
    return try JSONSerialization.data(withJSONObject: document)
}

private func problem(_ fields: [String: Any]) throws -> String {
    do {
        _ = try BriefParser.parse(try brief(fields))
        return ""
    } catch {
        return error.localizedDescription
    }
}

private var group: [String: Any] { ["id": "G1", "title": "Importer", "order": 1, "locations": [["path": "src/importer.py"]]] }

@Suite struct BriefParserTests {
    @Test func readsAFullBriefAndFillsWhatMayBeLeftOut() throws {
        let document = try BriefParser.parse(try brief([
            "claims": [
                ["id": "c1", "claim": "Rejects negative quantities", "source": "description", "status": "Not Found",
                 "evidence": "Nothing checks the sign.", "locations": [["path": "src/importer.py", "startLine": 10, "line": 14, "side": "right"]]],
                ["id": "C2", "claim": "One transaction", "status": "partial", "evidence": "Only the rows."],
                ["id": "C3", "claim": "Adds pricing", "source": "commit abc123", "status": "implemented"],
            ],
            "unclaimed": [["id": "U1", "change": "Changes the log format"]],
            "map": [group, ["id": "G2", "title": "Tests", "order": 2, "skimmable": true]],
            "verify": [["id": "V1", "what": "The migration", "why": "public api"], ["id": "V2", "what": "The lock"]],
            "questions": [["id": "Q1", "question": "Why not stream?"]],
            "split": ["reason": "Two concerns.", "parts": [["title": "Importer", "groups": ["g1"]], ["title": "Tests", "groups": ["G2"]]],
                      "prompt": "Split it."],
        ]))
        #expect(document.claims.map(\.id) == ["C1", "C2", "C3"])
        #expect(document.claims[0].status == .notFound)
        #expect(document.claims[0].locations == [BriefLocation(path: "src/importer.py", startLine: 10, line: 14)])
        #expect(document.claims[1].source == "description")
        #expect(document.notFound.map(\.id) == ["C1"])
        #expect(document.partial.map(\.id) == ["C2"])
        #expect(document.verify.map(\.why) == [.publicAPI, .other])
        #expect(document.readingOrder.map(\.id) == ["G1", "G2"])
        #expect(document.split?.parts.first?.groups == ["G1"])
        #expect(document.group("G2")?.skimmable == true)
    }

    @Test func aBriefWithoutTheOptionalListsIsValid() throws {
        let document = try BriefParser.parse(try brief([:]))
        #expect(document.unclaimed.isEmpty && document.verify.isEmpty && document.questions.isEmpty && document.split == nil)
    }

    @Test(arguments: [
        (#"{"overview": " "}"#, "overview is empty."),
        (#"{"schemaVersion": 2}"#, "isn't supported"),
        (#"{"claims": [{"id": "X1", "claim": "c", "status": "implemented"}]}"#, "must be C and a number"),
        (#"{"claims": [{"id": "C1", "claim": "c", "status": "done"}]}"#, "\"done\" isn't allowed"),
        (#"{"claims": [{"id": "C1", "claim": "c", "status": "partial"}]}"#, "claims[0].evidence is empty."),
        (#"{"unclaimed": [{"id": "U1", "change": "a"}, {"id": "u1", "change": "b"}]}"#, "\"U1\" is used twice"),
        (#"{"map": [{"id": "G1", "title": "a", "order": 1}, {"id": "G2", "title": "b", "order": 3}]}"#, "no gaps or repeats"),
        (#"{"map": [{"id": "G1", "title": "a", "order": 1, "locations": [{"path": "/etc/passwd"}]}]}"#, "relative to the repository root"),
        (#"{"map": [{"id": "G1", "title": "a", "order": 1, "locations": [{"path": "src/../../x"}]}]}"#, "relative to the repository root"),
        (#"{"map": [{"id": "G1", "title": "a", "order": 1, "locations": [{"path": "a", "startLine": 9, "line": 3}]}]}"#, "between 1 and line"),
        (#"{"map": [{"id": "G1", "title": "a", "order": 1, "locations": [{"path": "a", "startLine": 3}]}]}"#, "startLine needs a line"),
        (#"{"map": [{"id": "G1", "title": "a", "order": 1, "locations": [{"path": "a", "side": "middle"}]}]}"#, "\"middle\" isn't allowed"),
        (#"{"verify": [{"id": "V1", "what": "x", "why": "taste"}]}"#, "\"taste\" isn't allowed"),
    ])
    func refusesWhatTheContractRulesOut(fields: String, expected: String) throws {
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(fields.utf8)) as? [String: Any])
        let message = try problem(parsed)
        #expect(message.contains(expected), "\(message)")
    }

    @Test func aSplitMustNameMapGroupsOnceInTwoPartsOrMore() throws {
        let map = [group, ["id": "G2", "title": "Tests", "order": 2]]
        func split(_ parts: [[String]]) throws -> String {
            try problem(["map": map, "split": [
                "reason": "r", "prompt": "p", "parts": parts.enumerated().map { ["title": "Part \($0.offset)", "groups": $0.element] },
            ]])
        }
        #expect(try split([["G1", "G2"]]).contains("two parts or more"))
        #expect(try split([["G1"], ["G3"]]).contains("G3 isn't a group in map"))
        #expect(try split([["G1"], ["G1", "G2"]]).contains("in split.parts[0] too"))
        #expect(try split([["G1"], []]).contains("groups is empty"))
        #expect(try split([["G1"], ["G2"]]) == "")
    }

    @Test func refusesABriefOverTheSizeLimitAndNamesTheFileWhenItIsntJSON() throws {
        #expect(throws: FindingsError.self) { try BriefParser.parse(Data(count: BriefDocument.sizeLimit + 1)) }
        do {
            _ = try BriefParser.parse(Data("{".utf8))
            Issue.record("parsed")
        } catch {
            #expect(error.localizedDescription.contains("brief.json"))
        }
    }

    @Test func theHeadlessBlockIsTaggedApartFromTheFindings() {
        let message = "Done.\n```prpatrol-brief\n{\"a\":1}\n```\n```prpatrol-findings\n{\"b\":2}\n```\n"
        #expect(FindingsParser.fencedBlock(in: message, tag: BriefParser.fenceTag) == "{\"a\":1}")
        #expect(FindingsParser.fencedBlock(in: message) == "{\"b\":2}")
    }

    @Test func locationsLabelTheirLines() {
        #expect(BriefLocation(path: "a.py").label == "a.py")
        #expect(BriefLocation(path: "a.py", line: 4).label == "a.py:4")
        #expect(BriefLocation(path: "a.py", startLine: 2, line: 4).label == "a.py:2-4")
        #expect(BriefLocation(path: "a.py", line: 4, side: .left).label == "a.py:4 (removed)")
    }
}

@Suite struct BriefMapTests {
    private let diff = UnifiedDiff.parse(Data("""
        diff --git a/src/a.swift b/src/a.swift
        index 1111111..2222222 100644
        --- a/src/a.swift
        +++ b/src/a.swift
        @@ -1,3 +1,4 @@
         one
        +two
         three
         four
        @@ -20,3 +21,3 @@
         twenty
        -old
        +new
         twentytwo
        diff --git a/old.txt b/new.txt
        similarity index 100%
        rename from old.txt
        rename to new.txt
        diff --git a/img.png b/img.png
        index 1111111..2222222 100644
        Binary files a/img.png and b/img.png differ

        """.utf8))

    @Test func aLocationPointsAtTheHunksItsLinesOverlap() {
        #expect(BriefMap.parts(of: BriefLocation(path: "src/a.swift", line: 2), in: diff) == [DiffPart(path: "src/a.swift", hunk: 0)])
        #expect(BriefMap.parts(of: BriefLocation(path: "src/a.swift", startLine: 3, line: 22), in: diff).map(\.hunk) == [0, 1])
        #expect(BriefMap.parts(of: BriefLocation(path: "src/a.swift", line: 21, side: .left), in: diff).map(\.hunk) == [1])
        #expect(BriefMap.parts(of: BriefLocation(path: "src/a.swift", line: 10), in: diff).isEmpty)
        #expect(BriefMap.parts(of: BriefLocation(path: "src/a.swift"), in: diff).map(\.hunk) == [0, 1])
        #expect(BriefMap.parts(of: BriefLocation(path: "new.txt"), in: diff) == [DiffPart(path: "new.txt", hunk: nil)])
        #expect(BriefMap.parts(of: BriefLocation(path: "elsewhere.txt"), in: diff).isEmpty)
    }

    @Test func whatNoGroupPointsAtIsListedInTheDiffsOrder() {
        let map = [BriefGroup(id: "G1", title: "t", order: 1, locations: [BriefLocation(path: "src/a.swift", line: 22)])]
        #expect(BriefMap.uncovered(by: map, in: diff) == [
            DiffPart(path: "src/a.swift", hunk: 0), DiffPart(path: "new.txt", hunk: nil), DiffPart(path: "img.png", hunk: nil),
        ])
        let whole = [BriefGroup(id: "G1", title: "t", order: 1, locations: ["src/a.swift", "new.txt", "img.png"].map { BriefLocation(path: $0) })]
        #expect(BriefMap.uncovered(by: whole, in: diff).isEmpty)
    }

    @Test func anExcerptMarksTheLinesAndKeepsAFewAround() throws {
        let excerpts = BriefMap.excerpts(for: BriefLocation(path: "src/a.swift", line: 22), in: diff)
        let excerpt = try #require(excerpts.first)
        #expect(excerpts.count == 1)
        #expect(excerpt.header == "@@ -20,3 +21,3 @@")
        #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["new"])
        #expect(excerpt.rows.map(\.text) == ["twenty", "old", "new", "twentytwo"])

        let removed = BriefMap.excerpts(for: BriefLocation(path: "src/a.swift", line: 21, side: .left), in: diff)
        #expect(removed.first?.rows.filter(\.quoted).map(\.text) == ["old"])
        // A whole-file location shows each hunk whole, nothing marked.
        let whole = BriefMap.excerpts(for: BriefLocation(path: "src/a.swift"), in: diff)
        #expect(whole.count == 2 && whole.allSatisfy { !$0.rows.contains(where: \.quoted) })
    }

    @Test func aFileWithoutHunksSaysWhatChanged() {
        #expect(BriefMap.note(for: "new.txt", in: diff) == "Renamed from old.txt, content unchanged")
        #expect(BriefMap.note(for: "img.png", in: diff) == "Binary file")
        #expect(BriefMap.note(for: "src/a.swift", in: diff) == nil)
        #expect(BriefMap.excerpt(of: DiffPart(path: "new.txt", hunk: nil), in: diff) == nil)
        #expect(BriefMap.excerpt(of: DiffPart(path: "src/a.swift", hunk: 0), in: diff)?.rows.count == 4)
    }
}

@Suite struct CommitsContextTests {
    private func log(_ commits: [(String, String)]) -> Data {
        Data(commits.map { "\($0.0)\0Ann\02026-12-01T10:00:00+01:00\0\($0.1)\n\0" }.joined().utf8)
    }

    @Test func listsTheCommitsOldestFirst() {
        let context = CommitsContext.make(log: log([("bbb", "Second\n\nBody"), ("aaa", "First")]), total: 2)
        #expect(context.commits.map(\.id) == ["aaa", "bbb"])
        #expect(context.commits[1].message == "Second\n\nBody")
        #expect(context.commits[0].author == "Ann")
        #expect(context.commits[0].date == "2026-12-01T10:00:00+01:00")
        #expect(context.note == nil)
    }

    @Test func saysWhatWasLeftOutOrCut() {
        let long = String(repeating: "é", count: CommitsContext.messageLimit)
        let context = CommitsContext.make(log: log([("aaa", long)]), total: 900)
        let message = context.commits[0].message
        #expect(message.hasSuffix("\n[cut]"))
        #expect(message.dropLast("\n[cut]".count).utf8.count <= CommitsContext.messageLimit)
        #expect(context.note == "The pull request has 900 commits; only the newest 1 are listed. One message was cut to 4096 bytes, marked [cut].")
    }

    @Test func theWorktreeGetsThePullRequestsCommits() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n"])
        try await remote.commit("base")
        try await remote.run("checkout", "--quiet", "-B", "pr-4", "main")
        try await remote.write(["a.txt": "two\n"])
        try await remote.commit("First change\n\nWith a body.")
        try await remote.write(["a.txt": "three\n"])
        let head = try await remote.commit("Second change")
        try await remote.publish(4)
        try await remote.run("checkout", "--quiet", "main")

        let prepared = try await remote.prepare(4)
        let data = try Data(contentsOf: prepared.url.appending(path: ".prpatrol/context/commits.json"))
        let context = try JSONDecoder().decode(CommitsContext.self, from: data)
        #expect(context.commits.map(\.message) == ["First change\n\nWith a body.", "Second change"])
        #expect(context.commits.last?.id == head)
        #expect(context.note == nil)
    }
}

@Suite struct BriefContractTests {
    private let harness = Harness(id: "h", name: "H", body: "Do the review.")

    @Test func aBriefIsAskedForBeforeTheFindingsUnlessItIsOff() throws {
        var parameters = PromptRenderer.Parameters.sample
        let prompt = PromptRenderer.render(harness, parameters)
        let brief = try #require(prompt.range(of: "## Change Brief"))
        let findings = try #require(prompt.range(of: "## Findings file"))
        #expect(brief.lowerBound < findings.lowerBound)
        #expect(prompt.contains("`.prpatrol/brief.json`"))
        #expect(prompt.contains(".prpatrol/context/commits.json"))
        #expect(prompt.contains("`.prpatrol/context/pr.json`: title, author, labels and description."))
        #expect(!prompt.contains("commit ids"))
        #expect(!prompt.contains("prpatrol-brief"))

        parameters.mode = .headless
        #expect(PromptRenderer.render(harness, parameters).contains("fenced block tagged `prpatrol-brief`"))

        parameters.brief = false
        let without = PromptRenderer.render(harness, parameters)
        #expect(!without.contains("Change Brief") && !without.contains("brief.json"))
        #expect(without.contains(".prpatrol/context/commits.json"))
    }

    @Test func theBriefExampleIsAValidShape() throws {
        let section = PromptRenderer.briefSection(.sample)
        var json = try #require(section.components(separatedBy: "```json\n").last?.components(separatedBy: "\n```").first)
        for (choices, pick) in [
            ("\"description | commit <id>\"", "\"description\""), ("\"implemented | partial | not_found\"", "\"partial\""),
            ("\"security | migration | public_api | concurrency | other\"", "\"migration\""),
        ] {
            json = json.replacingOccurrences(of: choices, with: pick)
        }
        let document = try BriefParser.parse(Data(json.utf8))
        #expect(document.claims.first?.status == .partial)
        #expect(document.map.first?.locations == [BriefLocation(path: "src/x.ts")])
    }

    @Test func theHarnessSaysWhetherItsReviewsWriteABriefAndARecheckNeverDoes() throws {
        #expect(harness.writesBrief && harness.writesBrief(chosen: nil))
        #expect(!harness.writesBrief(chosen: false))
        var off = harness
        off.brief = false
        let text = try off.text()
        #expect(text.contains("brief: false"))
        #expect(try Harness(parsing: text).writesBrief == false)
        #expect(try Harness(parsing: harness.text()).brief == nil)
        #expect(!(try harness.text()).contains("brief"))

        let recheck = HarnessTemplate.recheckEarlierFindings.harness(id: HarnessTemplate.recheckID, name: "Re-check")
        #expect(recheck.brief == false)
        // An older Re-check file, made before the flag, still writes none.
        var older = recheck
        older.brief = nil
        #expect(!older.writesBrief(chosen: nil) && !older.writesBrief(chosen: true))
    }

    @Test func aRunRecordKeepsWhatItsBriefCameTo() async throws {
        let state = try StateStore()
        var run = RunRecord(id: "r1", prKey: "k", harnessId: "h", agent: .claude, mode: .headless, startedAt: Date(), headSha: "abc")
        run.brief = true
        run.briefState = BriefState.none
        try await state.save(run)
        let document = try BriefParser.parse(try brief([
            "claims": [["id": "C1", "claim": "c", "status": "not_found", "evidence": "e"],
                       ["id": "C2", "claim": "c", "status": "partial", "evidence": "e"],
                       ["id": "C3", "claim": "c", "status": "not_found", "evidence": "e"]],
        ]))
        _ = try await state.modifyRun("r1") { $0.noteBrief(document) }
        var stored = try #require(try await state.run("r1"))
        #expect(stored.brief == true && stored.briefState == .valid)
        #expect(stored.claimsNotFound == 2 && stored.claimsPartial == 1 && stored.splitProposed == false)
        #expect(RunRequest(repeating: stored).brief == true)

        _ = try await state.modifyRun("r1") { $0.noteBrief(nil) }
        stored = try #require(try await state.run("r1"))
        #expect(stored.briefState == .invalid && stored.claimsNotFound == nil)
    }
}

@Suite struct BriefStandingTests {
    private let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 7)
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func world(head: String = "h2", fingerprint: String? = "f2") async throws -> StateStore {
        let state = try StateStore()
        var pr = PRRecord(
            ref: ref, summary: PullRequestSummary(number: 7, title: "t", author: "other", headOid: head, baseRefName: "main"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        pr.diffFingerprint = fingerprint
        try await state.save(pr)
        return state
    }

    private func run(
        _ id: String, minute: Double, status: RunStatus = .findingsReady, harness: String = "deep", brief: Bool? = true,
        state: BriefState? = nil, head: String = "h2", fingerprint: String? = "f2", notFound: Int? = nil, split: Bool? = nil
    ) -> RunRecord {
        var run = RunRecord(
            id: id, prKey: ref.key, harnessId: harness, agent: .claude, mode: .headless, status: status,
            startedAt: start.addingTimeInterval(minute * 60), headSha: head
        )
        run.brief = brief
        run.briefState = state
        run.fingerprint = fingerprint
        run.claimsNotFound = notFound
        run.splitProposed = split
        return run
    }

    private func standing(_ state: StateStore) async throws -> BriefStanding {
        BriefStanding(try #require(try await state.overviews().first))
    }

    @Test func withNoReviewThereIsNothingToShowAndReviewIsOffered() async throws {
        let standing = try await standing(try await world())
        #expect(standing.run == nil && !standing.writing && standing.newestWroteNone && standing.current == nil)
    }

    @Test func aReviewUnderWaySaysItIsWritingUntilItsBriefArrives() async throws {
        let state = try await world()
        try await state.save(run("a", minute: 1, status: .running, state: BriefState.none))
        var standing = try await standing(state)
        #expect(standing.writing && !standing.newestWroteNone && standing.run == nil)

        _ = try await state.modifyRun("a") { $0.briefState = .valid }
        standing = try await self.standing(state)
        #expect(!standing.writing && standing.running && standing.run?.id == "a")
    }

    @Test func theNewestBriefIsShownAndOnlyACurrentValidOneSignals() async throws {
        let state = try await world()
        try await state.save(run("old", minute: 1, state: .valid, notFound: 5))
        try await state.save(run("new", minute: 2, state: .valid, notFound: 2, split: true))
        try await state.save(run("recheck", minute: 3, harness: HarnessTemplate.recheckID, brief: false))
        var standing = try await standing(state)
        #expect(standing.run?.id == "new")
        // A re-check after it neither replaces it nor counts as a review that wrote none.
        #expect(!standing.newestWroteNone && !standing.stale)
        #expect(standing.rowLine == "2 claims not found · split proposed")

        try await state.save(run("off", minute: 4, brief: false))
        standing = try await self.standing(state)
        #expect(standing.run?.id == "new" && standing.newestWroteNone)

        try await state.save(run("bad", minute: 5, state: .invalid))
        standing = try await self.standing(state)
        #expect(standing.run?.id == "bad" && standing.current == nil && standing.rowLine == nil)
    }

    @Test func aRebaseLeavesTheBriefCurrentButNewContentMakesItStale() async throws {
        let rebased = try await world(head: "h3", fingerprint: "f2")
        try await rebased.save(run("a", minute: 1, state: .valid, head: "h2", fingerprint: "f2", notFound: 1))
        #expect(try await standing(rebased).current?.id == "a")
        #expect(try await standing(rebased).rowLine == "1 claim not found")

        let changed = try await world(head: "h3", fingerprint: "f3")
        try await changed.save(run("a", minute: 1, state: .valid, head: "h2", fingerprint: "f2", notFound: 1))
        let standing = try await standing(changed)
        #expect(standing.stale && standing.current == nil && standing.rowLine == nil && standing.run?.id == "a")

        // Without fingerprints, the head decides.
        let unknown = try await world(head: "h3", fingerprint: nil)
        try await unknown.save(run("a", minute: 1, state: .valid, head: "h2", fingerprint: nil))
        #expect(try await self.standing(unknown).stale)
    }

    @Test func approveNamesTheVerifyItemsNotOpenedYet() throws {
        let document = BriefDocument(overview: "o", verify: [
            BriefVerify(id: "V1", what: "a", why: .security), BriefVerify(id: "V2", what: "b", why: .migration),
            BriefVerify(id: "V4", what: "c", why: .concurrency),
        ])
        #expect(BriefStanding.notYetLookedAt(document, seen: ["V1"]) == "Not yet looked at: V2 (migration), V4 (concurrency)")
        #expect(BriefStanding.notYetLookedAt(document, seen: ["V1", "V2", "V4"]) == nil)
    }

    @Test func seenMarksSurviveAndGoWithTheirRun() async throws {
        let state = try await world()
        try await state.save(run("a", minute: 1, state: .valid))
        try await state.markBriefItemSeen(runID: "a", itemID: "V2", at: start)
        try await state.markBriefItemSeen(runID: "a", itemID: "V2", at: start.addingTimeInterval(60))
        try await state.markBriefItemSeen(runID: "a", itemID: "V1", at: start)
        #expect(try await state.briefItemsSeen(runID: "a") == ["V1", "V2"])
        try await state.deleteRun("a")
        #expect(try await state.briefItemsSeen(runID: "a").isEmpty)
    }
}

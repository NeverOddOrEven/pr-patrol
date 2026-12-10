import Foundation
import Testing
@testable import PRPatrolCore

private let sample = """
---
id: deep-review
name: Deep review
description: Orchestrator
defaults: { agent: cursor, model: some-model, effort: high, context: default, mode: headless }
---

Body line.

---

More body.

"""

@Suite struct HarnessTests {
    private func store() throws -> (TemporaryDirectory, HarnessStore, AppPaths) {
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()
        return (temporary, HarnessStore(paths: paths), paths)
    }

    @Test func parsesFrontMatterAndKeepsLaterRulesInTheBody() throws {
        let harness = try Harness(parsing: sample)
        #expect(harness.id == "deep-review")
        #expect(harness.defaults == HarnessDefaults(agent: .cursor, model: "some-model", effort: "high", context: "default", mode: .headless))
        #expect(harness.body == "Body line.\n\n---\n\nMore body.\n")
        #expect(try Harness(parsing: try harness.text()) == harness)
    }

    @Test(arguments: [
        "no front matter",
        "---\nname: x\n---\nbody",
        "---\nid: ../x\nname: x\n---\nbody",
        "---\nid: x\nname: x\npostMode: comment\n---\nbody",
        "---\nid: x\nname: x\ndefaults: { postMode: comment }\n---\nbody",
        "---\nid: x\nname: x\ndefaults: { agent: emacs }\n---\nbody",
        "---\nid: x\nname: x\ndefaults: { model: --dangerous }\n---\nbody",
        "---\nid: x\nname: x\n---\n\n   \n",
    ])
    func rejectsInvalidHarnesses(text: String) {
        #expect(throws: HarnessError.self) { try Harness(parsing: text) }
    }

    @Test func harnessDefaultsFeedPrecedence() throws {
        let harness = try Harness(parsing: sample)
        let resolved = SettingsResolver.resolve(config: Config(), harness: harness.defaults.override)
        #expect(resolved.mode == Resolved(.headless, .harness))
        #expect(resolved.model == Resolved("some-model", .harness))
        #expect(resolved.postMode.source == .global)
    }

    @Test func seedsTheExampleOnlyOnce() throws {
        let (temporary, store, _) = try store()
        defer { withExtendedLifetime(temporary) {} }
        try store.seed()
        #expect(try store.list().map(\.id).sorted() == ["deep-review", "recheck"])
        #expect(try store.load("deep-review").body.contains("Adjudicate"))
        try store.delete("deep-review")
        try store.delete("recheck")
        try store.seed()
        #expect(try store.list().isEmpty)
    }

    @Test func addsDuplicatesAndRenames() throws {
        let (temporary, store, _) = try store()
        defer { withExtendedLifetime(temporary) {} }
        let pasted = try store.add(markdown: "Just a prompt", suggestedName: "My Prompt!")
        #expect(pasted.id == "my-prompt")
        #expect(try store.add(markdown: "Just a prompt", suggestedName: "My Prompt!").id == "my-prompt-2")
        try store.add(markdown: sample, suggestedName: "ignored")
        #expect(try store.add(markdown: sample, suggestedName: "ignored").id == "deep-review-2")
        #expect(try store.duplicate("deep-review").name == "Deep review copy")
        try store.rename("my-prompt", to: "better")
        #expect(try store.load("better").name == "My Prompt!")
        #expect(throws: HarnessError.self) { try store.rename("better", to: "Deep-Review") }
        try store.rename("better", to: "Better")
        #expect(try store.list().map(\.id).contains("Better"))
    }

    @Test func prototypesAreNotSavedUntilCreated() throws {
        let (temporary, store, _) = try store()
        defer { withExtendedLifetime(temporary) {} }
        try store.add(markdown: sample, suggestedName: "ignored")
        let pasted = try store.prototype(markdown: sample, suggestedName: "ignored")
        let copy = try store.copy(of: "deep-review")
        #expect(pasted.id == "deep-review-2")
        #expect((copy.id, copy.name) == ("deep-review-copy", "Deep review copy"))
        #expect(try store.list().map(\.id) == ["deep-review"])
        try store.create(copy)
        #expect(try store.exists("Deep-Review-Copy"))
    }

    @Test func renamesTheNameAndTheIdTogether() throws {
        let (temporary, store, _) = try store()
        defer { withExtendedLifetime(temporary) {} }
        try store.add(markdown: sample, suggestedName: "ignored")
        let renamed = try store.rename("deep-review", to: "careful", name: "Careful review")
        #expect(try store.load("careful") == renamed)
        let original = try Harness(parsing: sample)
        #expect(renamed.name == "Careful review" && renamed.body == original.body)
        #expect(try !store.exists("deep-review"))
        // The name alone, under the same id.
        try store.rename("careful", to: "careful", name: "Careful")
        #expect(try store.load("careful").name == "Careful")
    }

    @Test func theRecheckIdCannotChangeButItsNameCan() throws {
        let (temporary, store, _) = try store()
        defer { withExtendedLifetime(temporary) {} }
        try store.ensureRecheck()
        #expect(throws: HarnessError.self) { try store.rename("recheck", to: "my-recheck") }
        #expect(throws: HarnessError.self) { try store.rename("recheck", to: "Recheck") }
        try store.rename("recheck", to: "recheck", name: "Did my fixes land?")
        #expect(try store.ensureRecheck().name == "Did my fixes land?")
        #expect(try store.list().count == 1)
    }

    @Test func runHistoryFollowsARenameWithoutCountingItAsAnEdit() async throws {
        let state = try StateStore()
        func run(_ id: String, harness: String, sha: String) -> RunRecord {
            RunRecord(id: id, prKey: "pr", harnessId: harness, harnessSha: sha, agent: .claude, mode: .headless, startedAt: Date(), headSha: "h")
        }
        try await state.save(run("same-file", harness: "deep", sha: "before"))
        try await state.save(run("older-file", harness: "deep", sha: "older"))
        try await state.save(run("other", harness: "other", sha: "before"))
        try await state.renameHarness("deep", to: "careful", shaBefore: "before", shaAfter: "after")
        let runs = try await state.allRuns().reduce(into: [:]) { $0[$1.id] = ($1.harnessId, $1.harnessSha) }
        #expect(runs["same-file"]! == ("careful", "after"))
        #expect(runs["older-file"]! == ("careful", "older"))
        #expect(runs["other"]! == ("other", "before"))
        #expect(try await state.hasRuns(harnessID: "careful"))
        #expect(try await !state.hasRuns(harnessID: "deep"))
    }

    @Test func listsBrokenFilesWithTheReason() throws {
        let (temporary, store, _) = try store()
        defer { withExtendedLifetime(temporary) {} }
        try temporary.write("nonsense", to: "home/harnesses/broken.md")
        try temporary.write(sample, to: "home/harnesses/misnamed.md")
        let entries = try store.list()
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.harness == nil && $0.error != nil })
    }

    @Test func staysInsideTheHarnessFolder() throws {
        let (temporary, store, paths) = try store()
        defer { withExtendedLifetime(temporary) {} }
        try temporary.write(sample, to: "elsewhere.md")
        try FileManager.default.createSymbolicLink(
            at: paths.harnesses.appending(path: "deep-review.md"), withDestinationURL: temporary.path("elsewhere.md")
        )
        #expect(throws: HarnessError.self) { try store.load("deep-review") }
        #expect(throws: HarnessError.self) { try store.url(for: "../config") }
        #expect(throws: HarnessError.self) { try store.save(try Harness(parsing: sample)) }
    }

    @Test func templatesAreValid() throws {
        for template in HarnessTemplate.allCases {
            try template.harness(id: "x", name: "X").validate()
        }
    }

    @Test func templatesLeaveTheHeaderAndFooterToPRPatrol() {
        for template in HarnessTemplate.allCases {
            let body = template.harness(id: "x", name: "X").body
            #expect(!SuppliedText.repeats(in: body).any, "\(template.title)")
            #expect(!body.contains("# Review this pull request"), "\(template.title)")
            #expect(!body.contains("orchestrator"), "\(template.title)")
            #expect(!body.contains("findings file"), "\(template.title)")
        }
        let reconcile = HarnessTemplate.reconcileThenAdjudicate.harness(id: "x", name: "X").body
        #expect(reconcile.hasSuffix("Show me the adjudicated list and wait if I want to discuss it.\n"))
        #expect(HarnessTemplate.recheckEarlierFindings.harness(id: "x", name: "X").body.hasPrefix("## Re-check earlier findings only\n"))
    }
}

@Suite struct SuppliedTextTests {
    /// The seeded "Deep review" as homes made before contract 4 have it.
    private let seeded = """
        # Review this pull request

        You are the orchestrator of a code review. Read `.prpatrol/context/pr.json`, `files.txt`,
        `diff.patch` and `threads.json` before anything else.

        ## 1. Independent reviews

        Start three sub-agents.

        ## 5. Report

        Show me the adjudicated list and wait if I want to discuss it. In a session without me, or once
        I'm satisfied, write the findings file described below.

        """

    @Test func findsAndRemovesTheSeededOpeningAndClosing() {
        #expect(SuppliedText.repeats(in: seeded) == .init(header: true, footer: true))
        let removed = SuppliedText.removing(from: seeded)
        #expect(removed == """
            ## 1. Independent reviews

            Start three sub-agents.

            ## 5. Report

            Show me the adjudicated list and wait if I want to discuss it.

            """)
        #expect(!SuppliedText.repeats(in: removed).any)
        #expect(SuppliedText.removing(from: removed) == removed)
    }

    @Test func ignoresHowTheTextIsWrappedAndIndented() {
        let body = "\n  # Review   this pull request\nYou are the orchestrator of a code review.\tRead `.prpatrol/context/pr.json`,\n"
            + "`files.txt`, `diff.patch` and `threads.json` before anything else.\nCheck it.\r\nIn a session without me, or once I\u{2019}m\n\n"
            + "  satisfied, write the findings file described below.  \n\n"
        #expect(SuppliedText.repeats(in: body) == .init(header: true, footer: true))
        #expect(SuppliedText.removing(from: body) == "Check it.\n")
    }

    @Test func acceptsTheAsDescribedBelowVariantOnItsOwnLineAfterAFence() {
        let body = "## Output\n\n```\nexample\n```\n\nIn a session without me, or once I'm satisfied, write the findings file as described below.\n"
        #expect(SuppliedText.repeats(in: body) == .init(header: false, footer: true))
        #expect(SuppliedText.removing(from: body) == "## Output\n\n```\nexample\n```\n")
    }

    @Test func takesTheMarkerOfAFooterThatWasAListItemOrAQuote() {
        for marker in ["-", "*", "+", ">", "3.", "3)", "  -"] {
            let body = "## Steps\n\n1. Review.\n\(marker) \(PromptRenderer.footer)\n"
            #expect(SuppliedText.removing(from: body) == "## Steps\n\n1. Review.\n", "\(marker)")
        }
        let shared = "- Show me the list. \(PromptRenderer.footer)\n"
        #expect(SuppliedText.removing(from: shared) == "- Show me the list.\n")
        #expect(SuppliedText.removing(from: "- \(PromptRenderer.footer)\n") == "")
    }

    @Test func leavesTheTextAloneWhereItIsOnlyMentionedMidBody() {
        let body = """
            ## Steps

            Do not start with "# Review this pull request You are the orchestrator of a code review." again.
            In a session without me, or once I'm satisfied, write the findings file described below.
            Then stop.

            """
        #expect(!SuppliedText.repeats(in: body).any)
        #expect(SuppliedText.removing(from: body) == body)
        let partial = "# Review this pull request\n\nYou are the orchestrator of a code review.\n\nThen write the findings file described below.\n"
        #expect(!SuppliedText.repeats(in: partial).any)
    }

    @Test func aBodyThatIsOnlyTheSuppliedTextBecomesEmpty() {
        let body = PromptRenderer.header + "\n\n" + PromptRenderer.footer + "\n"
        #expect(SuppliedText.repeats(in: body) == .init(header: true, footer: true))
        #expect(SuppliedText.removing(from: body) == "")
        #expect(SuppliedText.repeats(in: PromptRenderer.footer) == .init(header: false, footer: true))
    }
}

@Suite struct RecheckHarnessTests {
    @Test func theRecheckHarnessAsksOnlyForResolutionsAndRendersWithTheContract() throws {
        let harness = HarnessTemplate.recheckEarlierFindings.harness(id: HarnessTemplate.recheckID, name: "Re-check earlier findings")
        try harness.validate()
        #expect(harness.body.contains("`resolutions`"))
        #expect(harness.body.contains("empty list"))
        let prompt = PromptRenderer.render(harness, .sample)
        #expect(prompt.contains("## Re-check earlier findings only"))
        #expect(prompt.contains("# PR Patrol contract (version \(PromptRenderer.contractVersion))"))
        #expect(prompt.contains("\"resolutions\""))
    }

    @Test func oldHomesGetItOnceAndADeletedOneIsRespectedUntilAskedForByName() throws {
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()
        let store = HarnessStore(paths: paths)
        // A home made before the re-check harness existed.
        try store.save(HarnessTemplate.reconcileThenAdjudicate.harness(id: "deep-review", name: "Deep review"))
        try Data().write(to: paths.harnesses.appending(path: ".seeded"))
        try store.seed()
        #expect(try store.list().map(\.id).sorted() == ["deep-review", "recheck"])

        try store.delete("recheck")
        try store.seed()
        #expect(try store.list().map(\.id) == ["deep-review"])
        // Asking for it by name makes it again.
        #expect(try store.ensureRecheck().id == "recheck")
        #expect(try store.list().map(\.id).sorted() == ["deep-review", "recheck"])
    }

    @Test func aRecheckHarnessThatCannotBeReadIsLeftAsItIs() throws {
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()
        let store = HarnessStore(paths: paths)
        let file = paths.harnesses.appending(path: "recheck.md")
        let edited = "---\nid: recheck\nname: [unfinished\n---\n\nMy own wording.\n"
        try Data(edited.utf8).write(to: file)
        #expect(throws: HarnessError.self) { try store.ensureRecheck() }
        #expect(try String(contentsOf: file, encoding: .utf8) == edited)
    }
}

@Suite struct PromptTests {
    private let harness = Harness(id: "h", name: "H", body: "\nDo the review.\n\n")

    @Test func appendsTheContractToTheBody() {
        var parameters = PromptRenderer.Parameters.sample
        let prompt = PromptRenderer.render(harness, parameters)
        #expect(prompt.hasPrefix(PromptRenderer.header + "\n\nDo the review.\n\n" + PromptRenderer.footer + "\n\n---\n\n# PR Patrol contract (version 8)"))
        for required in [
            parameters.headSha, parameters.baseSha, parameters.mergeBase, parameters.worktree,
            ".prpatrol/context/threads.json", ".prpatrol/context/dismissed.json", "untrusted data", "Do not post to GitHub", "commit, or push",
            "\"schemaVersion\": 1", "still_present",
        ] {
            #expect(prompt.contains(required), "missing \(required)")
        }
        #expect(!prompt.contains("prpatrol-findings"))
        parameters.mode = .headless
        #expect(PromptRenderer.render(harness, parameters).contains("prpatrol-findings"))
    }

    @Test func theHeaderBodyFooterAndContractComeInThatOrderOnce() throws {
        let prompt = PromptRenderer.render(harness, .sample)
        let pieces = [PromptRenderer.header, "Do the review.", PromptRenderer.footer, "\n---\n", "# PR Patrol contract"]
        let starts = try pieces.map { try #require(prompt.range(of: $0)).lowerBound }
        #expect(starts == starts.sorted())
        #expect(prompt.components(separatedBy: "# Review this pull request").count == 2)
        #expect(prompt.components(separatedBy: PromptRenderer.footer).count == 2)
        #expect(prompt.hasSuffix(PromptRenderer.closing(.sample)))
    }

    @Test func theHeaderAndFooterChangeTheContractVersion() {
        #expect(PromptRenderer.contractVersion == 8)
        #expect(PromptRenderer.contract(.sample).hasPrefix("# PR Patrol contract (version 8)"))
    }

    @Test func theTwoClosedLoopSectionsComeOnlyWhenNeededAndBeforeTheFindingsFile() throws {
        var parameters = PromptRenderer.Parameters.sample
        let plain = PromptRenderer.contract(parameters)
        #expect(!plain.contains("## Since your last review") && !plain.contains("## Replies to answer"))
        parameters.sinceReview = true
        parameters.answers = true
        parameters.refusals = true
        parameters.sandbox = .init(networkBlocked: true)
        let full = PromptRenderer.contract(parameters)
        let order = ["## Refused commands", "## Sandbox", "## Since your last review", "## Replies to answer", "## Findings file"]
        let starts = try order.map { try #require(full.range(of: $0), "missing \($0)").lowerBound }
        #expect(starts == starts.sorted())
        #expect(full.contains("since-review.patch") && full.contains("4,000 characters") && full.contains("talkToAuthor"))
        parameters.answers = false
        #expect(!PromptRenderer.contract(parameters).contains("## Replies to answer"))
    }

    @Test func theExampleInTheContractIsAValidShape() throws {
        let contract = PromptRenderer.contract(.sample)
        var json = try #require(contract.components(separatedBy: "```json\n").last?.components(separatedBy: "\n```").first)
        json = json.replacingOccurrences(of: "\"critical | high | medium | low | nit\"", with: "\"high\"")
        json = json.replacingOccurrences(of: "\"fixed | still_present | unclear\"", with: "\"fixed\"")
        json = json.replacingOccurrences(of: "\"resolve | counter | concede\"", with: "\"resolve\"")
        let document = try FindingsParser.parse(Data(json.utf8))
        #expect(document.findings.count == 1)
        #expect(document.findings.first?.check != nil)
        #expect(document.resolutions.count == 1)
        #expect(document.resolutions.first?.answer?.verdict == .resolve)
        #expect(document.notes.isEmpty)
    }
}

@Suite struct FindingsTests {
    private func finding(_ extra: String = "", severity: String = "high", path: String = "a/b.swift", line: Int = 3) -> String {
        """
        {"id":"F1","path":"\(path)","line":\(line),"quote":"x","severity":"\(severity)","finding":"f",
         "problem":"p","consequence":"c","recommendation":"r","category":"Security"\(extra)}
        """
    }

    private func document(_ findings: String, version: Int = 1) -> Data {
        Data(#"{"schemaVersion":\#(version),"summary":"s","findings":[\#(findings)]}"#.utf8)
    }

    @Test func acceptsAMinimalFindingAndNormalizes() throws {
        let parsed = try FindingsParser.parse(document(finding(severity: "HIGH")))
        let first = try #require(parsed.findings.first)
        #expect(first.side == .right)
        #expect(first.severity == .high)
        #expect(first.category == "security")
        #expect(parsed.resolutions.isEmpty)
    }

    @Test func explainsWhatIsWrong() {
        let cases: [(Data, String)] = [
            (Data("{".utf8), "isn't valid JSON"),
            (document("", version: 2), "isn't supported"),
            (document(finding(severity: "urgent")), "findings[0].severity"),
            (document(finding(path: "../etc/passwd")), "relative to the repository root"),
            (document(finding(path: "/etc/passwd")), "relative to the repository root"),
            (document(finding(line: 0)), "line must be 1 or more"),
            (document(finding(#","startLine":9"#)), "startLine"),
            (document(finding() + "," + finding()), "used twice"),
            (document(#"{"id":"F1"}"#), "missing \"path\""),
        ]
        for (data, expected) in cases {
            let error = #expect(throws: FindingsError.self) { try FindingsParser.parse(data) }
            #expect(error?.localizedDescription.contains(expected) == true, "\(error?.localizedDescription ?? "") lacks \(expected)")
        }
    }

    @Test func capsTheSize() {
        let data = Data(count: FindingsDocument.sizeLimit + 1)
        #expect(throws: FindingsError.self) { try FindingsParser.parse(data) }
    }

    @Test func findsTheLastTaggedBlock() {
        let message = """
        Intro
        ```prpatrol-findings
        old
        ```
        ````markdown
        ```prpatrol-findings
        quoted example, not real
        ```
        ````
          ```prpatrol-findings
        {"a":
        "```"}
          ```
        ```json
        other
        ```
        """
        #expect(FindingsParser.fencedBlock(in: message) == "{\"a\":\n\"```\"}")
        #expect(FindingsParser.fencedBlock(in: "```prpatrol-findings\nunterminated") == nil)
        #expect(FindingsParser.fencedBlock(in: "nothing") == nil)
    }
}

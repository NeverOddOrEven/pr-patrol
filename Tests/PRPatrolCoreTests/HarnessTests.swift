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
}

@Suite struct RecheckHarnessTests {
    @Test func theRecheckHarnessAsksOnlyForResolutionsAndRendersWithTheContract() throws {
        let harness = HarnessTemplate.recheckEarlierFindings.harness(id: HarnessTemplate.recheckID, name: "Re-check earlier findings")
        try harness.validate()
        #expect(harness.body.contains("`resolutions`"))
        #expect(harness.body.contains("empty list"))
        let prompt = PromptRenderer.render(harness, .sample)
        #expect(prompt.contains("# Re-check earlier findings"))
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
        #expect(prompt.hasPrefix("Do the review.\n\n---\n\n# PR Patrol contract (version 3)"))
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

    @Test func theExampleInTheContractIsAValidShape() throws {
        let contract = PromptRenderer.contract(.sample)
        var json = try #require(contract.components(separatedBy: "```json\n").last?.components(separatedBy: "\n```").first)
        json = json.replacingOccurrences(of: "\"critical | high | medium | low | nit\"", with: "\"high\"")
        json = json.replacingOccurrences(of: "\"fixed | still_present | unclear\"", with: "\"fixed\"")
        let document = try FindingsParser.parse(Data(json.utf8))
        #expect(document.findings.count == 1)
        #expect(document.resolutions.count == 1)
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

import Foundation
import Testing
@testable import PRPatrolCore

private let patch = """
diff --git a/src/a.swift b/src/a.swift
index 111..222 100644
--- a/src/a.swift
+++ b/src/a.swift
@@ -1,6 +1,7 @@
 one
 two
-three
+three changed
+three more
 four
 five
 six
@@ -40,3 +41,3 @@
 forty
-forty-one
+forty-one changed
 forty-two
diff --git a/old.txt b/new.txt
similarity index 90%
rename from old.txt
rename to new.txt
--- a/old.txt
+++ b/new.txt
@@ -1,2 +1,2 @@
 keep
-gone
+here
diff --git a/dead.txt b/dead.txt
deleted file mode 100644
--- a/dead.txt
+++ /dev/null
@@ -1,2 +0,0 @@
-first
-second

"""

private func finding(_ path: String, line: Int, side: DiffSide = .right, startLine: Int? = nil) -> ReviewFinding {
    ReviewFinding(id: "f", path: path, line: line, startLine: startLine, side: side, quote: "x", finding: "t")
}

@Suite struct FindingContextTests {
    private let diff = UnifiedDiff.parse(Data(patch.utf8))

    @Test func showsTheHunkWithTheQuotedLinesMarked() throws {
        let excerpt = try #require(FindingContext.excerpt(for: finding("src/a.swift", line: 4), anchor: nil, in: diff))
        #expect(excerpt.header == "@@ -1,6 +1,7 @@")
        let quoted = excerpt.rows.filter(\.quoted)
        #expect(quoted.map(\.text) == ["three more"])
        #expect(quoted.first?.kind == .added)
        #expect(!excerpt.cutBefore && !excerpt.cutAfter)
    }

    @Test func aMultiLineQuoteMarksEveryLineOfIt() throws {
        let excerpt = try #require(FindingContext.excerpt(for: finding("src/a.swift", line: 4, startLine: 3), anchor: nil, in: diff))
        #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["three changed", "three more"])
    }

    @Test func theAnchorWinsOverWhatTheAgentSaid() throws {
        let anchor = Anchor(start: nil, end: 2, corrected: true)
        let excerpt = try #require(FindingContext.excerpt(for: finding("src/a.swift", line: 4), anchor: anchor, in: diff))
        #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["two"])
    }

    @Test func picksTheRightHunkOfSeveral() throws {
        let excerpt = try #require(FindingContext.excerpt(for: finding("src/a.swift", line: 42), anchor: nil, in: diff))
        #expect(excerpt.header == "@@ -40,3 +41,3 @@")
        #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["forty-one changed"])
    }

    @Test func aLeftSideFindingQuotesRemovedLines() throws {
        let excerpt = try #require(FindingContext.excerpt(for: finding("src/a.swift", line: 3, side: .left), anchor: nil, in: diff))
        #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["three"])
        #expect(excerpt.rows.filter(\.quoted).allSatisfy { $0.kind == .removed })
    }

    @Test func findsARenamedFileByEitherName() throws {
        for name in ["new.txt", "old.txt"] {
            let excerpt = try #require(FindingContext.excerpt(for: finding(name, line: 2), anchor: nil, in: diff))
            #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["here"])
        }
    }

    @Test func aDeletedFileHasOnlyItsLeftSide() throws {
        let excerpt = try #require(FindingContext.excerpt(for: finding("dead.txt", line: 2, side: .left), anchor: nil, in: diff))
        #expect(excerpt.rows.filter(\.quoted).map(\.text) == ["second"])
        #expect(FindingContext.excerpt(for: finding("dead.txt", line: 2), anchor: nil, in: diff) == nil)
    }

    @Test func aQuoteOutsideTheDiffHasNoExcerpt() {
        #expect(FindingContext.excerpt(for: finding("src/a.swift", line: 20), anchor: nil, in: diff) == nil)
        #expect(FindingContext.excerpt(for: finding("missing.swift", line: 1), anchor: nil, in: diff) == nil)
    }

    @Test func aLongHunkIsCutAroundTheQuote() throws {
        let lines = (1...100).map { " line \($0)" }.joined(separator: "\n")
        let long = UnifiedDiff.parse(Data("diff --git a/big b/big\n--- a/big\n+++ b/big\n@@ -1,100 +1,100 @@\n\(lines)\n".utf8))
        let excerpt = try #require(FindingContext.excerpt(for: finding("big", line: 50), anchor: nil, in: long))
        #expect(excerpt.rows.count == 2 * FindingContext.margin + 1)
        #expect(excerpt.cutBefore && excerpt.cutAfter)
    }

    @Test func aSuggestionIsShownAsTheChangeItMakes() {
        let rows = FindingContext.suggestionRows(quote: "a()\nb()\n", suggestion: "c()")
        #expect(rows.map(\.kind) == [.removed, .removed, .added])
        #expect(rows.map(\.text) == ["a()", "b()", "c()"])
    }

    @Test func confidenceFallsIntoThreeSteps() {
        #expect(Confidence(0.8) == .high)
        #expect(Confidence(0.79) == .medium)
        #expect(Confidence(0.5) == .medium)
        #expect(Confidence(0.49) == .low)
        #expect(Confidence(nil) == nil)
        #expect(Confidence.low < .high)
    }
}

@Suite struct FindingLinksTests {
    private let sha = String(repeating: "a", count: 40)

    @Test func buildsAPermalinkFromThePRAddressWithTheCommit() throws {
        let url = try #require(FindingLinks.github(prURL: "https://github.com/org/repo/pull/12", path: "src/My File.swift", line: 7, sha: sha))
        #expect(url.absoluteString == "https://github.com/org/repo/blob/\(sha)/src/My%20File.swift#L7")
    }

    @Test func encodesPathCharactersThatWouldChangeTheAddress() throws {
        let url = try #require(FindingLinks.github(prURL: "https://ghe.example.com/o/r/pull/1", path: "a#b/c?d/e%f", line: 1, sha: sha))
        #expect(url.absoluteString == "https://ghe.example.com/o/r/blob/\(sha)/a%23b/c%3Fd/e%25f#L1")
    }

    @Test func refusesWhatItCannotBuildSafely() {
        #expect(FindingLinks.github(prURL: "https://github.com/org/repo", path: "a", line: 1, sha: sha) == nil)
        #expect(FindingLinks.github(prURL: "https://github.com/o/r/pull/1", path: "a", line: 0, sha: sha) == nil)
        #expect(FindingLinks.github(prURL: "https://github.com/o/r/pull/1", path: "a//b", line: 1, sha: sha) == nil)
        #expect(FindingLinks.github(prURL: "https://github.com/o/r/pull/1", path: "a", line: 1, sha: "../x") == nil)
        #expect(FindingLinks.github(prURL: "file:///o/r/pull/1", path: "a", line: 1, sha: sha) == nil)
    }
}

@Suite struct WorktreeFileTests {
    @Test func opensOnlyFilesThatReallyAreInsideTheWorktree() throws {
        let temporary = try TemporaryDirectory()
        let worktree = temporary.path("wt")
        try FileManager.default.createDirectory(at: worktree.appending(path: "src"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: worktree.appending(path: "src/a.swift"))
        try Data("secret".utf8).write(to: temporary.path("outside.txt"))
        try FileManager.default.createSymbolicLink(at: worktree.appending(path: "link.txt"), withDestinationURL: temporary.path("outside.txt"))
        try FileManager.default.createSymbolicLink(at: worktree.appending(path: "dir"), withDestinationURL: temporary.path(""))

        #expect(FindingLinks.worktreeFile(path: "src/a.swift", worktree: worktree) != nil)
        #expect(FindingLinks.worktreeFile(path: "src/missing.swift", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "../outside.txt", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "src/../../outside.txt", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "link.txt", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "dir/outside.txt", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "/etc/hosts", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "~/x", worktree: worktree) == nil)
        #expect(FindingLinks.worktreeFile(path: "", worktree: worktree) == nil)
    }

    @Test func opensRegularFilesOnlyAndTheFileALinkLeadsTo() throws {
        let temporary = try TemporaryDirectory()
        let worktree = temporary.path("wt")
        try FileManager.default.createDirectory(at: worktree.appending(path: "Looks.app"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: worktree.appending(path: "run.command"))
        try FileManager.default.createSymbolicLink(atPath: worktree.appending(path: "readme.txt").path, withDestinationPath: "run.command")

        #expect(FindingLinks.worktreeFile(path: "Looks.app", worktree: worktree) == nil)
        let opened = try #require(FindingLinks.worktreeFile(path: "readme.txt", worktree: worktree))
        #expect(opened.lastPathComponent == "run.command")
        #expect(opened.path == FindingLinks.worktreeFile(path: "run.command", worktree: worktree)?.path)
    }
}

@Suite struct DismissedContextFileTests {
    @Test func theWorktreeCarriesWhatWasDismissedAndAnEmptyListWhenNothingWas() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "2\n"])
        let none = try await remote.prepare(1)
        let empty = try Data(contentsOf: none.url.appending(path: ".prpatrol/context/dismissed.json"))
        #expect(try JSONDecoder().decode([DismissedContext].self, from: empty).isEmpty)

        let told = DismissedContext(fingerprint: "fp", path: "a", finding: "Bad", reason: "on purpose")
        let some = try await remote.prepare(1, dismissed: [told])
        let data = try Data(contentsOf: some.url.appending(path: ".prpatrol/context/dismissed.json"))
        #expect(try JSONDecoder().decode([DismissedContext].self, from: data) == [told])
    }
}

@Suite struct EditorApplicationTests {
    @Test func findsAnEditorByNameOrPathAndNothingElse() throws {
        let temporary = try TemporaryDirectory()
        let home = temporary.path("home")
        let app = home.appending(path: "Applications/Zed.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(FindingLinks.editorApplication(named: "Zed", home: home) == app)
        #expect(FindingLinks.editorApplication(named: "Zed.app", home: home) == app)
        #expect(FindingLinks.editorApplication(named: app.path, home: home) == app)
        #expect(FindingLinks.editorApplication(named: "Nope", home: home) == nil)
        // Not a way to start something that isn't an application bundle.
        #expect(FindingLinks.editorApplication(named: "/bin/sh", home: home) == nil)
        #expect(FindingLinks.editorApplication(named: "../Zed", home: home) == nil)
        #expect(FindingLinks.editorApplication(named: "sub/Zed", home: home) == nil)
        #expect(FindingLinks.editorApplication(named: "", home: home) == nil)
    }

    @Test func withNoEditorSetTheFileOpensInThePlainTextEditorNeverItsOwnHandler() throws {
        let temporary = try TemporaryDirectory()
        let home = temporary.path("home")
        let app = home.appending(path: "Applications/Zed.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plain = URL(filePath: "/System/Applications/TextEdit.app")
        #expect(FindingLinks.editor(named: nil, plainText: plain, home: home) == .application(plain))
        #expect(FindingLinks.editor(named: "", plainText: plain, home: home) == .application(plain))
        #expect(FindingLinks.editor(named: nil, plainText: nil, home: home) == .reveal)
        #expect(FindingLinks.editor(named: "Zed", plainText: plain, home: home) == .application(app))
        #expect(FindingLinks.editor(named: "Nope", plainText: plain, home: home) == .missing("Nope"))
    }
}

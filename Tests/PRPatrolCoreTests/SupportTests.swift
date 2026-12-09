import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct ContainmentTests {
    private let temporary: TemporaryDirectory
    private let root: URL

    init() throws {
        temporary = try TemporaryDirectory()
        root = temporary.path("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @Test func acceptsPathsBelowTheDirectory() throws {
        try temporary.write("x", to: "root/a/b")
        #expect(AppPaths.isContained(root.appending(path: "a/b"), in: root))
        #expect(AppPaths.isContained(root.appending(path: "not/yet/created"), in: root))
    }

    @Test(arguments: ["root", "root-sibling/file", "root/../elsewhere", "elsewhere"])
    func rejectsPathsThatAreNotBelowIt(relative: String) {
        #expect(!AppPaths.isContained(temporary.url.appending(path: relative), in: root))
    }

    @Test func rejectsASymlinkThatLeavesTheDirectory() throws {
        let outside = temporary.path("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: outside)
        #expect(!AppPaths.isContained(root.appending(path: "link/file"), in: root))
    }

    @Test func rejectsADanglingSymlink() throws {
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "dangling"), withDestinationURL: temporary.path("nowhere")
        )
        #expect(!AppPaths.isContained(root.appending(path: "dangling"), in: root))
        #expect(!AppPaths.isContained(root.appending(path: "dangling/file"), in: root))
    }
}

@Suite struct RedactorTests {
    @Test(arguments: [
        "ghp_0123456789abcdefghij0123456789ABCDEF",
        "gho_0123456789abcdefghij0123456789ABCDEF",
        "github_pat_11ABCDEFG0123456789_abcdefghijklmnop",
        "sk-ant-api03-abcdefghijklmnopqrstuvwxyz",
    ])
    func removesRecognizableTokens(token: String) {
        #expect(Redactor().redact("before \(token) after") == "before [redacted] after")
    }

    @Test(arguments: [
        #"request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")"#,
        "curl -H 'Authorization: Bearer $TOKEN'",
        "Authorization: token <your token>",
        #"let url = "https://\(user):\(password)@example.com""#,
        "https://{user}:{password}@example.com",
    ])
    func leavesCodeThatOnlyNamesACredential(line: String) {
        #expect(Redactor().redact(line) == line)
    }

    @Test func removesCredentialsInHeadersAndURLs() {
        let redactor = Redactor()
        #expect(redactor.redact("Authorization: Bearer abc.def") == "Authorization: Bearer [redacted]")
        #expect(
            redactor.redact("https://x-access-token:secretvalue@github.com/o/r")
                == "https://[redacted]@github.com/o/r"
        )
    }

    @Test func removesRegisteredSecretsButLeavesCommitHashes() {
        var redactor = Redactor()
        let classic = "0123456789012345678901234567890123456789"
        let sha = "a525d56a525d56a525d56a525d56a525d56a525d"
        redactor.register(secret: classic)
        #expect(redactor.redact("\(classic) at \(sha)") == "[redacted] at \(sha)")
    }
}

@Suite struct FileLoggerTests {
    @Test func writesRedactedLinesToADatedFile() async throws {
        let temporary = try TemporaryDirectory()
        let logger = FileLogger(directory: temporary.url, now: { Date(timeIntervalSince1970: 1_700_000_000) })
        await logger.log(.info, "token ghp_0123456789abcdefghij0123456789ABCDEF")
        await logger.log(.error, "first\nsecond")

        let files = try FileManager.default.contentsOfDirectory(atPath: temporary.url.path)
        let name = try #require(files.first)
        #expect(files.count == 1)
        #expect(name.wholeMatch(of: /prpatrol-2023-11-1[45]\.log/) != nil)

        let lines = try String(contentsOf: temporary.path(name), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[0].hasSuffix("INFO token [redacted]"))
        #expect(lines[1].hasSuffix("ERROR first"))
        #expect(lines[2] == "    second")
    }
}

@Suite struct RootRelocatorTests {
    private let temporary: TemporaryDirectory

    init() throws {
        temporary = try TemporaryDirectory()
        try temporary.write("config", to: "old/config.yaml")
        try temporary.write("run", to: "old/runs/o/r/meta.json")
        try temporary.write("mine", to: "old/notes.txt")
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: temporary.path(relative).path)
    }

    @Test func movesOnlyPRPatrolsOwnEntries() throws {
        try RootRelocator.move(from: temporary.path("old"), to: temporary.path("new"))
        #expect(exists("new/config.yaml"))
        #expect(exists("new/runs/o/r/meta.json"))
        #expect(!exists("old/config.yaml"))
        #expect(exists("old/notes.txt"))
    }

    @Test func refusesToOverwriteExistingData() throws {
        try temporary.write("other", to: "new/config.yaml")
        #expect(throws: RootRelocator.Failure.destinationOccupied(["config.yaml"])) {
            try RootRelocator.move(from: temporary.path("old"), to: temporary.path("new"))
        }
        #expect(exists("old/runs/o/r/meta.json"))
    }

    @Test(arguments: ["old/inside", "OLD/inside", ""])
    func refusesNestedDestinations(relative: String) {
        #expect(throws: RootRelocator.Failure.nested) {
            try RootRelocator.move(from: temporary.path("old"), to: temporary.url.appending(path: relative))
        }
    }

    @Test func refusesTheSameDirectory() {
        #expect(throws: RootRelocator.Failure.sameDirectory) {
            try RootRelocator.move(from: temporary.path("old"), to: temporary.path("old"))
        }
    }
}

@Suite struct SafeMarkdownTests {
    private func links(_ text: String) -> [String] {
        SafeMarkdown.attributed(text).runs.compactMap { $0.link?.absoluteString }
    }

    @Test func keepsOnlyLinksToHTTPS() {
        let text = "See [the docs](https://example.com/a), [report](file:///tmp/report.command), "
            + "[app](x-apple.systempreferences:com.apple.preference), [plain](http://example.com), "
            + "[relative](docs/a.md) and <FILE:///tmp/b>."
        #expect(links(text) == ["https://example.com/a"])
        #expect(String(SafeMarkdown.attributed(text).characters).contains("report"))
    }

    @Test func keepsStylingAndLineBreaks() {
        let result = SafeMarkdown.attributed("one **two**\n\nthree")
        #expect(String(result.characters) == "one two\n\nthree")
        #expect(result.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }
}

@Suite struct SafeDirectoryWriteTests {
    private let temporary: TemporaryDirectory
    private let directory: SafeDirectory

    init() throws {
        temporary = try TemporaryDirectory()
        directory = SafeDirectory(temporary.url)
    }

    /// A kill between the old file going and the new one being whole is what this guards against: a reader sees one
    /// version or the other, never nothing and never part of one.
    @Test func aReaderNeverSeesAFileMissingOrCutShort() async throws {
        let first = Data(repeating: UInt8(ascii: "a"), count: 2_000_000)
        let second = Data(repeating: UInt8(ascii: "b"), count: 2_000_000)
        try directory.write(first, to: "run/findings.json")
        let reading = Task.detached { [directory] () -> [String] in
            var problems: [String] = []
            for _ in 0..<400 {
                guard let seen = try directory.read("run/findings.json", limit: 10_000_000) else {
                    problems.append("missing")
                    continue
                }
                if seen != first, seen != second { problems.append("cut short at \(seen.count)") }
            }
            return problems
        }
        for index in 0..<100 { try directory.write(index.isMultiple(of: 2) ? second : first, to: "run/findings.json") }
        #expect(try await reading.value.isEmpty)
    }

    @Test func leavesNoTemporaryFileBehind() throws {
        try directory.write(Data("one".utf8), to: "a/b.json")
        try directory.write(Data("two".utf8), to: "a/b.json")
        let names = try FileManager.default.contentsOfDirectory(atPath: temporary.path("a").path)
        #expect(names == ["b.json"])
        #expect(try directory.read("a/b.json", limit: 100) == Data("two".utf8))
    }

    @Test func replacesALinkWithoutFollowingIt() throws {
        let outside = try temporary.write("outside", to: "elsewhere/file")
        try FileManager.default.createDirectory(at: temporary.path("a"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: temporary.path("a/link"), withDestinationURL: outside)
        try directory.write(Data("new".utf8), to: "a/link")
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
        #expect(try directory.read("a/link", limit: 100) == Data("new".utf8))
    }

    @Test func replacesADirectoryWithAFile() throws {
        try temporary.write("inner", to: "a/b/inner.txt")
        try directory.write(Data("file".utf8), to: "a/b")
        #expect(try directory.read("a/b", limit: 100) == Data("file".utf8))
    }
}

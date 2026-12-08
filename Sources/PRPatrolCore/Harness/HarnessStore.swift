import CryptoKit
import Foundation

/// One file in `harnesses/`, whether or not it parses.
public struct HarnessEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var harness: Harness?
    public var error: String?

    public var name: String { harness?.name ?? id }
}

/// The harness files under `harnesses/`.
public struct HarnessStore: Sendable {
    private let paths: AppPaths
    private static let sizeLimit = 1_000_000

    public init(paths: AppPaths) {
        self.paths = paths
    }

    public func url(for id: String) throws -> URL {
        guard ConfigValidator.isHarnessID(id) else { throw HarnessError("\"\(id)\" isn't a valid harness id.") }
        let url = paths.harnesses.appending(path: "\(id).md")
        guard AppPaths.isContained(url, in: paths.harnesses) else {
            throw HarnessError("\(id).md points outside the harnesses folder.")
        }
        return url
    }

    /// Writes the example harness into a new home. Deleting it afterwards is respected.
    public func seed() throws {
        let marker = paths.harnesses.appending(path: ".seeded")
        let files = FileManager.default
        try files.createDirectory(at: paths.harnesses, withIntermediateDirectories: true)
        defer { try? seedRecheck() }
        guard !files.fileExists(atPath: marker.path) else { return }
        if try list().isEmpty {
            try save(HarnessTemplate.reconcileThenAdjudicate.harness(id: "deep-review", name: "Deep review"))
        }
        try Data().write(to: marker)
    }

    /// The re-check harness arrived after the first one, so homes made before it get it once. Deleting it is respected.
    public func seedRecheck() throws {
        let marker = paths.harnesses.appending(path: ".seeded-recheck")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        try ensureRecheck()
        try Data().write(to: marker)
    }

    /// Makes sure the re-check harness exists, for when something asks for it by name.
    @discardableResult
    public func ensureRecheck() throws -> Harness {
        // One that is there but can't be read is someone's edit in progress, not a missing file.
        if try exists(HarnessTemplate.recheckID) { return try load(HarnessTemplate.recheckID) }
        let harness = HarnessTemplate.recheckEarlierFindings.harness(id: HarnessTemplate.recheckID, name: "Re-check earlier findings")
        try save(harness)
        return harness
    }

    public func list() throws -> [HarnessEntry] {
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.harnesses.path)
        return names.filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }.map { name in
            let id = String(name.dropLast(3))
            do {
                return HarnessEntry(id: id, harness: try load(id))
            } catch {
                return HarnessEntry(id: id, error: error.localizedDescription)
            }
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The hash recorded with a run, to tell later whether the harness has changed.
    public func sha256(of id: String) throws -> String {
        SHA256.hash(data: Data(try text(of: id).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func text(of id: String) throws -> String {
        try Self.read(try url(for: id))
    }

    private static func read(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: sizeLimit + 1) ?? Data()
        guard data.count <= sizeLimit else { throw HarnessError("\(url.lastPathComponent) is too large for a harness.") }
        guard let text = String(data: data, encoding: .utf8) else {
            throw HarnessError("\(url.lastPathComponent) isn't valid UTF-8.")
        }
        return text
    }

    public func load(_ id: String) throws -> Harness {
        let harness = try Harness(parsing: try text(of: id))
        guard harness.id == id else {
            throw HarnessError("The id \"\(harness.id)\" doesn't match the file name \(id).md.")
        }
        return harness
    }

    /// Whether a harness file has this id. The file system ignores case, so this does too.
    public func exists(_ id: String) throws -> Bool {
        FileManager.default.fileExists(atPath: try url(for: id).path)
    }

    public func save(_ harness: Harness) throws {
        let text = try harness.text()
        try Data(text.utf8).write(to: try url(for: harness.id), options: .atomic)
    }

    /// Saves under an id that must not be taken. The file system ignores case, so this does too.
    public func create(_ harness: Harness) throws {
        guard try !exists(harness.id) else { throw HarnessError("A harness named \(harness.id) already exists.") }
        try save(harness)
    }

    /// An unused id based on `name`.
    public func unusedID(for name: String) throws -> String {
        let slug = name.lowercased()
            .map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
            .split(separator: "-").map { String($0) }.joined(separator: "-")
        let base = String((slug.isEmpty ? "harness" : slug).prefix(60))
        var candidate = base
        var number = 2
        while try exists(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }

    /// A harness from pasted or imported markdown, under an id no other harness has, not yet saved.
    /// Front matter is optional: without it the whole text becomes the body.
    public func prototype(markdown text: String, suggestedName: String) throws -> Harness {
        var harness: Harness
        if Harness.split(text).frontMatter != nil {
            harness = try Harness(parsing: text)
        } else {
            harness = Harness(id: "imported", name: suggestedName, body: text)
            harness.id = try unusedID(for: suggestedName)
        }
        if try exists(harness.id) { harness.id = try unusedID(for: harness.id) }
        return harness
    }

    public func prototype(importing file: URL) throws -> Harness {
        try prototype(markdown: try Self.read(file), suggestedName: file.deletingPathExtension().lastPathComponent)
    }

    @discardableResult
    public func add(markdown text: String, suggestedName: String) throws -> Harness {
        let harness = try prototype(markdown: text, suggestedName: suggestedName)
        try create(harness)
        return harness
    }

    @discardableResult
    public func importFile(_ file: URL) throws -> Harness {
        let harness = try prototype(importing: file)
        try create(harness)
        return harness
    }

    /// A copy of a harness under an unused id, not yet saved.
    public func copy(of id: String) throws -> Harness {
        var copy = try load(id)
        copy.name += " copy"
        copy.id = try unusedID(for: "\(id)-copy")
        return copy
    }

    @discardableResult
    public func duplicate(_ id: String) throws -> Harness {
        let copy = try copy(of: id)
        try create(copy)
        return copy
    }

    /// Gives a harness a new id, which is its file name, and a new name if one is given.
    @discardableResult
    public func rename(_ id: String, to newID: String, name: String? = nil) throws -> Harness {
        guard newID == id || id != HarnessTemplate.recheckID else {
            throw HarnessError("Re-check finds its harness by the id \(id), so that id can't change. Duplicate it to have a copy under another id.")
        }
        var harness = try load(id)
        harness.id = newID
        if let name { harness.name = name }
        try harness.validate()
        if newID.lowercased() != id.lowercased() {
            try create(harness)
            do {
                try delete(id)
            } catch {
                // Otherwise both files stay, and the caller, told the rename failed, moves nothing to the new id.
                try? delete(newID)
                throw error
            }
        } else {
            if newID != id { try FileManager.default.moveItem(at: try url(for: id), to: try url(for: newID)) }
            try save(harness)
        }
        return harness
    }

    public func delete(_ id: String) throws {
        try FileManager.default.removeItem(at: try url(for: id))
    }
}

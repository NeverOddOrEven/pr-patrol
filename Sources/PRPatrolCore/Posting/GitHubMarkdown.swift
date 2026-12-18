import cmark_gfm
import cmark_gfm_extensions
import Foundation

/// The parser GitHub's renderer is built on (swift-cmark), set to read what GitHub reads.
///
/// `continuing` is for a text that goes on from a line already begun, so its first line can open no block.
public enum GitHubMarkdown {
    /// `markdown` without its HTML comments, which don't show. What looks like one inside code does, and stays.
    public static func withoutComments(_ markdown: String) -> String {
        guard markdown.contains("<!--") else { return markdown }
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let code = code(in: lines, continuing: false)
        for index in lines.indices {
            let spans = code.blockLines.contains(index) ? [0..<lines[index].unicodeScalars.count] : code.spans[index] ?? []
            lines[index] = replacing(spans, in: lines[index]) {
                $0.replacingOccurrences(of: "<!--", with: "\u{E004}").replacingOccurrences(of: "-->", with: "\u{E005}")
            }
        }
        return lines.joined(separator: "\n").replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
            .replacingOccurrences(of: "\u{E004}", with: "<!--").replacingOccurrences(of: "\u{E005}", with: "-->")
    }

    /// `line` with each of `spans`, counted in unicode scalars and in order, put through `change`.
    static func replacing(_ spans: [Range<Int>], in line: String, _ change: (String) -> String) -> String {
        guard !spans.isEmpty else { return line }
        let scalars = Array(line.unicodeScalars)
        var result = String.UnicodeScalarView()
        var from = 0
        for span in spans where span.lowerBound >= from {
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: scalars[span])
            result.append(contentsOf: scalars[from..<span.lowerBound])
            result.append(contentsOf: change(String(piece)).unicodeScalars)
            from = span.upperBound
        }
        result.append(contentsOf: scalars[from...])
        return String(result)
    }

    /// Visits each node of `markdown`'s tree.
    static func walk(_ markdown: String, _ visit: (UnsafeMutablePointer<cmark_node>) -> Void) {
        cmark_gfm_core_extensions_ensure_registered()
        // GitHub renders footnotes, and fetches an image in one straight from where it is.
        let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES)
        defer { cmark_parser_free(parser) }
        for name in ["table", "autolink", "strikethrough", "tasklist"] {
            cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        let document = cmark_parser_finish(parser)
        defer { cmark_node_free(document) }
        let iterator = cmark_iter_new(document)
        defer { cmark_iter_free(iterator) }
        while cmark_iter_next(iterator) != CMARK_EVENT_DONE {
            if cmark_iter_get_event_type(iterator) == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) {
                visit(node)
            }
        }
    }

    /// What of a text is code: the lines of its code blocks, fences included, and the stretches of its other lines that
    /// its code spans cover, backticks included, counted in unicode scalars and in order.
    struct Code {
        var blockLines: Set<Int> = []
        var spans: [Int: [Range<Int>]] = [:]
        /// The lines whose end a code span runs over, into the next line.
        var runsOver: Set<Int> = []
    }

    static func code(in lines: [String], continuing: Bool) -> Code {
        let begun = continuing ? "x " : ""
        var code = Code()
        walk(begun + lines.joined(separator: "\n")) { node in
            guard cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK else { return }
            var block = block(node)
            if let fence = block.fence, block.last + 1 < lines.count, closes(lines[block.last + 1], fence) {
                block.last += 1
            }
            code.blockLines.formUnion(block.first...block.last)
        }

        // The parser's columns leave out quote markers, indentation and escaped pipes, so a span can't be found by them.
        // Each run of backticks is numbered instead: a span's text then begins with the number of the run that opens it.
        var runs: [(line: Int, range: Range<Int>, escaped: Bool)] = []
        var numbered = lines
        for (line, text) in lines.enumerated() where !code.blockLines.contains(line) {
            let scalars = Array(text.unicodeScalars)
            var copy = String.UnicodeScalarView()
            var index = 0
            while index < scalars.count {
                let start = index
                while index < scalars.count, scalars[index] == "`" { index += 1 }
                if index > start {
                    copy.append(contentsOf: scalars[start..<index])
                    copy.append(contentsOf: "\u{E002}\(runs.count)\u{E003}".unicodeScalars)
                    // A backslash outside code takes the first backtick for itself.
                    let escaped = !scalars[..<start].reversed().prefix { $0 == "\\" }.count.isMultiple(of: 2)
                    runs.append((line, start..<index, escaped))
                } else {
                    copy.append(scalars[index] == "\u{E002}" ? "?" : scalars[index])
                    index += 1
                }
            }
            numbered[line] = String(copy)
        }
        walk(begun + numbered.joined(separator: "\n")) { node in
            guard cmark_node_get_type(node) == CMARK_NODE_CODE, let literal = cmark_node_get_literal(node),
                  // By unicode scalar: a span that begins with a combining mark has it right after the number's end.
                  let match = String(cString: literal).firstMatch(of: /\x{E002}([0-9]+)\x{E003}/.matchingSemantics(.unicodeScalar)),
                  let number = Int(match.output.1), number < runs.count
            else { return }
            let opener = runs[number]
            let from = opener.range.lowerBound + (opener.escaped ? 1 : 0)
            guard let closer = runs[(number + 1)...].first(where: { $0.range.count == opener.range.upperBound - from }) else { return }
            for line in opener.line...closer.line {
                let start = line == opener.line ? from : 0
                let end = line == closer.line ? closer.range.upperBound : lines[line].unicodeScalars.count
                code.spans[line, default: []].append(start..<end)
                if line < closer.line { code.runsOver.insert(line) }
            }
        }
        // Footnotes are visited last, wherever they are written.
        code.spans = code.spans.mapValues { $0.sorted { $0.lowerBound < $1.lowerBound } }
        return code
    }

    /// The fence that closes `text`'s last code block, where it was left open and would take in whatever is written
    /// after it.
    static func openFence(in text: String, continuing: Bool) -> String? {
        let lines = text.components(separatedBy: "\n").count
        var fence: String?
        walk((continuing ? "x " : "") + text) { node in
            // One inside a quote or a list ends where that does.
            guard cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK, let parent = cmark_node_parent(node),
                  cmark_node_get_type(parent) == CMARK_NODE_DOCUMENT
            else { return }
            let block = block(node)
            if block.last + 1 >= lines { fence = block.fence }
        }
        return fence
    }

    /// The longest start of `text` within `room` bytes that reads as it did in the whole: cut outside any code span,
    /// and with a code block the cut leaves open closed. Cut anywhere, what was left as code could turn into prose.
    static func start(of text: String, fitting room: Int) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let code = code(in: lines, continuing: false)
        var budget = room
        while budget > 0 {
            var made = cut(lines, code, to: budget)
            if let fence = openFence(in: made, continuing: false) { made += "\n\(fence)" }
            if made.utf8.count <= room { return made }
            budget -= made.utf8.count - room
        }
        return ""
    }

    private static func cut(_ lines: [String], _ code: Code, to room: Int) -> String {
        var line = 0
        var left = room
        while line < lines.count, lines[line].utf8.count + 1 <= left {
            left -= lines[line].utf8.count + 1
            line += 1
        }
        guard line < lines.count else { return lines.joined(separator: "\n") }
        var offset = 0
        for scalar in lines[line].unicodeScalars {
            let width = UTF8.width(scalar)
            if width > left { break }
            left -= width
            offset += 1
        }
        if offset == lines[line].unicodeScalars.count, line + 1 < lines.count {
            line += 1
            offset = 0
        }
        while true {
            if let span = code.spans[line]?.first(where: { $0.lowerBound < offset && offset < $0.upperBound }) {
                offset = span.lowerBound
            }
            // At the start of a line, the cut may still be inside a span that began on a line before.
            guard offset == 0, line > 0, code.runsOver.contains(line - 1),
                  let span = code.spans[line - 1]?.max(by: { $0.upperBound < $1.upperBound })
            else { break }
            line -= 1
            offset = span.lowerBound
        }
        var partial = String.UnicodeScalarView()
        partial.append(contentsOf: lines[line].unicodeScalars.prefix(offset))
        return (lines[..<line] + (offset > 0 ? [String(partial)] : [])).joined(separator: "\n")
    }

    private static func closes(_ line: String, _ fence: String) -> Bool {
        let line = line.drop { " \t>".contains($0) }
        return line.hasPrefix(fence) && line.drop { $0 == fence.first }.allSatisfy(\.isWhitespace)
    }

    /// A code block's first line, the last one it holds text of (a closing fence is after it), and its fence if it has
    /// one. Counted from what it holds: the parser's end line can take in the line after a block that was cut off.
    private static func block(_ node: UnsafeMutablePointer<cmark_node>) -> (first: Int, last: Int, fence: String?) {
        let first = Int(cmark_node_get_start_line(node)) - 1
        let held = cmark_node_get_literal(node).map { String(cString: $0).utf8.count { $0 == UInt8(ascii: "\n") } } ?? 0
        var length: Int32 = 0
        var offset: Int32 = 0
        var character: CChar = 0
        guard cmark_node_get_fenced(node, &length, &offset, &character) == 1 else { return (first, first + max(held, 1) - 1, nil) }
        let fence = String(repeating: Character(UnicodeScalar(UInt8(bitPattern: character))), count: Int(length))
        return (first, first + held, fence)
    }

    /// Whether GitHub would read an HTML comment in `text`.
    static func opensComment(in text: String, continuing: Bool) -> Bool {
        var opens = false
        walk((continuing ? "x " : "") + text) { node in
            let type = cmark_node_get_type(node)
            guard type == CMARK_NODE_HTML_BLOCK || type == CMARK_NODE_HTML_INLINE, let literal = cmark_node_get_literal(node) else { return }
            // As bytes: a search of the text passes over a `<!--` that a combining mark follows.
            if strstr(literal, "<!--") != nil { opens = true }
        }
        return opens
    }

    /// Whether `text` opens with what only the start of a line can: code, a list, a quote, a heading or a table. Raw
    /// HTML reads well enough without.
    static func beginsBlock(_ text: String) -> Bool {
        var first: cmark_node_type?
        walk(text) { node in
            if first == nil, let parent = cmark_node_parent(node), cmark_node_get_type(parent) == CMARK_NODE_DOCUMENT {
                first = cmark_node_get_type(node)
            }
        }
        return first.map { $0 != CMARK_NODE_PARAGRAPH && $0 != CMARK_NODE_HTML_BLOCK } ?? false
    }
}

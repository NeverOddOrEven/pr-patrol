import SwiftUI

/// GitHub-style Markdown from someone else's text, drawn with Foundation's parser. Images aren't loaded (their
/// alt text links to them), HTML is shown as its text, and links open only if they are https.
struct MarkdownView: View {
    @Environment(AppModel.self) private var model
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let blocks = MarkdownBlock.cached(source) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    view(for: block)
                }
            } else {
                Text(source)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            model.openWeb(url.absoluteString)
            return .handled
        })
    }

    @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(text).font(level <= 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, 4)
        case .paragraph(let text, let depth, let marker, let quoted):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if quoted { Rectangle().fill(.quaternary).frame(width: 3) }
                if depth > 0 {
                    Text(marker ?? "").monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 16, alignment: .trailing)
                }
                Text(text).foregroundStyle(quoted ? .secondary : .primary)
            }
            .padding(.leading, CGFloat(max(depth - 1, 0)) * 18)
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code).font(.callout.monospaced()).padding(8)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        case .divider:
            Divider()
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell).fontWeight(index == 0 ? .semibold : .regular)
                        }
                    }
                    if index == 0 { Divider() }
                }
            }
        case .html(let text):
            Text(text).foregroundStyle(.secondary)
        }
    }
}

enum MarkdownBlock {
    case heading(Int, AttributedString)
    /// `depth` counts the lists it is in; `marker` is set on a list item's first paragraph.
    case paragraph(AttributedString, depth: Int, marker: String?, quoted: Bool)
    case code(String)
    case divider
    case table([[AttributedString]])
    case html(String)

    private static let parsed = Memo<[MarkdownBlock]?>()

    /// `parse`, done once for each text: a view showing it is drawn again whenever anything near it changes.
    static func cached(_ source: String) -> [MarkdownBlock]? {
        parsed.value(for: source) { parse($0) }
    }

    static func parse(_ source: String) -> [MarkdownBlock]? {
        let prepared = source
            .replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
            // GitHub's task lists, which Foundation's parser doesn't know.
            .replacing(/(?m)^(\s*[-*+]\s+)\[ \]/) { "\($0.output.1)☐" }
            .replacing(/(?m)^(\s*[-*+]\s+)\[[xX]\]/) { "\($0.output.1)☑" }
        guard var parsed = try? AttributedString(markdown: prepared, options: .init(
            allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )) else { return nil }
        for run in parsed.runs where run.imageURL != nil {
            parsed[run.range].link = run.imageURL
        }

        var blocks: [MarkdownBlock] = []
        var rows: [[AttributedString]] = []
        var table: Int?
        var row: Int?
        var lastItem: Int?
        func endTable() {
            if !rows.isEmpty { blocks.append(.table(rows)) }
            rows = []
            table = nil
            row = nil
        }

        for (intent, range) in parsed.runs[\.presentationIntent] {
            let text = AttributedString(parsed[range])
            // Innermost first.
            guard let components = intent?.components else {
                endTable()
                let plain = String(text.characters).replacing(/<[^>]+>/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty { blocks.append(.html(plain)) }
                continue
            }
            if let cell = components.first, case .tableCell = cell.kind,
               let rowComponent = components.dropFirst().first,
               let tableComponent = components.first(where: { if case .table = $0.kind { true } else { false } }) {
                if table != tableComponent.identity {
                    endTable()
                    table = tableComponent.identity
                }
                if row != rowComponent.identity {
                    rows.append([])
                    row = rowComponent.identity
                }
                rows[rows.count - 1].append(text)
                continue
            }
            endTable()
            switch components.first?.kind {
            case .header(let level):
                blocks.append(.heading(level, text))
            case .codeBlock:
                blocks.append(.code(String(String(text.characters).trimmingSuffix(while: \.isNewline))))
            case .thematicBreak:
                blocks.append(.divider)
            default:
                let depth = components.filter {
                    switch $0.kind {
                    case .orderedList, .unorderedList: true
                    default: false
                    }
                }.count
                var marker: String?
                if let item = components.first(where: { if case .listItem = $0.kind { true } else { false } }),
                   case .listItem(let ordinal) = item.kind, item.identity != lastItem {
                    lastItem = item.identity
                    let ordered = components.first {
                        switch $0.kind {
                        case .orderedList, .unorderedList: true
                        default: false
                        }
                    }.map { if case .orderedList = $0.kind { true } else { false } } ?? false
                    let task = text.characters.first.map { "☐☑".contains($0) } ?? false
                    marker = ordered ? "\(ordinal)." : task ? "" : "•"
                }
                let quoted = components.contains { if case .blockQuote = $0.kind { true } else { false } }
                blocks.append(.paragraph(text, depth: depth, marker: marker, quoted: quoted))
            }
        }
        endTable()
        return blocks
    }
}

private extension String {
    func trimmingSuffix(while predicate: (Character) -> Bool) -> Substring {
        var end = endIndex
        while end > startIndex, predicate(self[index(before: end)]) { end = index(before: end) }
        return self[..<end]
    }
}

/// Results worked out from a text, kept for when the same text comes again. The system drops them under memory pressure.
final class Memo<Value>: @unchecked Sendable {
    private final class Box {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 2000
        return cache
    }()

    func value(for key: String, _ make: (String) -> Value) -> Value {
        if let box = cache.object(forKey: key as NSString) { return box.value }
        let value = make(key)
        cache.setObject(Box(value), forKey: key as NSString)
        return value
    }
}

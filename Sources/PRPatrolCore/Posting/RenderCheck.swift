import cmark_gfm
import cmark_gfm_extensions
import Foundation

/// Reads a finished comment with the parser GitHub's renderer is built on, and says what it may load from outside
/// `review.imageDomains` (SPEC §8.1). What that parser takes for prose or HTML is taken so here, however the safeguards
/// read it. Where the two could differ, this errs towards saying more.
enum RenderCheck {
    /// What `body` may load that the policy doesn't allow: a host, or where none can be read, the address or the tag.
    static func wouldLoad(in body: String, policy: SafeguardPolicy) -> [String] {
        var found: [String] = []
        func note(_ what: String) {
            if !found.contains(what) { found.append(what) }
        }
        walk(body) { node in
            switch cmark_node_get_type(node) {
            case CMARK_NODE_IMAGE:
                // Entities and escapes are already decoded. An image with no address loads nothing.
                let address = cmark_node_get_url(node).map { String(cString: $0) } ?? ""
                guard !address.isEmpty else { return }
                if let host = Safeguards.imageHost(address) {
                    if !policy.allowsImage(from: host) { note(host.lowercased()) }
                } else {
                    note(printable(address))
                }
            case CMARK_NODE_HTML_BLOCK, CMARK_NODE_HTML_INLINE:
                if let html = cmark_node_get_literal(node) { tags(in: String(cString: html), policy).forEach(note) }
            default:
                break
            }
        }
        return found
    }

    private static func walk(_ markdown: String, _ visit: (UnsafeMutablePointer<cmark_node>) -> Void) {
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

    /// Raw HTML is read as text, not parsed: a tag one block leaves open can be closed by what follows it. An HTML
    /// parser reads `<image>` as `<img>`.
    private static func tags(in html: String, _ policy: SafeguardPolicy) -> [String] {
        let tag = /(?i)<(img|image|source|video|audio|track|picture|embed|object|iframe|input)(?=[\s\/>]|$)/
            .matchingSemantics(.unicodeScalar)
        return html.matches(of: tag).compactMap { match in
            if isAllowedImage(html[match.range.lowerBound...], policy) { return nil }
            if let host = host(in: html[match.range.upperBound...].prefix { $0 != "<" }), !policy.allowsImage(from: host) {
                return host
            }
            let name = match.output.1.lowercased()
            return "\("aeio".contains(name.prefix(1)) ? "an" : "a") <\(name)> tag"
        }
    }

    /// Whether `html` begins with exactly an `<img>` as the safeguards write one, for an address the policy allows. Its
    /// `src` comes first, and an HTML parser takes the first.
    private static func isAllowedImage(_ html: Substring, _ policy: SafeguardPolicy) -> Bool {
        let written = /<img src="([^"]*)" alt="[^"<>\r\n]*"(?: width="[0-9]{1,4}%?")?(?: height="[0-9]{1,4}%?")?>/
            .matchingSemantics(.unicodeScalar)
        guard let match = html.prefixMatch(of: written), let host = Safeguards.imageHost(String(match.output.1)) else { return false }
        return policy.allowsImage(from: host)
    }

    /// The host of the first address in a tag, to name it by.
    private static func host(in tag: Substring) -> String? {
        tag.firstMatch(of: /(?i)\/\/([a-z0-9](?:[a-z0-9.\-]*[a-z0-9])?)(?=[\/"'\s>?#]|$)/).map { $0.output.1.lowercased() }
    }

    /// The agent wrote the address, and it is read in a row of the app.
    private static func printable(_ address: String) -> String {
        String(String.UnicodeScalarView(address.unicodeScalars.map { (0x21...0x7E).contains($0.value) ? $0 : "?" }))
    }
}

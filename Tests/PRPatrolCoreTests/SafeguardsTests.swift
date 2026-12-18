import Foundation
import Testing
@testable import PRPatrolCore

private let zws = "\u{200B}"

private let strict = SafeguardPolicy(mentions: false)

@Suite struct SafeguardsTests {
    private func safe(_ text: String) -> SafeText { CommentRenderer.safe(text, policy: strict) }
    private func blocked(_ images: Int, links: Int = 0) -> SafeguardReport {
        SafeguardReport(links: links, images: images, blockedImageHosts: ["example.com"])
    }

    @Test func aMentionOfAPersonOrTeamReadsTheSameButNotifiesNobody() {
        let result = safe("Ask @octocat or @acme/reviewers, and (@dev) too.")
        #expect(result.text == "Ask @\(zws)octocat or @\(zws)acme/reviewers, and (@\(zws)dev) too.")
        #expect(result.report == SafeguardReport(mentions: 3))
        #expect(result.text.replacingOccurrences(of: zws, with: "") == "Ask @octocat or @acme/reviewers, and (@dev) too.")
    }

    @Test func anAddressIsLeftAlone() {
        let result = safe("Mail dev@example.com or <dev@example.com> about it.")
        #expect(result.text == "Mail dev@example.com or <dev@example.com> about it.")
        #expect(result.report.isEmpty)
    }

    @Test func codeIsLeftAsWritten() {
        let text = "Use `@Published var x` here:\n\n```swift\n@MainActor func f() {}\n```\n\n~~~\n@octocat\n~~~\nand @someone."
        let result = safe(text)
        #expect(result.text == text.replacingOccurrences(of: "@someone", with: "@\(zws)someone"))
        #expect(result.report.mentions == 1)
    }

    @Test func aFenceThatIsNeverClosedIsCodeToItsEndAndIsClosed() {
        #expect(safe("```\n@octocat\nstill going") == SafeText(text: "```\n@octocat\nstill going\n```", report: SafeguardReport()))
        #expect(safe("x\n\n~~~~\n<img src=\"https://example.com/a.png\">").text == "x\n\n~~~~\n<img src=\"https://example.com/a.png\">\n~~~~")
    }

    @Test func aLongerFenceIsNotClosedByAShorterOne() {
        let text = "````\n```\n@octocat\n```\n````\n@other"
        #expect(safe(text).text == "````\n```\n@octocat\n```\n````\n@\(zws)other")
    }

    @Test func aLinkThatIsNotHttpsBecomesItsText() {
        let result = safe("See [the docs](http://example.com/a), [a script](javascript:alert(1)), [a file](notes.md) and [ok](https://example.com/ok).")
        #expect(result.text == "See the docs, a script, a file and [ok](https://example.com/ok).")
        #expect(result.report == SafeguardReport(links: 3))
    }

    @Test func anHttpsLinkWithParenthesesInItsAddressSurvives() {
        let text = "[wiki](https://en.wikipedia.org/wiki/Foo_(bar) \"title\") and @someone"
        #expect(safe(text).text == "[wiki](https://en.wikipedia.org/wiki/Foo_(bar) \"title\") and @\(zws)someone")
    }

    @Test func anAddressWithAMentionLookalikeInsideAKeptLinkIsNotTouched() {
        let text = "[profile](https://example.com/@octocat)"
        #expect(safe(text).text == text)
        #expect(safe(text).report.isEmpty)
    }

    @Test func aMentionInALinkLabelIsNeutralised() {
        #expect(safe("[@octocat](https://github.com/octocat)").text == "[@\(zws)octocat](https://github.com/octocat)")
    }

    @Test func anImageBecomesItsAltText() {
        let result = safe("![the chart](https://example.com/c.png) and ![](https://example.com/x.png) and ![ref chart][r]\n\n[r]: https://example.com/r.png")
        #expect(result.text == "the chart and  and ref chart\n\n[r]: https://example.com/r.png")
        #expect(result.report == blocked(3))
    }

    @Test func anImageInsideALinkBecomesItsAltTextToo() {
        let kept = safe("[![build](https://example.com/b.svg)](https://example.com/ci)")
        #expect(kept.text == "[build](https://example.com/ci)")
        #expect(kept.report == blocked(1))
        let dropped = safe("[![build](https://example.com/b.svg)](http://example.com/ci)")
        #expect(dropped.text == "build")
        #expect(dropped.report == blocked(1, links: 1))
    }

    @Test func anImageSpreadOverLinesBecomesItsAltText() {
        let markdown = safe("See ![the\nbuild](https://example.com/b.png) here")
        #expect(markdown.text == "See the\nbuild here")
        #expect(markdown.report == blocked(1))
        let html = safe("See <img\nsrc=\"https://example.com/b.png\" alt=\"pixel\"> here")
        #expect(html.text == "See pixel here")
        #expect(html.report == blocked(1))
    }

    @Test func aReferenceDefinitionInsideAParagraphDoesNotSplitAnImageWrittenAroundIt() {
        let kept = safe("![alt\n[x]: https://example.com\nmore](https://example.com/p.png)")
        #expect(kept.text == "alt\n[x]: https://example.com\nmore")
        #expect(kept.report == blocked(1))
        let dropped = safe("![alt\n[x]: http://example.com\nmore](https://example.com/p.png)")
        #expect(dropped.text == "alt\nmore")
        #expect(dropped.report == blocked(1, links: 1))
    }

    @Test func aBlankLineEndsWhatAnImageCanBeSpreadOver() {
        let text = "![a\n\nb](https://example.com/p.png)"
        #expect(safe(text) == SafeText(text: text, report: SafeguardReport()))
    }

    @Test func theAltTextOfAnImageIsMadeSafeToo() {
        let markdown = safe("![![a](https://example.com/p.png)](https://example.com/q.png)")
        #expect(markdown.text == "a")
        #expect(markdown.report == blocked(2))
        let html = safe("<img alt=\"![a](https://example.com/p.png)\" src=\"https://example.com/q.png\">")
        #expect(html.text == "a")
        #expect(html.report == blocked(2))
    }

    @Test func anHttpsLinkSpreadOverLinesStillWorksAndHidesNothing() {
        let titled = "[docs](https://example.com\n\"The docs\")"
        #expect(safe(titled) == SafeText(text: titled, report: SafeguardReport()))
        // GitHub ends the link's line at the heading, and reads the heading as one.
        let hiding = safe("[x](https://example.com\n# @octocat ![i](https://example.com/p.png)\n)")
        #expect(hiding.text == "[x](https://example.com\n# @\(zws)octocat i\n)")
        #expect(hiding.report == SafeguardReport(mentions: 1, images: 1, blockedImageHosts: ["example.com"]))
        let tag = safe("<a href=\"https://example.com\"\n# @octocat\n>x</a>")
        #expect(tag.text == "<a href=\"https://example.com\"\n# @\(zws)octocat\n>x</a>")
        let plain = safe("[x](http://example.com\n\"t\")")
        #expect(plain.text == "x")
        #expect(plain.report == SafeguardReport(links: 1))
    }

    @Test func aOneLineFieldIsMadeSafeAsTheOneLineItBecomes() {
        let finding = ReviewFinding(
            id: "F1", path: "a.swift", line: 1, quote: "q", severity: .high,
            finding: "Bad ![x\n\ny](https://example.com/p.png) thing", recommendation: "r"
        )
        let tally = SafeguardTally()
        let body = CommentRenderer.inline(finding, applicable: false, footer: nil, marker: Marker(runID: "r", findingID: "F1", fingerprint: "fp"), tally: tally)
        #expect(body.contains("Bad x y thing"))
        #expect(!body.contains("example.com/p.png"))
        #expect(tally.report.images == 1)
    }

    @Test func anHtmlImageAndLinkAreHandledToo() {
        let result = safe("<img src=\"https://example.com/p.png\" alt=\"pixel\"> <a href=\"http://example.com\">x</a> <a href=\"https://example.com\">y</a>")
        #expect(result.text == "pixel x</a> <a href=\"https://example.com\">y</a>")
        #expect(result.report == blocked(1, links: 1))
    }

    @Test func aReferenceDefinitionThatIsNotHttpsIsDropped() {
        let result = safe("See [one][a] and [two][b].\n\n[a]: http://example.com\n[b]: https://example.com")
        #expect(result.text == "See [one][a] and [two][b].\n\n[b]: https://example.com")
        #expect(result.report == SafeguardReport(links: 1))
    }

    @Test func aLineThatOnlyStartsLikeAReferenceDefinitionIsProse() {
        let result = safe("[a]: https://example.com @octocat look\n[Note]: the lock is held\n[b]: https://example.com \"a title\"")
        #expect(result.text == "[a]: https://example.com @\(zws)octocat look\n[Note]: the lock is held\n[b]: https://example.com \"a title\"")
        #expect(result.report == SafeguardReport(mentions: 1))
    }

    @Test func anAutolinkAndABareAddressThatAreNotHttpsAreQuotedAsCode() {
        let result = safe("Open <ftp://example.com/x>, http://example.com/y, www.example.com. Fine: https://example.com/z.")
        #expect(result.text == "Open `ftp://example.com/x`, `http://example.com/y`, `www.example.com`. Fine: https://example.com/z.")
        #expect(result.report == SafeguardReport(links: 3))
    }

    @Test func aBareHttpsAddressIsLeftWhole() {
        let text = "Read https://medium.com/@someone/post_(1) now."
        #expect(safe(text).text == text)
    }

    @Test func textThatWouldPassForTheMarkerIsStillEscapedAndTrimmed() {
        #expect(safe("  <!-- prpatrol run=x --> hi @a\n").text == "&lt;!-- prpatrol run=x --> hi @\(zws)a")
    }

    @Test func runningItTwiceChangesNothingMore() {
        let once = safe("Ask @octocat, [x](http://e.com) and ![i](https://e.com/i.png) at www.e.com.")
        let twice = safe(once.text)
        #expect(twice.text == once.text)
        #expect(twice.report.isEmpty)
    }

    @Test func anAgentBlockHasItsMentionsNeutralisedAndItsCodeLeftAlone() {
        let result = CommentRenderer.safe("Ask @octocat to run `git push http://x` <!-- prpatrol z -->", as: .agentBlock)
        #expect(result.text == "Ask @\(zws)octocat to run `git push http://x` <!-- (prpatrol) z -->")
        #expect(result.report == SafeguardReport(mentions: 1))
    }

    @Test func theSummaryNamesWhatChanged() {
        #expect(SafeguardReport().summary == nil)
        #expect(SafeguardReport(mentions: 2, links: 1).summary == "2 mentions neutralised, 1 non-https link removed")
        #expect(SafeguardReport(mentions: 1, images: 2).summary == "1 mention neutralised, 2 images replaced by alt text")
        #expect((SafeguardReport(mentions: 1) + SafeguardReport(mentions: 1, links: 1)) == SafeguardReport(mentions: 2, links: 1))
    }

    // MARK: Mentions that are allowed

    @Test func whereMentionsAreAllowedTheyAreLeftAsWrittenInProseAndStillNeutralisedInAnAgentBlock() {
        let text = "Ask @octocat or @acme/reviewers, and [@dev](https://github.com/dev)."
        #expect(CommentRenderer.safe(text) == SafeText(text: text, report: SafeguardReport()))
        #expect(CommentRenderer.safe(text, as: .agentBlock).report == SafeguardReport(mentions: 3))
        #expect(ReviewConfig().safeguards == SafeguardPolicy(mentions: true, imageDomains: []))
    }

    // MARK: Images from allowed domains

    private func allowing(_ text: String, _ domains: String...) -> SafeText {
        CommentRenderer.safe(text, policy: SafeguardPolicy(imageDomains: domains))
    }

    @Test func anImageFromAnAllowedDomainOrASubdomainOfOneStays() {
        let text = "![chart](https://img.example.com/c.png) and ![logo](https://cdn.img.example.com/l.png) and ![x](https://IMG.Example.com)"
        #expect(allowing(text, "img.example.com") == SafeText(text: text, report: SafeguardReport()))
    }

    @Test func anImageFromAnyOtherDomainBecomesItsAltTextAndItsHostIsNamed() {
        let result = allowing(
            "![a](https://img.example.com/a.png) ![b](https://example.com/b.png) ![c](https://notimg.example.com/c.png) ![d](https://img.example.com.evil.test/d.png) ![e](https://example.com/e.png)",
            "img.example.com"
        )
        #expect(result.text == "![a](https://img.example.com/a.png) b c d e")
        #expect(result.report == SafeguardReport(images: 4, blockedImageHosts: ["example.com", "notimg.example.com", "img.example.com.evil.test"]))
        #expect(result.report.summary == "4 images replaced by alt text (example.com, notimg.example.com and img.example.com.evil.test aren't in review.imageDomains)")
        #expect(SafeguardReport(images: 1, blockedImageHosts: ["a.test"]).summary == "1 image replaced by alt text (a.test isn't in review.imageDomains)")
        let many = SafeguardReport(images: 5, blockedImageHosts: ["a.test", "b.test", "c.test", "d.test", "e.test"])
        #expect(many.summary == "5 images replaced by alt text (a.test, b.test, c.test and 2 more aren't in review.imageDomains)")
        let sum = SafeguardReport(images: 1, blockedImageHosts: ["a.test"]) + SafeguardReport(images: 2, blockedImageHosts: ["b.test", "a.test"])
        #expect(sum == SafeguardReport(images: 3, blockedImageHosts: ["a.test", "b.test"]))
    }

    @Test(arguments: [
        "https://evil.test@ok.test/p.png", "https://ok.test@evil.test/p.png", "https://ok.test:8443/p.png", "https://ok.test\\@evil.test/p.png",
        "https://ok.test&#46;evil.test/p.png", "https://ok.test%2eevil.test/p.png", "https://ok.test?x=1", "https://ok.test#@evil.test",
        "https://ok.test./p.png", "http://ok.test/p.png", "//ok.test/p.png", "https:/ok.test/p.png", "https://ok.test/a(b).png",
    ])
    func anAddressWhoseHostCouldBeReadAnotherWayIsNotAllowed(address: String) {
        let markdown = allowing("![alt](\(address))", "ok.test")
        #expect(markdown.text == "alt" && markdown.report.images == 1)
        let html = allowing("<img src=\"\(address)\" alt=\"alt\">", "ok.test")
        #expect(html.text == "alt" && html.report.images == 1)
    }

    @Test func aKeptImageIsWrittenAgainOnOneLineWithoutItsTitleAndItsAltTextMadeSafe() {
        let result = allowing("![the\nchart ![in](https://evil.test/i.png)](<https://ok.test/c.png> \"a title\")", "ok.test")
        #expect(result.text == "![the chart in](https://ok.test/c.png)")
        #expect(result.report == SafeguardReport(images: 1, blockedImageHosts: ["evil.test"]))
        #expect(allowing("![by reference][r]\n\n[r]: https://ok.test/c.png", "ok.test").text == "by reference\n\n[r]: https://ok.test/c.png")
    }

    @Test func aKeptHtmlImageIsWrittenAgainFromWhatWasRead() {
        // GitHub takes the second `src` for the image's: the first is inside the alt text.
        let decoy = allowing("<img alt=\"x src=https://ok.test/a.png y\" src=\"https://evil.test/b.png\" width=\"40\" onerror=x>", "ok.test")
        #expect(decoy.text == "<img src=\"https://ok.test/a.png\" alt=\"x src=https://ok.test/a.png y\" width=\"40\">")
        let kept = allowing("<img\nsrc='https://ok.test/a.png' alt='a \"b\" c' height=20 width=javascript>", "ok.test")
        #expect(kept.text == "<img src=\"https://ok.test/a.png\" alt=\"a &quot;b&quot; c\" height=\"20\">")
        #expect(kept.report.isEmpty)
    }

    @Test func whatAPictureOrAPlayerLoadsBesideAnImageIsTakenOut() {
        let result = allowing(
            "<picture><source srcset=\"https://evil.test/a.png\"><img src=\"https://ok.test/b.png\" alt=\"x\"></picture> <video src=\"https://evil.test/v.mp4\"></video>",
            "ok.test"
        )
        #expect(result.text == "<picture><img src=\"https://ok.test/b.png\" alt=\"x\"></picture> </video>")
        #expect(result.report.images == 2)
    }

    // MARK: What is left where something was taken out

    @Test func whatIsLeftAroundARemovedImageCannotMakeAnotherOne() {
        #expect(safe("!![](x)[alt](https://example.com/p.png)").text == "\\![alt](https://example.com/p.png)")
        #expect(safe("![wow!](x)[alt](https://example.com/p.png)").text == "wow\\![alt](https://example.com/p.png)")
        #expect(safe("!![[alt](https://example.com/p.png)](x)").text == "\\![alt](https://example.com/p.png)")
        #expect(safe("!![](x)[alt][r]\n\n[r]: https://example.com/p.png").text == "\\![alt][r]\n\n[r]: https://example.com/p.png")
        #expect(safe("![x <img alt=']' src=https://example.com/p.png>").text == "x &lt;img alt='' src=https://example.com/p.png>")
        // GitHub reads the tag first, so the brackets are inside its alt text.
        #expect(safe("[see <img alt='](https://example.com)' src=https://example.com/p.png>").text == "[see &lt;img alt='](https://example.com)' src=https://example.com/p.png>")
        #expect(safe("[<b>bold</b> < 3](https://example.com)").text == "[<b>bold</b> &lt; 3](https://example.com)")
        // Written that way, nothing was taken out and nothing changes.
        #expect(safe("Wow![unclosed and \\![alt](https://example.com/p.png)").text == "Wow![unclosed and \\![alt](https://example.com/p.png)")
        let once = safe("!![](x)[alt](https://example.com/p.png)")
        #expect(safe(once.text) == SafeText(text: once.text, report: SafeguardReport()))
    }

    @Test func aStandInCharacterTheAgentWroteBringsNothingBack() {
        // Each pass put back one layer, so the tag a code span held came back as prose after the last one.
        let open = "\u{E000}", close = "\u{E001}"
        let span = "`a\n\(close)\n\(close)\n\(close)\n<img src=https://evil.test/x.png> @octocat\nb`"
        let result = safe(span + "\n\n\(open)4\(open)3\(open)2\(open)1\(close)")
        #expect(!result.text.contains("<img") && !result.text.contains("@octocat"))
        #expect(!result.text.unicodeScalars.contains { (0xE000...0xE005).contains($0.value) })
    }

    @Test func aLineOfOtherWhiteSpaceDoesNotEndAParagraph() {
        // GitHub reads these as one paragraph, and so as one image.
        for space in ["\u{A0}", "\u{0C}", "\u{2003}"] {
            let result = safe("![alt\n\(space)\n](https://evil.test/x.png)")
            #expect(!result.text.contains("evil.test"), "\(space.unicodeScalars.map(\.value))")
            #expect(result.report.images == 1)
        }
    }

    @Test func aBracketWithACombiningMarkIsStillABracket() {
        for mark in ["\u{FE0F}", "\u{301}"] {
            #expect(safe("![\(mark)x](https://evil.test/a.png)").text == "\(mark)x")
            let afterWhatWasRemoved = safe("!<img src=http://x.test/a.png>[\(mark)a](https://evil.test/a.png)").text
            #expect(afterWhatWasRemoved.unicodeScalars.starts(with: "\\![".unicodeScalars), "the ! left behind makes no image of the link")
        }
    }

    @Test func aBackslashDoesNotHideATag() {
        // In an HTML block a backslash escapes nothing, and a bare link takes one for its own.
        #expect(safe("<div>\\<img src=https://evil.test/a.png>").text == "<div>\\")
        #expect(!safe("https://example.com/a\\<img src=https://evil.test/a.png>").text.contains("<img"))
        #expect(safe("Write \\<b> and \\[a\\].").text == "Write \\<b> and \\[a\\].")
    }

    @Test func aSourceIsShortenedBeforeItIsMadeSafe() {
        // Cut afterwards, a link quoted as code lost its closing backtick and was a link again.
        let source = CommentRenderer.source("see http://evil.test/" + String(repeating: "a", count: 90), strict)
        #expect(source.count { $0 == "`" } == 2 && source.hasSuffix("`…\""))
    }

    @Test func aLinkTagIsKeptOnlyWhereEveryAddressInItIsHTTPS() {
        #expect(safe("<a data-href=\"https://a.test\" href=\"http://evil.test\">x</a>").text == "x</a>")
        #expect(safe("<a title=\" href=https://a.test \" href=\"http://evil.test\">x</a>").text == "x</a>")
        let kept = "<a href=\"https://a.test\" data-href=\"https://b.test\">x</a>"
        #expect(safe(kept).text == kept)
    }
}

/// Every tag the render check looks for.
private let loadingTags = ["img", "image", "source", "video", "audio", "track", "picture", "embed", "object", "iframe", "input"]
    .map { "<\($0) src=\"https://evil.test/a\">" }.joined(separator: " ")

@Suite struct SafeguardsCodeTests {
    private func safe(_ text: String) -> SafeText { CommentRenderer.safe(text, policy: strict) }
    private func wouldLoad(_ text: String) -> [String] { RenderCheck.wouldLoad(in: text, policy: strict) }

    @Test(arguments: [
        "a `§` b", "a ``§`` b", "a ``x ` §`` b", "a \\``§` b", "`a` then `§` then `b`", "é ☃ `§` 🙂", "a `x\n§` b", "a `x\r\n§` b",
        "```\n§\n```", "~~~html\n§\n~~~", "````\n```\n§\n```\n````", "Text:\n\n    §", "    §", "\t§", "\n\n    §\n\n    §",
        "- item\n\n    ```\n    §\n    ```", "10. item\n\n        §", "- ```\n  §\n  ```", "> ```\n> §\n> ```", ">     §",
        "> a `x\n> §` b", "- a `x\n  §` b", "| a |\n|---|\n| `§` |", "| a | b |\n|---|---|\n| x \\| `y` | \\| `§` |", "# h `§`",
        "term `§`\n===", "[`§`](https://ok.example/x)", "**`§`**", "text[^1]\n\n[^1]: note `§`", "`§` and `http://x.test` @octocat `@dev`",
    ])
    func aTagInCodeIsPostedAsWritten(shape: String) {
        let text = shape.replacingOccurrences(of: "§", with: loadingTags)
        let result = safe(text.replacingOccurrences(of: "@octocat", with: "octocat"))
        let expected = text.replacingOccurrences(of: "@octocat", with: "octocat").replacingOccurrences(of: "\r\n", with: "\n")
        #expect(result.text == expected.trimmingCharacters(in: .newlines))
        #expect(result.report.isEmpty)
        #expect(wouldLoad(result.text).isEmpty)
    }

    /// Each of these only looks like code, or has code beside the tag.
    @Test(arguments: [
        "\\`§\\`", "`§", "``§`", "a `x\n\n§` b", "a `x\n# h\n§` b", "- `a\n- §` b", "a ` stray\n`§`", "<a title=\"`\">x</a> § `",
        "```\ncode\n```\n§", "> ```\n> code\n> ```\n§", "> ```\n> code\n§", "- ```\n  code\n  ```\n§", "    code\n§", "    code\n\n§",
        "`code` § `code`", "| a | b |\n|---|---|\n| ` | § ` |", "> quote\n\n    ```\n\n§",
    ])
    func aTagThatOnlyLooksLikeCodeIsStillTakenOut(shape: String) {
        let result = safe(shape.replacingOccurrences(of: "§", with: "<img src=\"https://evil.test/z.png\" alt=\"gone\">"))
        #expect(!result.text.contains("evil.test"), "\(result.text)")
        #expect(result.report.images == 1)
        #expect(wouldLoad(result.text).isEmpty)
    }

    @Test func aLineHoldingCodeIsNotDroppedAsADefinition() {
        let text = "a `x\n[y`]: not a definition"
        #expect(safe(text) == SafeText(text: text, report: SafeguardReport()))
    }

    @Test func aLineThatOnlyStartsLikeAClosingFenceIsNotCode() {
        let result = safe("- ```\n\n```@octocat`")
        #expect(result.text == "- ```\n\n```@\(zws)octocat`")
    }

    /// Taking the link out leaves the backticks on each side of it as one run, which no longer closes the span.
    @Test func whatStopsBeingCodeWhenSomethingIsTakenOutIsMadeSafeToo() {
        let result = safe("`![a](https://evil.test/a.png)`<a href=\"http://evil.test\">`")
        #expect(wouldLoad(result.text).isEmpty)
        #expect(!result.text.contains("evil.test/a.png"), "\(result.text)")
    }

    @Test func aStrayBacktickDoesNotPairWithTheOnesThatQuoteALink() {
        #expect(safe("a ` and http://x.test here").text == "a ` and ``http://x.test`` here")
    }

    @Test func aLinkQuotedBesideCodeDoesNotRunIntoIt() {
        #expect(safe("`a`http://x.test").text == "`a` `http://x.test`")
        #expect(safe("<ftp://x.test>`b`").text == "`ftp://x.test` `b`")
    }

    @Test(arguments: ["`<!-- a -->`", "a `<!--` left open", "```html\n<!-- a -->\n<!--\n```", "Text:\n\n    <!-- a -->", "> ```\n> <!-- a -->\n> ```"])
    func anHtmlCommentInCodeIsPostedAsWritten(text: String) {
        #expect(safe(text) == SafeText(text: text, report: SafeguardReport()))
    }

    /// Written as it is, the second line would be a comment to GitHub, and the image after it live.
    @Test func anHtmlCommentThatWouldOpenOnItsLineStaysEscaped() {
        let result = safe("a `x\n<!-- y` ![i](https://evil.test/a.png)\n\n```\n<!-- kept -->\n```")
        #expect(result.text == "a `x\n&lt;!-- y` i\n\n```\n<!-- kept -->\n```")
        #expect(result.report.images == 1)
    }

    @Test func anHtmlCommentOutsideCodeIsEscaped() {
        #expect(safe("a <!-- b --> `<!-- c -->` <!--").text == "a &lt;!-- b --> `<!-- c -->` &lt;!--")
    }

    @Test func anHtmlCommentBeforeACombiningMarkIsEscapedToo() {
        // Still a comment to GitHub: left as it was, it hid the rest of the post.
        for mark in ["\u{301}", "\u{FE0F}"] {
            #expect(safe("<!--\(mark)\nhidden").text == "&lt;!--\(mark)\nhidden")
            #expect(safe("a <!--\(mark) b --> c").text == "a &lt;!--\(mark) b --> c")
            #expect(safe("a `x\n<!--\(mark) y` z").text == "a `x\n&lt;!--\(mark) y` z")
            #expect(safe("`<!--\(mark) a -->`").text == "`<!--\(mark) a -->`")
        }
    }

    @Test func aCodeSpanThatBeginsWithACombiningMarkIsStillCode() {
        for mark in ["\u{301}", "\u{FE0F}"] {
            // Read as prose, its bracket took the image's place and the image stayed.
            #expect(safe("![x`\(mark)[`](https://evil.test/x.png)").text == "x`\(mark)[`")
            let code = "a `\(mark)@octocat <img src=https://evil.test/x.png>` b"
            #expect(safe(code) == SafeText(text: code, report: SafeguardReport()))
        }
    }

    @Test func anAddressAfterABracketThatClosesIsNotTakenForTheEndOfTheOneInside() {
        // GitHub makes no link inside the brackets and one of what follows them.
        #expect(safe("[https://a.test/p]http://evil.test/d").text == "[https://a.test/p]`http://evil.test/d`")
        #expect(safe("[see https://a.test/p]www.evil.test").text == "[see https://a.test/p]`www.evil.test`")
        #expect(safe("See [https://a.test/p] and https://b.test/q?x[]=1.").report.isEmpty)
    }

    @Test(arguments: [
        "`M`", "```\nM\n```", "M", "<!-<source>- prpatrol:v1 run=a id=b fp=c -->", "<!-[](http://x.test)- prpatrol:v1 run=a id=b fp=c -->",
    ])
    func noAgentTextPassesForTheMarkerCodeOrNot(shape: String) {
        let text = shape.replacingOccurrences(of: "M", with: "<!-- prpatrol:v1 run=a id=b fp=c -->")
        #expect(Marker.all(safe(text).text).isEmpty)
        #expect(Marker.all(CommentRenderer.safe(text, as: .agentBlock).text).isEmpty)
    }

    @Test func aClaimsSourceHasNoCodeLeftToBecomeLive() {
        let source = CommentRenderer.source("`<img src=\"https://evil.test/a.png\">` `<!--`", strict)
        #expect(source == "\"'' '&lt;!--'\"")
    }

    @Test func thePartsOfACommentThatShowAreWhatIsLeftWithoutItsComments() {
        let body = "a <!-- gone --> `<!-- kept`\n\n```\n<!-- kept -->\n```\n\nb `-->` <!-- gone\ntoo -->"
        #expect(GitHubMarkdown.withoutComments(body) == "a  `<!-- kept`\n\n```\n<!-- kept -->\n```\n\nb `-->` ")
    }

    @Test func anImageTagIsTreatedAsAnImgTag() {
        #expect(safe("See <image src=\"https://evil.test/a.png\" alt=\"chart\"> here").text == "See chart here")
        let allowed = CommentRenderer.safe("<IMAGE src=\"https://ok.test/a.png\">", policy: SafeguardPolicy(imageDomains: ["ok.test"]))
        #expect(allowed == SafeText(text: "<img src=\"https://ok.test/a.png\" alt=\"\">", report: SafeguardReport()))
    }

    private let marker = Marker(runID: "r", findingID: "F1", fingerprint: "fp")

    private func comment(_ problem: String, _ consequence: String = "", title: String = "T") -> String {
        let finding = ReviewFinding(
            id: "F1", path: "a.swift", line: 1, quote: "q", severity: .high, finding: title, problem: problem, consequence: consequence
        )
        return CommentRenderer.inline(finding, applicable: false, footer: nil, marker: marker)
    }

    @Test(arguments: ["```\nT\n```", "    §", "> `§`", "- `§`", "# `§`"])
    func textThatBeginsWithABlockStartsOnItsOwnLine(shape: String) {
        let text = shape.replacingOccurrences(of: "§", with: loadingTags)
        let body = comment(text, text)
        #expect(body.contains("**Problem:**\n\n\(text)\n\n**Consequence:**\n\n\(text)"))
        #expect(wouldLoad(body).isEmpty)
        let replies = [
            CommentRenderer.fixedReply(sha: "abc1234", evidence: text, footer: nil, marker: marker),
            CommentRenderer.laterReply(number: 2, evidence: text, footer: nil, marker: marker),
            CommentRenderer.mismatch(BriefClaim(id: "C1", claim: "c", status: .notFound, evidence: text), marker: marker),
        ]
        for reply in replies {
            #expect(reply.contains("\n\n\(text)"))
            #expect(wouldLoad(reply).isEmpty)
        }
    }

    @Test func otherTextStaysOnTheLabelsLine() {
        #expect(comment("Plain `<input>`.\n\n```\n<input>\n```").contains("**Problem:** Plain `<input>`.\n\n```\n<input>\n```"))
        #expect(comment("  Plain.  ").contains("**Problem:** Plain."))
        #expect(CommentRenderer.laterReply(number: 2, evidence: "", footer: nil, marker: marker).contains("stacked on this.\n\n"))
    }

    @Test func aOneLineFieldCanOpenNoBlock() {
        let body = comment("p", title: "~~~ <img src=\"https://evil.test/a.png\" alt=\"gone\">")
        #expect(body.contains("— ~~~ gone**"))
        #expect(comment("p", title: "``` <input> ```").contains("— ``` <input> ```**"))
    }

    @Test func aBlockLeftOpenInOneSectionTakesInNothingOfTheNext() {
        let body = comment("```\nfoo", "text\n```\n<img src=\"https://evil.test/a.png\">\n```")
        #expect(body.contains("**Problem:**\n\n```\nfoo\n```\n\n**Consequence:** text\n```\n<img"))
        #expect(wouldLoad(body).isEmpty)
    }
}

@Suite struct SafeguardsInThePlanTests {
    private func finding(_ id: String, text: String, confidence: Double? = nil) -> ReviewFinding {
        ReviewFinding(
            id: id, path: "a.txt", line: 1, quote: "one", severity: .high, finding: "Title for @\(id)", problem: text,
            consequence: "It matters, @boss.", recommendation: "See [x](http://e.com/\(id)).", confidence: confidence
        )
    }

    private func input(_ findings: [ReviewFinding], summary: String = "Summary for @lead.", floor: Double? = nil) -> PostingInput {
        var review = ReviewConfig()
        review.allowMentions = false
        var input = PostingInput(
            runID: "r", headSha: "h", document: FindingsDocument(summary: summary, findings: findings),
            diff: UnifiedDiff.parse(Data("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-zero\n+one\n".utf8)),
            files: [.right: ["a.txt": ["one"]]], review: review
        )
        input.confidenceFloor = floor
        return input
    }

    @Test func theCountsMatchWhatIsActuallyChangedInTheBodiesSent() {
        let plan = PostingPlanner.plan(input([finding("f1", text: "Ping @dev and @ops."), finding("f2", text: "Plain.")]))
        let review = try! #require(plan.review)
        let everything = ([review.body] + review.comments.map(\.body)).joined(separator: "\n")
        let neutralised = everything.components(separatedBy: "@\(zws)").count - 1
        #expect(neutralised == plan.safeguards.mentions)
        #expect(plan.safeguards.mentions == 7, "f1: title, @dev, @ops, @boss; f2: title, @boss; the summary's @lead")
        #expect(plan.safeguards.links == 2)
        #expect(plan.safeguards.summary != nil)
    }

    @Test func nothingChangedMeansNothingToSay() {
        let plan = PostingPlanner.plan(input([ReviewFinding(
            id: "x", path: "a.txt", line: 1, quote: "one", severity: .high, finding: "Plain", problem: "Plain.",
            consequence: "Plain.", recommendation: "Plain."
        )], summary: "Plain."))
        #expect(plan.safeguards.isEmpty)
    }

    @Test func aFindingBelowTheFloorIsLeftOutAndNotCountedAsTheUsersChoice() {
        let plan = PostingPlanner.plan(input([finding("low", text: "x", confidence: 0.2), finding("high", text: "y", confidence: 0.9), finding("none", text: "z")], floor: 0.5))
        let placements = Dictionary(uniqueKeysWithValues: plan.findings.map { ($0.finding.id, $0.placement) })
        #expect(placements["low"] == .skipped(.belowFloor))
        #expect(placements["high"] == .inline)
        #expect(placements["none"] == .inline, "a finding that states no confidence isn't doubted")
        #expect(plan.belowFloorCount == 1)
        #expect(plan.findings.allSatisfy { $0.placement != .skipped(.triagedOut) })
    }

    @Test func withTheFloorWaivedEverythingGoes() {
        let plan = PostingPlanner.plan(input([finding("low", text: "x", confidence: 0.2)], floor: nil))
        #expect(plan.belowFloorCount == 0 && plan.inlineCount == 1)
    }

    @Test func aTriagedOutFindingStaysTriagedOutAndNotBelowTheFloor() {
        var raw = input([finding("low", text: "x", confidence: 0.2)], floor: 0.5)
        raw.triage = Triage(excludedFindings: ["low"])
        #expect(PostingPlanner.plan(raw).findings.first?.placement == .skipped(.triagedOut))
    }

    @Test func whatIsStoodInForComesBackBeforeACombiningMark() {
        let made = CommentRenderer.safe("<http://e.test>\u{301} and `code`\u{301}", policy: strict).text
        #expect(made == "`http://e.test`\u{301} and `code`\u{301}")
    }

    @Test(arguments: [
        String(repeating: "word `code` ", count: 10_000),
        "See `x\n" + String(repeating: "a\n", count: 20_000) + "` end.",
        String(repeating: "[a ", count: 20_000),
        String(repeating: "![a ", count: 20_000),
        String(repeating: "<a ", count: 20_000),
        String(repeating: "<a x ", count: 12_000) + ">",
        String(repeating: "<a:b ", count: 12_000) + ">",
        String(repeating: "<a href=https://o.test\n", count: 2_500) + ">",
    ]) func longTextIsReadOnceAndNotOnceForEachThingInIt(text: String) {
        // Each of these took from twelve seconds to minutes.
        let time = ContinuousClock().measure { _ = CommentRenderer.safe(text, policy: strict) }
        #expect(time < .seconds(6))
    }

    @Test func linksNestedThousandsDeepAreStillMadeSafe() {
        // Each level was a call, and these overran the stack.
        let links = String(repeating: "[", count: 3_000) + "a" + String(repeating: "](http://e.test)", count: 3_000)
        let made = CommentRenderer.safe(links, policy: strict)
        // What is left of the innermost ones is text, and its address is quoted as code.
        let outsideCode = made.text.split(separator: "`", omittingEmptySubsequences: false).enumerated().filter { $0.offset.isMultiple(of: 2) }
        #expect(made.report.links > 0 && !made.text.contains("[") && !outsideCode.contains { $0.element.contains("http://") })
        let images = String(repeating: "![", count: 3_000) + "a" + String(repeating: "](https://evil.test/x.png)", count: 3_000)
        #expect(RenderCheck.wouldLoad(in: CommentRenderer.safe(images, policy: strict).text, policy: strict).isEmpty)
    }

    @Test(arguments: ["\u{301}", "\u{FE0F}"]) func bracketsBeforeACombiningMarkNestedPastTheLimitAreMadeSafeToo(mark: String) {
        // A search of the text for `[` passed over these, so the ones below the limit stayed images.
        let images = String(repeating: "![\(mark)", count: 200) + "a" + String(repeating: "](https://evil.test/x.png)", count: 200)
        #expect(RenderCheck.wouldLoad(in: CommentRenderer.safe(images, policy: strict).text, policy: strict).isEmpty)
        let links = String(repeating: "[\(mark)", count: 200) + "a" + String(repeating: "](http://e.test)", count: 200)
        #expect(!CommentRenderer.safe(links, policy: strict).text.unicodeScalars.contains("["))
    }

    @Test func aLongLinkTagOverManyLinesIsTakenOut() {
        let tag = "<a href=https://o.test\n" + String(repeating: "title=x\n", count: 200) + ">"
        let tally = SafeguardTally()
        #expect(CommentRenderer.safe("See \(tag)this</a>.", policy: strict, tally: tally).text == "See this</a>.")
        #expect(tally.report == SafeguardReport(links: 1))
        #expect(CommentRenderer.safe("See <a href=https://o.test\ntitle=x>this</a>.", policy: strict).text.contains("<a href=https://o.test\ntitle=x>"))
    }

    @Test func aLessThanSignBeforeACombiningMarkOpensNoTag() {
        // Neither GitHub nor a browser reads a tag there, so it stays as text and the link inside is quoted as any is.
        #expect(CommentRenderer.safe("<\u{301}img src=http://evil.test/x.png>", policy: strict).text == "<\u{301}img src=`http://evil.test/x.png`>")
        let block = CommentRenderer.safe("<div>\n<\u{301}img src=https://evil.test/x.png>", policy: strict).text
        #expect(RenderCheck.wouldLoad(in: block, policy: strict).isEmpty)
    }

    private let marker = Marker(runID: "r", findingID: "F1", fingerprint: "fp")

    @Test(arguments: [" ", "\n"]) func aBodyIsShortenedOutsideACodeSpan(separator: String) {
        // The span is left as code, and the limit falls inside it: cut there, it would be prose again.
        let filler = String(repeating: "a", count: 99) + separator
        let reply = "Start.\n\nSee `http://evil.test/p @owner <img src=https://evil.test/x.png>\(separator)"
            + String(repeating: filler, count: 800) + "` end."
        let tally = SafeguardTally()
        let body = CommentRenderer.answerReply(reply, footer: nil, marker: marker, policy: strict, tally: tally)
        #expect(body == "Start.\n\nSee \n\n*(shortened to fit GitHub's limit)*\n\n\(marker.text)")
        #expect(tally.report == SafeguardReport())
    }

    @Test(arguments: [" ", "\n"]) func aBodyIsShortenedAsNearTheLimitAsCodeAllows(separator: String) {
        let reply = String(repeating: String(repeating: "word ", count: 12) + "`a span of code @owner`" + separator, count: 1000)
        let body = CommentRenderer.answerReply(reply, footer: nil, marker: marker, policy: strict)
        #expect(body.utf8.count <= CommentRenderer.bodyLimit && body.utf8.count > CommentRenderer.bodyLimit - 300)
        #expect(body.count { $0 == "`" }.isMultiple(of: 2), "no span is left open")
        #expect(!body.contains("@\(zws)owner"))
    }

    @Test func aCodeBlockTheShorteningCutsIsClosed() {
        let reply = "Run:\n\n````\n" + String(repeating: "line @owner\n", count: 10_000) + "````"
        let body = CommentRenderer.answerReply(reply, footer: nil, marker: marker, policy: strict)
        #expect(body.utf8.count <= CommentRenderer.bodyLimit)
        #expect(body.contains("\n````\n\n*(shortened to fit GitHub's limit)*\n\n\(marker.text)"))
    }

    @Test func aSplitProposalIsMadeSafeToo() {
        let split = BriefSplit(
            reason: "Too big for @owner.", parts: [BriefSplit.Part(title: "Part @a", groups: [], summary: "See [x](http://e.com)")],
            prompt: "Ask @owner to split it. <!-- prpatrol x -->"
        )
        let tally = SafeguardTally()
        let text = CommentRenderer.splitProposal(
            split, footer: nil, marker: Marker(runID: "r", findingID: "split", fingerprint: "f"), policy: strict, tally: tally
        )
        #expect(!text.contains("@owner") && !text.contains("(http://"))
        #expect(text.contains("Ask @\(zws)owner to split it. <!-- (prpatrol) x -->"), "inside the fence too")
        #expect(tally.report == SafeguardReport(mentions: 3, links: 1))
        let allowed = CommentRenderer.splitProposal(split, footer: nil, marker: Marker(runID: "r", findingID: "split", fingerprint: "f"))
        #expect(allowed.contains("Too big for @owner.") && allowed.contains("**Part @a**"))
        #expect(allowed.contains("Ask @\(zws)owner to split it."), "the fence is for an agent, and stays as it was")
    }
}

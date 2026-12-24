import AppKit
import QuillMarkdown
import XCTest
@testable import Quill

/// Editorial paint: headings, quotes, rules, code wash, links, strikethrough.
/// The buffer characters stay exactly as typed.
@MainActor
final class MarkdownStyleTests: QuillAppTestCase {
    func testHeadingHashesStayBodySizedAndTitleGainsWeight() {
        let source = "# Title\n## Section\n"
        let storage = paint(source)
        XCTAssertEqual(storage.string, source)
        let light = QuillTheme.current(scheme: .light)
        let hashFont = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let titleFont = storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        XCTAssertEqual(hashFont?.pointSize ?? -1, light.bodyFont.pointSize, accuracy: 0.3, "heading hash size")
        XCTAssertGreaterThan(titleFont?.pointSize ?? 0, (hashFont?.pointSize ?? 0) + 4, "heading title size")
        let hashColor = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertTrue(Probe.sameColor(hashColor, light.syntaxColor), "heading hash color")
        let style = storage.attribute(.paragraphStyle, at: 2, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.lineHeightMultiple ?? 0, light.lineHeight, accuracy: 0.01, "heading height")
        XCTAssertGreaterThan(style?.paragraphSpacing ?? 0, 2, "heading spacing")
        XCTAssertGreaterThan(style?.paragraphSpacingBefore ?? 0, 2, "heading spacing before")
    }

    func testQuoteItalicAndCodeWashAndRuleRecede() {
        let source = "> quoted line\n\n```\nlet x = 1\n```\n\n---\n\n`code` and ~~gone~~ and [text](url)\n"
        let storage = paint(source)
        XCTAssertEqual(storage.string, source)
        let light = QuillTheme.current(scheme: .light)
        let quoteAt = 2
        let quoteColor = storage.attribute(.foregroundColor, at: quoteAt, effectiveRange: nil) as? NSColor
        XCTAssertTrue(Probe.sameColor(quoteColor, light.quoteColor), "quote color")
        let quotePara = storage.attribute(.paragraphStyle, at: quoteAt, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertGreaterThan(quotePara?.firstLineHeadIndent ?? 0, 4, "quote indent")
        let fence = (source as NSString).range(of: "let x = 1")
        // A fenced block is washed as one rect behind the block, not per glyph.
        let wash = storage.attribute(.backgroundColor, at: fence.location, effectiveRange: nil) as? NSColor
        XCTAssertNil(wash, "code block glyph wash")
        let fencePara = storage.attribute(.paragraphStyle, at: fence.location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(fencePara?.lineHeightMultiple ?? 0, light.lineHeight, accuracy: 0.01, "code height")
        XCTAssertEqual(fencePara?.paragraphSpacing ?? -1, 0, accuracy: 0.01, "code spacing")
        let rule = (source as NSString).range(of: "---")
        XCTAssertNotEqual(rule.location, NSNotFound)
        let ruleColor = storage.attribute(.foregroundColor, at: rule.location, effectiveRange: nil) as? NSColor
        XCTAssertFalse(Probe.sameColor(ruleColor, light.textColor), "rule recedes")
        let code = (source as NSString).range(of: "code")
        let codeWash = storage.attribute(.backgroundColor, at: code.location, effectiveRange: nil) as? NSColor
        XCTAssertTrue(Probe.sameColor(codeWash, light.codeBackground), "inline code wash")
        let gone = (source as NSString).range(of: "gone")
        let strike = storage.attribute(.strikethroughStyle, at: gone.location, effectiveRange: nil) as? NSNumber
        XCTAssertEqual(strike?.intValue, NSUnderlineStyle.single.rawValue, "strikethrough")
        let link = (source as NSString).range(of: "text")
        let linkColor = storage.attribute(.foregroundColor, at: link.location, effectiveRange: nil) as? NSColor
        XCTAssertTrue(Probe.sameColor(linkColor, light.linkColor), "markdown link")
    }

    func testCommentWashAndHighlightUnderlineInBothThemes() {
        let source = "{==keep==}{>>fix me<<} and `{>>code<<}`\n"
        for scheme in [ThemeChoice.light, ThemeChoice.dark] {
            let theme = QuillTheme.current(scheme: scheme)
            let storage = NSTextStorage(string: source)
            let doc = MarkdownTokenizer(text: source)
            MarkdownStyler.restyle(storage, theme: theme, spans: doc.spans, tableColumnWidth: 480)
            XCTAssertEqual(storage.string, source)
            let wash = storage.attribute(.backgroundColor, at: 13, effectiveRange: nil) as? NSColor
            XCTAssertTrue(Probe.sameColor(wash, theme.commentWash), "comment wash \(scheme)")
            XCTAssertGreaterThan(theme.commentWash.alphaComponent, 0.05)
            XCTAssertLessThan(theme.commentWash.alphaComponent, 0.25)
            let underline = storage.attribute(.underlineStyle, at: 3, effectiveRange: nil) as? NSNumber
            XCTAssertEqual(underline?.intValue, NSUnderlineStyle.single.rawValue, "highlight underline \(scheme)")
            let underlineColor = storage.attribute(.underlineColor, at: 3, effectiveRange: nil) as? NSColor
            XCTAssertTrue(Probe.sameColor(underlineColor, theme.commentUnderline), "highlight color \(scheme)")
            let marker = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            XCTAssertTrue(Probe.sameColor(marker, theme.syntaxColor), "comment marker \(scheme)")
            let code = (source as NSString).range(of: "{>>code<<}")
            let codeWash = storage.attribute(.backgroundColor, at: code.location + 3, effectiveRange: nil) as? NSColor
            XCTAssertTrue(Probe.sameColor(codeWash, theme.codeBackground), "code span not comment \(scheme)")
        }
    }

    func testBodyParagraphsUseTightLeadingAndDeliberateSpacing() {
        let source = "First paragraph that stays on one line.\n\nSecond paragraph after a blank line.\n"
        let storage = paint(source)
        let light = QuillTheme.current(scheme: .light)
        let first = storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(first?.lineHeightMultiple ?? 0, light.lineHeight, accuracy: 0.01, "body height")
        XCTAssertEqual(first?.paragraphSpacing ?? -1, 0, accuracy: 0.01, "body spacing")
        XCTAssertEqual(first?.paragraphSpacingBefore ?? -1, 0, accuracy: 0.01, "body spacing before")
        let blankAt = (source as NSString).range(of: "\n\n").location + 1
        let blank = storage.attribute(.paragraphStyle, at: blankAt, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(blank?.paragraphSpacing ?? -1, light.blankLineSpacing, accuracy: 0.2, "blank line spacing")
        XCTAssertGreaterThan(light.blankLineSpacing, 4, "paragraph gap")
        let table = light.tableParagraphStyle()
        XCTAssertEqual(table.lineHeightMultiple, light.lineHeight, accuracy: 0.01, "table height")
        XCTAssertEqual(table.paragraphSpacing, 0, accuracy: 0.01, "table spacing")
        XCTAssertGreaterThan(light.listItemSpacing, light.paragraphSpacing + 2, "list looser than body")
        let heading = light.headingParagraphStyle(level: 2)
        XCTAssertEqual(heading.lineHeightMultiple, light.lineHeight, accuracy: 0.01, "heading two height")
        XCTAssertGreaterThan(heading.paragraphSpacingBefore, light.paragraphSpacing, "heading two before")
    }

    func testLightPaperIsWarmIvoryNotWhite() {
        let light = QuillTheme.current(scheme: .light)
        let dark = QuillTheme.current(scheme: .dark)
        XCTAssertGreaterThan(Probe.channel(light.backgroundColor, 0), Probe.channel(light.backgroundColor, 2) + 0.02)
        XCTAssertGreaterThan(Probe.channel(light.backgroundColor, 0), 0.95)
        XCTAssertLessThan(Probe.channel(dark.backgroundColor, 0), 0.16)
        XCTAssertGreaterThan(Probe.channel(dark.textColor, 0), Probe.channel(dark.textColor, 2))
    }

    /// A hard line break inside a paragraph sits exactly one wrapped row below
    /// the line above. Spacing on every text line made hard-wrapped prose look
    /// like a stack of one-line paragraphs.
    func testHardBreaksMatchSoftWrapRhythm() {
        let words = Array(repeating: "alpha", count: 30).joined(separator: " ")
        let source = "\(words)\nhard break one\nhard break two\n\nnext paragraph\n"
        let harness = EditorHarness(text: source, size: NSSize(width: 220 + QuillMetrics.sideGutter * 2, height: 900), column: 220)
        defer { harness.close() }
        let tv = harness.view
        tv.layoutAdapter.ensureFullLayout()
        guard let lm = tv.textLayoutManager else {
            XCTFail("rhythm layout")
            return
        }
        let ns = source as NSString
        let rows = Probe.drawnRows(tv).filter { $0.lowerBound < ns.range(of: "\n\n").location }
        XCTAssertGreaterThan(rows.count, 3, "rhythm did not wrap")
        let tops = rows.compactMap { Probe.segmentUnion(lm, range: NSRange(location: $0.lowerBound, length: 1))?.minY }
        XCTAssertEqual(tops.count, rows.count, "rhythm rows")
        let gaps = zip(tops.dropFirst(), tops).map { $0 - $1 }
        guard let wrap = gaps.first else { return }
        for (index, gap) in gaps.enumerated() {
            XCTAssertEqual(gap, wrap, accuracy: 0.5, "rhythm row \(index + 1) gap \(gap) wrap \(wrap)")
        }
    }

    /// Enter, `o`, and typing onto a blank line change which lines are blank
    /// without changing any token. The spacing must follow anyway.
    func testBlankLineSpacingFollowsEdits() {
        let harness = EditorHarness(text: "One\nTwo\n\nThree\n")
        defer { harness.close() }
        let tv = harness.view
        let theme = tv.theme
        func spacing(line: Int) -> CGFloat {
            let start = harness.engine.buffer.line(line).start
            let style = tv.textStorage?.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
            return style?.paragraphSpacing ?? -1
        }
        XCTAssertEqual(spacing(line: 2), theme.blankLineSpacing, accuracy: 0.2, "blank at load")
        harness.type("jjiX<Esc>")
        XCTAssertEqual(spacing(line: 2), 0, accuracy: 0.2, "typed onto blank")
        harness.type("u")
        XCTAssertEqual(spacing(line: 2), theme.blankLineSpacing, accuracy: 0.2, "undo restores blank")
        harness.type("ggA<CR><Esc>")
        XCTAssertEqual(tv.string, "One\n\nTwo\n\nThree\n")
        XCTAssertEqual(spacing(line: 0), 0, accuracy: 0.2, "split text line")
        XCTAssertEqual(spacing(line: 1), theme.blankLineSpacing, accuracy: 0.2, "new blank line")
        harness.type("jo<Esc>")
        XCTAssertEqual(spacing(line: 3), theme.blankLineSpacing, accuracy: 0.2, "o blank line")
    }

    /// A fenced block is one rounded wash behind every row, fences included.
    func testFencedBlockIsOneWash() {
        let source = "Intro\n\n```swift\nlet x = 1\nlet longer = x + 2\n```\n\nAfter\n"
        let harness = EditorHarness(text: source)
        defer { harness.close() }
        let tv = harness.view
        tv.layoutAdapter.ensureFullLayout()
        let blocks = tv.codeBlockRects(in: tv.bounds)
        XCTAssertEqual(blocks.count, 1, "fence blocks \(blocks)")
        guard let block = blocks.first, let lm = tv.textLayoutManager else { return }
        let ns = source as NSString
        for needle in ["```swift", "let x", "let longer", "```\n\nAfter"] {
            let at = ns.range(of: needle).location
            guard let glyph = Probe.segmentUnion(lm, range: NSRange(location: at, length: 1)) else {
                XCTFail("fence glyph \(needle)")
                continue
            }
            let inView = glyph.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
            XCTAssertTrue(block.contains(inView), "fence \(needle) \(inView) outside \(block)")
        }
        for needle in ["Intro", "After"] {
            let at = ns.range(of: needle).location
            guard let glyph = Probe.segmentUnion(lm, range: NSRange(location: at, length: 1)) else { continue }
            let inView = glyph.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
            XCTAssertFalse(block.intersects(inView), "prose \(needle) inside the code wash")
        }
    }

    /// One bar per quote, tall enough for every line and every wrapped row.
    func testQuoteBarCoversWholeQuote() {
        let long = String(repeating: "wrap ", count: 40)
        let source = "Intro\n\n> first\n> \(long)\n> last\n\n> second quote\n"
        let harness = EditorHarness(text: source)
        defer { harness.close() }
        let tv = harness.view
        tv.layoutAdapter.ensureFullLayout()
        let bars = tv.quoteBarRects(in: tv.bounds)
        XCTAssertEqual(bars.count, 2, "quote bars \(bars)")
        let ns = source as NSString
        guard let bar = bars.first,
              let top = tv.inkBox(at: ns.range(of: "first").location),
              let bottom = tv.inkBox(at: ns.range(of: "last").location) else {
            XCTFail("quote bar geometry")
            return
        }
        XCTAssertEqual(bar.minY, top.glyph.minY, accuracy: 3, "quote bar top")
        XCTAssertEqual(bar.maxY, bottom.glyph.maxY, accuracy: 3, "quote bar bottom")
    }

    private func paint(_ source: String) -> NSTextStorage {
        let storage = NSTextStorage(string: source)
        let theme = QuillTheme.current(scheme: .light)
        let doc = MarkdownTokenizer(text: source)
        MarkdownStyler.restyle(storage, theme: theme, spans: doc.spans, tableColumnWidth: 480)
        return storage
    }
}

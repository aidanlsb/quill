import AppKit
import QuillMarkdown

extension VimTextView {
    /// Code and table washes, quote bars, and rules behind the characters.
    /// O(visible).
    func drawBlockDecorations(in rect: NSRect) {
        guard engine != nil, !isDirectoryBuffer else { return }
        let visible = visibleUTF16(in: rect)
        guard !visible.isEmpty else { return }
        theme.codeBackground.setFill()
        for block in codeBlockRects(overlapping: visible, in: rect) { fillWash(block) }
        for table in tableRects(overlapping: visible, in: rect) {
            theme.tableBackground.setFill()
            fillWash(table.block)
            if let rule = table.rule {
                theme.tableHeaderRule.setFill()
                rule.fill()
            }
        }
        theme.quoteBarColor.setFill()
        for bar in quoteBarRects(overlapping: visible, in: rect) {
            NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
        }
        for span in tokenizer.spans(overlapping: visible) where span.token == .thematicBreak {
            drawThematicRule(utf16: span.range.lowerBound, in: rect)
        }
    }

    private func fillWash(_ block: NSRect) {
        NSBezierPath(roundedRect: block, xRadius: 6, yRadius: 6).fill()
    }

    /// One rounded wash behind each run of fenced lines, fences included. A
    /// per-glyph background left a ragged block with gaps between rows. A run
    /// that continues past the dirty rect runs off its edge, so a partial redraw
    /// never paints a corner in the middle of a block.
    func codeBlockRects(in dirty: NSRect) -> [NSRect] {
        codeBlockRects(overlapping: visibleUTF16(in: dirty), in: dirty)
    }

    /// One bar per quote, from the top of its first row to the foot of its last.
    func quoteBarRects(in dirty: NSRect) -> [NSRect] {
        quoteBarRects(overlapping: visibleUTF16(in: dirty), in: dirty)
    }

    /// One wash per table, and the rule under its alignment row.
    func tableRects(in dirty: NSRect) -> [(block: NSRect, rule: NSRect?)] {
        tableRects(overlapping: visibleUTF16(in: dirty), in: dirty)
    }

    fileprivate func codeBlockRects(overlapping visible: Range<Int>, in dirty: NSRect) -> [NSRect] {
        runs(of: .fence, overlapping: visible, joining: 2).compactMap { run in
            washRect(
                run,
                in: dirty,
                continuesBefore: continues(.fence, before: run.lowerBound),
                continuesAfter: continues(.fence, after: run.upperBound)
            )
        }
    }

    fileprivate func quoteBarRects(overlapping visible: Range<Int>, in dirty: NSRect) -> [NSRect] {
        runs(of: .blockquote, overlapping: visible, joining: 1).compactMap { run in
            guard let edges = blockEdges(
                run,
                pad: 2,
                in: dirty,
                continuesBefore: continues(.blockquote, before: run.lowerBound),
                continuesAfter: continues(.blockquote, after: run.upperBound)
            ) else { return nil }
            let bar = NSRect(x: textContainerOrigin.x, y: edges.top, width: 2, height: edges.bottom - edges.top)
            return bar.intersects(dirty) ? bar : nil
        }
    }

    fileprivate func tableRects(overlapping visible: Range<Int>, in dirty: NSRect) -> [(block: NSRect, rule: NSRect?)] {
        guard tokenizer.acceptsEdits, !visible.isEmpty else { return [] }
        return tokenizer.tableBlocks(overlapping: visible).compactMap { table in
            let rows = table.rows.filter { $0.range.overlaps(visible) }
            guard let first = rows.first, let last = rows.last,
                  let block = washRect(
                      first.range.lowerBound..<last.range.upperBound,
                      in: dirty,
                      continuesBefore: first.range != table.rows.first?.range,
                      continuesAfter: last.range != table.rows.last?.range
                  ) else { return nil }
            var rule: NSRect?
            if let separator = rows.first(where: { $0.role == .separator }),
               let box = inkBox(at: max(separator.range.lowerBound, separator.range.upperBound - 1)) {
                rule = NSRect(x: block.minX, y: box.glyph.maxY + 3.5, width: block.width, height: 1)
            }
            return (block, rule)
        }
    }

    /// Consecutive lines carrying `token`. `joining` is the largest gap, in
    /// UTF-16 units, that still counts as the next line.
    private func runs(of token: MarkdownToken, overlapping visible: Range<Int>, joining: Int) -> [Range<Int>] {
        guard !visible.isEmpty else { return [] }
        var runs: [Range<Int>] = []
        for span in tokenizer.spans(overlapping: visible) where span.token == token {
            if let last = runs.last, span.range.lowerBound <= last.upperBound + joining {
                runs[runs.count - 1] = last.lowerBound..<max(last.upperBound, span.range.upperBound)
            } else {
                runs.append(span.range)
            }
        }
        return runs
    }

    private func washRect(
        _ run: Range<Int>,
        in dirty: NSRect,
        continuesBefore: Bool,
        continuesAfter: Bool
    ) -> NSRect? {
        guard let container = textContainer, let first = inkBox(at: run.lowerBound), let edges = blockEdges(
            run,
            pad: 7,
            in: dirty,
            continuesBefore: continuesBefore,
            continuesAfter: continuesAfter
        ) else { return nil }
        let padX: CGFloat = 12
        let top = min(edges.top, first.row.minY)
        let block = NSRect(
            x: textContainerOrigin.x + container.lineFragmentPadding - padX,
            y: top,
            width: container.size.width - container.lineFragmentPadding * 2 + padX * 2,
            height: max(1, edges.bottom - top)
        )
        return block.intersects(dirty) ? block : nil
    }

    /// Measured from the letters, not the row: line height puts its extra space
    /// above the glyphs, so a row-sized box looks like it slid upward.
    private func blockEdges(
        _ run: Range<Int>,
        pad: CGFloat,
        in dirty: NSRect,
        continuesBefore: Bool,
        continuesAfter: Bool
    ) -> (top: CGFloat, bottom: CGFloat)? {
        guard let first = inkBox(at: run.lowerBound),
              let last = inkBox(at: max(run.lowerBound, run.upperBound - 1)) else { return nil }
        var top = first.glyph.minY - pad
        var bottom = last.glyph.maxY + pad
        if continuesBefore { top = min(top, dirty.minY - 8) }
        if continuesAfter { bottom = max(bottom, dirty.maxY + 8) }
        return (top, bottom)
    }

    private func continues(_ token: MarkdownToken, before utf16: Int) -> Bool {
        guard utf16 > 1 else { return false }
        return tokenizer.spans(overlapping: (utf16 - 2)..<(utf16 - 1)).contains { $0.token == token }
    }

    private func continues(_ token: MarkdownToken, after utf16: Int) -> Bool {
        let probe = utf16 + 1
        guard probe < tokenizer.utf16Count else { return false }
        return tokenizer.spans(overlapping: probe..<(probe + 1)).contains { $0.token == token }
    }

    fileprivate func drawThematicRule(utf16: Int, in dirty: NSRect) {
        guard let box = inkBox(at: utf16), box.row.intersects(dirty) else { return }
        let width = max(24, (textContainer?.size.width ?? box.row.width) - 16)
        let rule = NSRect(
            x: textContainerInset.width + 8,
            y: box.row.midY - 0.5,
            width: width,
            height: 1
        )
        theme.ruleColor.setFill()
        NSBezierPath(roundedRect: rule, xRadius: 0.5, yRadius: 0.5).fill()
    }

    fileprivate func visibleUTF16(in rect: NSRect) -> Range<Int> {
        guard let lm = textLayoutManager else { return 0..<0 }
        let origin = textContainerOrigin
        let probe = CGPoint(x: 0, y: max(0, rect.minY - origin.y))
        let startLoc = lm.textLayoutFragment(for: probe)?.rangeInElement.location ?? lm.documentRange.location
        let doc = lm.documentRange.location
        let start = max(0, lm.offset(from: doc, to: startLoc))
        var end = start
        let docEnd = lm.offset(from: doc, to: lm.documentRange.endLocation)
        lm.enumerateTextLayoutFragments(from: startLoc, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let minY = frame.minY + origin.y
            if minY >= rect.maxY { return false }
            let fragmentEnd = lm.offset(from: doc, to: fragment.rangeInElement.endLocation)
            if fragmentEnd != NSNotFound { end = max(end, fragmentEnd) }
            return true
        }
        if docEnd != NSNotFound { end = min(end, docEnd) }
        return start..<max(start, end)
    }

    /// The screen row holding `utf16`: the full-width row, the laid-out line,
    /// and the ascender-to-descender band its letters occupy.
    func inkBox(at utf16: Int) -> (row: NSRect, text: NSRect, glyph: NSRect)? {
        guard let lm = textLayoutManager else { return nil }
        let doc = lm.documentRange.location
        let index = min(max(0, utf16), (string as NSString).length)
        guard let location = lm.location(doc, offsetBy: index),
              let fragment = lm.textLayoutFragment(for: location) else { return nil }
        let fragmentStart = lm.offset(from: doc, to: fragment.rangeInElement.location)
        let local = index - fragmentStart
        guard let line = fragment.textLineFragments.first(where: { line in
            let span = line.characterRange
            return local >= span.location && local < span.location + max(span.length, 1)
        }) ?? fragment.textLineFragments.last else { return nil }
        let container = textContainerOrigin
        let fragmentFrame = fragment.layoutFragmentFrame
        var text = line.typographicBounds
        text.origin.x += container.x + fragmentFrame.minX
        text.origin.y += container.y + fragmentFrame.minY
        var row = text
        row.origin.x = 0
        row.size.width = bounds.width
        let at = min(max(0, line.characterRange.location), max(0, line.attributedString.length - 1))
        let lineFont = line.attributedString.length > 0
            ? line.attributedString.attribute(.font, at: at, effectiveRange: nil) as? NSFont
            : nil
        let face = lineFont ?? font ?? theme.bodyFont
        var glyph = text
        glyph.origin.y = text.minY + line.glyphOrigin.y - face.ascender
        glyph.size.height = face.ascender - face.descender
        return (row, text, glyph)
    }
}

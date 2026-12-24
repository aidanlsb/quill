import AppKit
import QuillFS
import QuillText
import QuillVim

/// One buffer line paired with the directory anchor that save will see.
/// The anchor scan matches `AppModel.listingLines`, so marks describe that diff.
struct DirectoryBufferLine: Equatable, Sendable {
    var text: String
    var anchorID: UInt64?
    var sourcePath: String?
    var sourceIsDirectory: Bool
    var transfer: DirectoryTransfer?
}

enum DirectoryMark: Equatable, Sendable {
    case unchanged
    case created
    case renamed(from: String)
    case moved
    case copied
}

struct DirectoryLineStyle: Equatable, Sendable {
    var text: String
    var name: String
    var isDirectory: Bool
    var isDotfile: Bool
    var mark: DirectoryMark
    /// SF Symbol. Empty lines have none, so the gutter stays clear.
    var symbolName: String?
}

struct DirectoryGhost: Equatable, Sendable {
    var name: String
    var isDirectory: Bool
    var isDotfile: Bool
    var symbolName: String
}

struct DirectoryStyle: Equatable, Sendable {
    var header: String
    var lines: [DirectoryLineStyle]
    var deleted: [DirectoryGhost]
}

enum DirectoryStyleBuilder {
    /// `home` itself is `~/`. A descendant is `~/rest/`. Other paths keep their spelling and gain a trailing slash.
    static func abbreviatedDirectory(path: String, home: String) -> String {
        if path.isEmpty { return "" }
        let directory = standardize(path)
        let base = standardize(home)
        let shown: String
        if directory == base {
            shown = "~"
        } else if base != "/", directory.hasPrefix(base + "/") {
            shown = "~" + directory.dropFirst(base.count)
        } else {
            shown = directory
        }
        if shown == "/" { return "/" }
        return shown.hasSuffix("/") ? shown : shown + "/"
    }

    static func style(
        directoryPath: String,
        homePath: String,
        lines: [DirectoryBufferLine],
        original: [DirEntry]
    ) -> DirectoryStyle {
        var used: Set<UInt64> = []
        var styled: [DirectoryLineStyle] = []
        styled.reserveCapacity(lines.count)
        for line in lines {
            if let id = line.anchorID { used.insert(id) }
            styled.append(styleLine(line))
        }
        var deleted: [DirectoryGhost] = []
        for entry in original {
            guard let id = entry.entryID, !used.contains(id) else { continue }
            deleted.append(DirectoryGhost(
                name: entry.displayName,
                isDirectory: entry.isDirectory,
                isDotfile: entry.name.hasPrefix("."),
                symbolName: symbolName(isDirectory: entry.isDirectory)
            ))
        }
        deleted.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return DirectoryStyle(
            header: abbreviatedDirectory(path: directoryPath, home: homePath),
            lines: styled,
            deleted: deleted
        )
    }

    @MainActor
    static func lines(from buffer: TextBuffer) -> [DirectoryBufferLine] {
        buffer.directoryEntryLines().map { entry in
            let (line, anchor) = entry
            if let anchor, case .directoryEntry(let path, let isDir, let transfer) = anchor.kind {
                return DirectoryBufferLine(
                    text: line,
                    anchorID: anchor.id.raw,
                    sourcePath: path,
                    sourceIsDirectory: isDir,
                    transfer: transfer
                )
            }
            return DirectoryBufferLine(
                text: line,
                anchorID: nil,
                sourcePath: nil,
                sourceIsDirectory: false,
                transfer: nil
            )
        }
    }

    static func label(for mark: DirectoryMark) -> String? {
        switch mark {
        case .unchanged: return nil
        case .created: return "new"
        case .renamed: return "rename"
        case .moved: return "move"
        case .copied: return "copy"
        }
    }

    static func symbolName(isDirectory: Bool) -> String {
        isDirectory ? "folder" : "doc"
    }

    private static func styleLine(_ line: DirectoryBufferLine) -> DirectoryLineStyle {
        let parsed = ParsedDirLine(line.text)
        if parsed.name.isEmpty {
            return DirectoryLineStyle(
                text: line.text,
                name: "",
                isDirectory: false,
                isDotfile: false,
                mark: .unchanged,
                symbolName: nil
            )
        }
        let display = parsed.isDirectory ? parsed.name + "/" : parsed.name
        let mark: DirectoryMark
        if let transfer = line.transfer {
            switch transfer {
            case .move:
                mark = .moved
            case .copy:
                mark = .copied
            case .identity:
                let original = displayName(path: line.sourcePath ?? "", isDirectory: line.sourceIsDirectory)
                mark = original == display ? .unchanged : .renamed(from: original)
            }
        } else {
            mark = .created
        }
        return DirectoryLineStyle(
            text: line.text,
            name: parsed.name,
            isDirectory: parsed.isDirectory,
            isDotfile: parsed.name.hasPrefix("."),
            mark: mark,
            symbolName: symbolName(isDirectory: parsed.isDirectory)
        )
    }

    private static func displayName(path: String, isDirectory: Bool) -> String {
        let name = (path as NSString).lastPathComponent
        if name.isEmpty { return "" }
        return isDirectory ? name + "/" : name
    }

    private static func standardize(_ raw: String) -> String {
        let path = URL(fileURLWithPath: raw).standardizedFileURL.path
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }
}

@MainActor
enum DirectoryStyler {
    static func apply(_ storage: NSTextStorage, theme: QuillTheme, style: DirectoryStyle) {
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        storage.beginEditing()
        if full.length > 0 {
            storage.setAttributes(attributes(theme), range: full)
        }
        let lines = LineIndex(storage.string)
        for (index, line) in style.lines.enumerated() where index < lines.lineCount {
            let content = lines.line(index).content
            if content.isEmpty { continue }
            let range = NSRange(location: content.lowerBound, length: content.count)
            storage.addAttribute(.font, value: theme.directoryFont, range: range)
            storage.addAttribute(.foregroundColor, value: foreground(line, theme: theme), range: range)
        }
        storage.endEditing()
    }

    static func foreground(_ line: DirectoryLineStyle, theme: QuillTheme) -> NSColor {
        if line.isDotfile { return theme.dimColor }
        if line.isDirectory { return theme.directoryAccentColor }
        return theme.textColor
    }

    static func markColor(_ mark: DirectoryMark, theme: QuillTheme) -> NSColor {
        switch mark {
        case .unchanged: return theme.dimColor
        case .created: return theme.directoryCreatedColor
        case .renamed, .moved, .copied: return theme.directoryRenamedColor
        }
    }

    private static func attributes(_ theme: QuillTheme) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        para.lineBreakMode = .byTruncatingTail
        para.lineHeightMultiple = QuillMetrics.directoryLineHeight
        para.paragraphSpacing = 0
        return [
            .font: theme.directoryFont,
            .foregroundColor: theme.textColor,
            .paragraphStyle: para,
        ]
    }
}

@MainActor
extension VimTextView {
    func invalidateDirectoryStyle() {
        directoryStyleCache = nil
    }

    func currentDirectoryStyle() -> DirectoryStyle {
        if let directoryStyleCache { return directoryStyleCache }
        let style = DirectoryStyleBuilder.style(
            directoryPath: directoryURL?.path ?? "",
            homePath: FileManager.default.homeDirectoryForCurrentUser.path,
            lines: DirectoryStyleBuilder.lines(from: engine.buffer),
            original: directoryEntries
        )
        directoryStyleCache = style
        return style
    }

    func invalidateDirectoryCaret(from oldUTF16: Int, to newUTF16: Int) {
        guard oldUTF16 != newUTF16 else { return }
        var dirty: NSRect?
        if let old = directoryLineRect(at: oldUTF16) { dirty = old }
        if let new = directoryLineRect(at: newUTF16) {
            dirty = dirty.map { $0.union(new) } ?? new
        }
        if let dirty { setNeedsDisplay(dirty) }
    }

    @discardableResult
    func restyleDirectoryBuffer() -> CGFloat {
        let style = currentDirectoryStyle()
        directoryHeaderText = style.header
        if let storage = textStorage {
            DirectoryStyler.apply(storage, theme: theme, style: style)
        }
        return QuillMetrics.directoryRowHeight(for: theme.directoryFont) * CGFloat(style.deleted.count)
    }

    func drawDirectoryBackground(in rect: NSRect) {
        backgroundColor.setFill()
        rect.fill()
        guard engine != nil, engine.buffer.lineCount > 0 else { return }
        let index = clampUTF16(selectedRange().location)
        guard let row = directoryLineRect(at: index), row.intersects(rect) else { return }
        theme.directoryHighlightColor.setFill()
        let band = NSRect(x: 14, y: row.minY, width: max(1, bounds.width - 28), height: row.height)
        NSBezierPath(roundedRect: band, xRadius: 6, yRadius: 6).fill()
    }

    func drawDirectoryDecorations(in rect: NSRect) {
        MainActor.assumeIsolated { self.onDirectoryDecorations?() }
        guard engine != nil else { return }
        let style = currentDirectoryStyle()
        let header = NSRect(
            x: 0,
            y: 0,
            width: bounds.width,
            height: QuillMetrics.directoryHeaderHeight + 8
        )
        if header.intersects(rect) {
            drawDirectoryHeader(style.header)
        }
        let hasNames = style.lines.contains { !$0.name.isEmpty }
        if !hasNames, style.deleted.isEmpty {
            drawDirectoryEmptyHint(below: header)
        }
        let scan = visibleDirectoryLines(in: rect)
        for index in scan.lineIndexes where index < style.lines.count && index < engine.buffer.lineCount {
            let line = style.lines[index]
            let utf16 = engine.buffer.line(index).start
            guard let box = directoryLineBox(at: utf16), box.row.intersects(rect) else { continue }
            guard let symbol = line.symbolName else { continue }
            let color = DirectoryStyler.foreground(line, theme: theme)
            drawDirectorySymbol(symbol, color: color, midY: box.glyph.midY)
            if let label = DirectoryStyleBuilder.label(for: line.mark) {
                drawDirectoryMarkBar(DirectoryStyler.markColor(line.mark, theme: theme), row: box.glyph)
                drawDirectoryLabel(label, color: DirectoryStyler.markColor(line.mark, theme: theme), after: box.text, baseline: box.glyph)
            }
        }
        let rowHeight = QuillMetrics.directoryRowHeight(for: theme.directoryFont)
        let anchorY = scan.reachedEnd
            ? scan.lastMaxY
            : textContainerOrigin.y + CGFloat(engine.buffer.lineCount) * rowHeight
        guard !style.deleted.isEmpty else { return }
        let ghosts = NSRect(
            x: 0,
            y: anchorY,
            width: bounds.width,
            height: rowHeight * CGFloat(style.deleted.count)
        )
        guard ghosts.intersects(rect) else { return }
        for (index, ghost) in style.deleted.enumerated() {
            let row = NSRect(x: 0, y: anchorY + CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
            guard row.intersects(rect) else { continue }
            let color = theme.dimColor
            drawDirectorySymbol(ghost.symbolName, color: color, midY: row.midY)
            drawDirectoryMarkBar(theme.directoryDeletedColor, row: row.insetBy(dx: 0, dy: 3))
            let struck: [NSAttributedString.Key: Any] = [
                .font: theme.directoryFont,
                .foregroundColor: color,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: color,
            ]
            let nameSize = (ghost.name as NSString).size(withAttributes: struck)
            let name = NSRect(
                x: textContainerInset.width,
                y: row.midY - nameSize.height / 2,
                width: max(nameSize.width, 1),
                height: nameSize.height
            )
            (ghost.name as NSString).draw(with: name, options: [.usesLineFragmentOrigin], attributes: struck)
            drawDirectoryLabel("delete", color: theme.directoryDeletedColor, after: name, baseline: name)
        }
    }

    private struct DirectoryLineScan {
        var lineIndexes: [Int] = []
        var reachedEnd = false
        var lastMaxY: CGFloat = 0
    }

    /// Fragments that intersect `rect`, laid out from the top of that rect downward.
    private func visibleDirectoryLines(in rect: NSRect) -> DirectoryLineScan {
        var scan = DirectoryLineScan()
        scan.lastMaxY = textContainerOrigin.y
        guard let lm = textLayoutManager, engine != nil else { return scan }
        let origin = textContainerOrigin
        let probe = CGPoint(x: 0, y: max(0, rect.minY - origin.y))
        let start = lm.textLayoutFragment(for: probe)?.rangeInElement.location ?? lm.documentRange.location
        let doc = lm.documentRange.location
        let docEnd = lm.offset(from: doc, to: lm.documentRange.endLocation)
        lm.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let minY = frame.minY + origin.y
            let maxY = frame.maxY + origin.y
            if minY >= rect.maxY { return false }
            scan.lastMaxY = max(scan.lastMaxY, maxY)
            let utf16 = lm.offset(from: doc, to: fragment.rangeInElement.location)
            if utf16 != NSNotFound, engine.buffer.lineCount > 0 {
                let line = engine.buffer.lineIndex(containing: utf16)
                if scan.lineIndexes.last != line {
                    scan.lineIndexes.append(line)
                }
            }
            let end = lm.offset(from: doc, to: fragment.rangeInElement.endLocation)
            if docEnd != NSNotFound, end != NSNotFound, end >= docEnd {
                scan.reachedEnd = true
            }
            return true
        }
        return scan
    }

    private func drawDirectoryEmptyHint(below header: NSRect) {
        let rect = NSRect(
            x: QuillMetrics.directoryIconLeading,
            y: QuillMetrics.directoryHeaderHeight + QuillMetrics.directoryHeaderGap,
            width: max(1, bounds.width - QuillMetrics.directoryIconLeading - 16),
            height: 18
        )
        let attrs: [NSAttributedString.Key: Any] = [
            .font: theme.directoryHeaderFont,
            .foregroundColor: theme.dimColor,
        ]
        ("empty folder" as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    private func drawDirectoryHeader(_ header: String) {
        guard !header.isEmpty else { return }
        let rect = NSRect(
            x: QuillMetrics.directoryIconLeading,
            y: QuillMetrics.directoryHeaderHeight - 22,
            width: max(1, bounds.width - QuillMetrics.directoryIconLeading - 16),
            height: QuillMetrics.directoryHeaderHeight
        )
        let attrs: [NSAttributedString.Key: Any] = [
            .font: theme.directoryHeaderFont,
            .foregroundColor: theme.dimColor,
        ]
        (header as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )
    }

    private func drawDirectorySymbol(_ name: String, color: NSColor, midY: CGFloat) {
        let size = QuillMetrics.directoryIconSize
        let left = QuillMetrics.directoryIconLeading
        let base = NSImage.SymbolConfiguration(pointSize: size - 2, weight: .regular)
        let tinted = base.applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(tinted) {
            // Each symbol keeps its own proportions, centered in one icon column.
            let rect = NSRect(
                x: left + (size - image.size.width) / 2,
                y: midY - image.size.height / 2,
                width: image.size.width,
                height: image.size.height
            )
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.85, respectFlipped: true, hints: nil)
            return
        }
        let rect = NSRect(x: left, y: midY - size / 2, width: size, height: size)
        let glyph = name == "folder" ? "/" : "·"
        (glyph as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: [
            .font: theme.directoryFont,
            .foregroundColor: color,
        ])
    }

    private func drawDirectoryMarkBar(_ color: NSColor, row: NSRect) {
        let bar = NSRect(x: 6, y: row.minY, width: 3, height: max(1, row.height))
        color.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
    }

    private func drawDirectoryLabel(_ label: String, color: NSColor, after text: NSRect, baseline: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: theme.directoryHeaderFont,
            .foregroundColor: color,
        ]
        let size = (label as NSString).size(withAttributes: attrs)
        var originX = text.maxX + 12
        if originX + size.width > bounds.width - 8 {
            originX = bounds.width - 8 - size.width
        }
        let rect = NSRect(x: max(8, originX), y: baseline.midY - size.height / 2, width: size.width + 2, height: size.height)
        (label as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    private func directoryLineRect(at utf16: Int) -> NSRect? {
        // Centered on the letters. The laid-out row keeps its spare height above them.
        directoryLineBox(at: utf16).map { box in
            box.row.offsetBy(dx: 0, dy: box.glyph.midY - box.row.midY)
        }
    }

    private func directoryLineBox(at utf16: Int) -> (row: NSRect, text: NSRect, glyph: NSRect)? {
        inkBox(at: utf16)
    }
}

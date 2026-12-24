import AppKit
import QuillVim

/// Quiet orientation for an empty buffer. Drawn in the writing column, never
/// as buffer characters. Clicks pass through to the text view.
@MainActor
final class EmptyCanvasView: NSView {
    var theme: QuillTheme? {
        didSet { needsDisplay = true }
    }
    var title: String = "Quill" {
        didSet { if title != oldValue { needsDisplay = true } }
    }
    var untitled: Bool = true {
        didSet { if untitled != oldValue { needsDisplay = true } }
    }
    var leader: String = " " {
        didSet { if leader != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = false
        setAccessibilityIdentifier("quill.emptyCanvas")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Empty editor")
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 8, bounds.height > 8, let theme else { return }
        let size = theme.bodyFont.pointSize
        var y: CGFloat = 0
        y += drawText(
            untitled ? "Quill" : title,
            at: NSPoint(x: 0, y: y),
            font: .systemFont(ofSize: size * 1.38, weight: .semibold),
            color: theme.textColor.withAlphaComponent(0.72)
        )
        y += size * 0.9
        let keyFont = NSFont.monospacedSystemFont(ofSize: size * 0.8125, weight: .regular)
        let actionFont = NSFont.systemFont(ofSize: size * 0.875)
        for hint in hints {
            drawText(hint.action, at: NSPoint(x: 0, y: y), font: actionFont, color: theme.dimColor)
            drawText(hint.key, at: NSPoint(x: size * 8.5, y: y), font: keyFont, color: theme.accentColor)
            y += size * 1.6
        }
    }

    @discardableResult
    private func drawText(_ text: String, at point: NSPoint, font: NSFont, color: NSColor) -> CGFloat {
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let height = line.size().height
        line.draw(
            with: NSRect(x: point.x, y: point.y, width: max(1, bounds.width - point.x), height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
        return height
    }

    private var hints: [(key: String, action: String)] {
        let leaderKey = Self.displayLeader(leader)
        return [
            ("i", "Start writing"),
            ("\(leaderKey) s f", "Find a file"),
            ("-", "Browse folder"),
            ("⌘K", "All commands"),
        ]
    }

    static func displayLeader(_ leader: String) -> String {
        if leader == " " || leader.isEmpty { return "Space" }
        if leader == "\t" { return "Tab" }
        return leader
    }
}

extension VimTextView {
    /// True while the empty-canvas overlay is in the tree and unhidden.
    var isEmptyCanvasVisible: Bool {
        emptyCanvas.superview === self && !emptyCanvas.isHidden
    }

    func updateEmptyCanvas() {
        let show = shouldShowEmptyCanvas()
        if show {
            if emptyCanvas.superview !== self {
                addSubview(emptyCanvas, positioned: .below, relativeTo: nil)
            }
            emptyCanvas.theme = theme
            emptyCanvas.title = emptyCanvasTitle
            emptyCanvas.untitled = emptyCanvasUntitled
            emptyCanvas.leader = emptyCanvasLeader
            emptyCanvas.frame = emptyCanvasFrame()
            if emptyCanvas.isHidden { emptyCanvas.isHidden = false }
        } else if !emptyCanvas.isHidden || emptyCanvas.superview != nil {
            emptyCanvas.isHidden = true
            emptyCanvas.removeFromSuperview()
        }
    }

    func shouldShowEmptyCanvas() -> Bool {
        guard engine != nil else { return false }
        guard !isDirectoryBuffer else { return false }
        guard engine.buffer.count == 0, string.isEmpty else { return false }
        switch engine.mode {
        case .normal, .operatorPending, .findChar:
            return true
        default:
            return false
        }
    }

    fileprivate func emptyCanvasFrame() -> NSRect {
        let originY = textContainerInset.height + theme.bodyFont.pointSize * theme.lineHeight * 1.8
        let width = max(160, (textContainer?.size.width ?? 280))
        let height: CGFloat = 220
        return NSRect(
            x: textContainerInset.width,
            y: originY,
            width: width,
            height: height
        )
    }
}

import AppKit
import QuillVim

/// Status line under the writing column: the document title and a message on
/// the left, the mode and `line:column` on the right. It shares the column's
/// edges, so the page has one left margin. Type only, no boxes.
@MainActor
final class StatusChrome: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let modeLabel = NSTextField(labelWithString: "")
    private let positionLabel = NSTextField(labelWithString: "")
    /// Distance from each window edge to the text it lines up with.
    var margin: CGFloat = QuillMetrics.sideGutter {
        didSet { if margin != oldValue { needsLayout = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        titleLabel.font = .systemFont(ofSize: 12)
        messageLabel.font = .systemFont(ofSize: 12)
        modeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        messageLabel.lineBreakMode = .byTruncatingTail
        modeLabel.setAccessibilityIdentifier("quill.status.mode")
        for label in [titleLabel, messageLabel, modeLabel, positionLabel] {
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { nil }

    func apply(
        theme: QuillTheme,
        directory: Bool,
        mode: String,
        title: String,
        modified: Bool,
        message: String,
        position: String
    ) {
        let background = directory ? theme.directoryBackgroundColor : theme.backgroundColor
        layer?.backgroundColor = background.cgColor
        // `:` and `/` lines are being typed, so they take the title's place.
        let typing = mode == "COMMAND" || mode == "SEARCH"
        set(titleLabel, typing ? "" : (modified ? "\(title) •" : title), theme.dimColor)
        set(messageLabel, message, typing ? theme.textColor : theme.dimColor)
        // The block caret already says NORMAL, so that word stays quiet.
        set(modeLabel, mode.capitalized, mode == "NORMAL" ? theme.dimColor : theme.accentColor)
        set(positionLabel, position, theme.dimColor)
        needsLayout = true
    }

    private func set(_ label: NSTextField, _ text: String, _ color: NSColor) {
        if label.stringValue != text { label.stringValue = text }
        label.textColor = color
    }

    override func layout() {
        super.layout()
        let height: CGFloat = 16
        let y = floor((bounds.height - height) / 2)
        let gap: CGFloat = 16
        var right = bounds.width - margin
        // A label's cell insets its text by two points. Place the frame so the
        // letters, not the cell, sit on the margin.
        let inset: CGFloat = 2
        func place(_ label: NSTextField, x: CGFloat, width: CGFloat) {
            label.frame = NSRect(x: x - inset, y: y, width: width > 0 ? width + inset * 2 : 0, height: height)
        }
        for label in [positionLabel, modeLabel] {
            let width = textWidth(label)
            place(label, x: right - width, width: width)
            right -= width + gap
        }
        let available = max(0, right - margin)
        let title = textWidth(titleLabel)
        let message = textWidth(messageLabel)
        // A long message may push the title down to 40% of the line, not off it.
        let titleWidth = min(title, message > 0 ? max(available * 0.4, available - message - gap) : available)
        place(titleLabel, x: margin, width: titleWidth)
        let messageX = titleWidth > 0 ? titleWidth + gap : 0
        place(messageLabel, x: margin + messageX, width: max(0, min(message, available - messageX)))
    }

    private func textWidth(_ label: NSTextField) -> CGFloat {
        label.stringValue.isEmpty ? 0 : ceil(label.attributedStringValue.size().width) + 1
    }
}

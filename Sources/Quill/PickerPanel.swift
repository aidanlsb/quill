import AppKit
import SwiftUI
import QuillSearch

/// Telescope-style picker. The query is an unbezeled field in the text color,
/// with its own caret, so typed characters stay visible while results filter.
struct PickerPanel: View {
    var model: AppModel

    private var opened: PickerSession? {
        if case .picker(let session) = model.prompt { session } else { nil }
    }

    private static let width: CGFloat = 620
    private static let rowHeight: CGFloat = 32
    private static let visibleRows = 11
    /// Text inside the panel lines up on this inset.
    private static let inset: CGFloat = 20

    var body: some View {
        ZStack(alignment: .top) {
            Color(model.theme.backgroundColor).opacity(0.6)
                .contentShape(Rectangle())
            if let opened {
                panel(opened)
                    .frame(maxWidth: Self.width)
                    .padding(.horizontal, 24)
                    .padding(.top, 72)
                    .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(PickerKeyCatcher(model: model))
    }

    private func panel(_ opened: PickerSession) -> some View {
        let theme = model.theme
        let shape = RoundedRectangle(cornerRadius: QuillMetrics.panelRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            prompt(opened.picker)
            divider
            results(opened)
            if let preview = opened.picker.selected?.preview, !preview.isEmpty {
                divider
                Text(preview)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(3)
                    .lineLimit(8)
                    .foregroundStyle(Color(theme.dimColor))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Self.inset)
                    .padding(.vertical, 14)
                    .textSelection(.enabled)
            }
        }
        .background(Color(theme.backgroundColor))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(theme.textColor).opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 28, y: 12)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(model.theme.textColor).opacity(0.08))
            .frame(height: 1)
    }

    private func prompt(_ picker: PickerEngine) -> some View {
        let theme = model.theme
        let mono = theme.monoFont
        let line = max(16, ceil(mono.ascender - mono.descender + 4))
        let small = NSFont.systemFont(ofSize: 11)
        let count = picker.items.count
        let selected = count == 0 ? 0 : picker.selectedIndex + 1
        let caret = caretX(query: picker.query, cursor: picker.queryCursor, font: mono)
        return HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                PickerLineField(
                    text: picker.query,
                    placeholder: queryPlaceholder,
                    font: mono,
                    color: theme.textColor,
                    placeholderFont: mono,
                    placeholderColor: theme.dimColor.withAlphaComponent(0.7),
                    identifier: "quill.picker.query",
                    style: .query
                )
                .frame(maxWidth: .infinity, minHeight: line, maxHeight: line, alignment: .leading)
                HStack(spacing: 0) {
                    Color.clear.frame(width: caret, height: 1)
                    if picker.mode == .insert {
                        PickerCaret(color: theme.accentColor)
                            .frame(width: 1.5, height: line * 0.8)
                            .offset(x: -1.5)
                    }
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
            }
            .frame(height: line)
            PickerLineField(
                text: picker.mode == .insert ? "INSERT" : "NORMAL",
                font: small,
                color: picker.mode == .insert ? theme.dimColor : theme.accentColor,
                identifier: "quill.picker.mode",
                style: .plain
            )
            .fixedSize(horizontal: true, vertical: true)
            Text("\(selected)/\(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color(theme.dimColor))
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 14)
    }

    private func results(_ opened: PickerSession) -> some View {
        let picker = opened.picker
        let theme = model.theme
        let style: PickerHighlight.Style = opened.kind == .grep ? .literal : .fuzzy
        let rows = CGFloat(min(max(picker.items.count, 1), Self.visibleRows))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if picker.items.isEmpty {
                        Text(picker.query.isEmpty ? "Type to filter" : "No matches")
                            .font(.system(size: 13))
                            .foregroundStyle(Color(theme.dimColor))
                            .padding(.horizontal, Self.inset - 8)
                            .frame(height: Self.rowHeight)
                            .accessibilityIdentifier("quill.picker.empty")
                    } else {
                        ForEach(Array(picker.items.enumerated()), id: \.element.payload) { index, item in
                            row(item, index: index, picker: picker, kind: opened.kind, style: style, theme: theme)
                                .id(item.payload)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: picker.selectedIndex) { _, idx in
                guard picker.items.indices.contains(idx) else { return }
                proxy.scrollTo(picker.items[idx].payload)
            }
        }
        .frame(maxHeight: rows * Self.rowHeight + 16)
    }

    private func row(
        _ item: PickerItem,
        index: Int,
        picker: PickerEngine,
        kind: PickerKind,
        style: PickerHighlight.Style,
        theme: QuillTheme
    ) -> some View {
        let selected = index == picker.selectedIndex
        let commands = kind == .commands
        let titleColor = item.dimmed ? theme.dimColor : theme.textColor
        // Commands and file names are read, not aligned. Grep rows are source.
        let titleFont = kind == .grep ? theme.monoFont : NSFont.systemFont(ofSize: 13.5)
        let detailFont = NSFont.systemFont(ofSize: 12)
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            PickerLineField(
                text: item.title,
                attributed: pickerAttributed(
                    item.title,
                    query: picker.query,
                    style: style,
                    font: kind == .grep ? NSFontManager.shared.convert(titleFont, toSize: 12) : titleFont,
                    matched: titleColor,
                    unmatched: theme.dimColor
                ),
                font: titleFont,
                color: titleColor,
                identifier: "quill.picker.result",
                style: .rich
            )
            .frame(maxWidth: commands ? .infinity : nil, alignment: .leading)
            .layoutPriority(1)
            if commands {
                if !item.subtitle.isEmpty {
                    PickerLineField(
                        text: Self.shortcutLabel(item.subtitle),
                        font: detailFont,
                        color: theme.dimColor,
                        identifier: "quill.picker.shortcut",
                        style: .plain,
                        alignment: .right
                    )
                    .fixedSize(horizontal: true, vertical: true)
                }
            } else {
                if !item.subtitle.isEmpty, item.subtitle != item.title {
                    PickerLineField(
                        text: item.subtitle,
                        attributed: pickerAttributed(
                            item.subtitle,
                            query: picker.query,
                            style: style,
                            font: detailFont,
                            matched: theme.textColor,
                            unmatched: theme.dimColor
                        ),
                        font: detailFont,
                        color: theme.dimColor,
                        identifier: "quill.picker.snippet",
                        style: .rich
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Self.inset - 8)
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
        .background(
            selected ? Color(theme.accentColor).opacity(0.13) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    /// `⌘S :w :write` reads as `⌘S   :w`. The first ex name is enough to learn
    /// it, and `<leader>` is spelled the way it is pressed.
    static func shortcutLabel(_ bindings: String) -> String {
        var sawEx = false
        var parts: [String] = []
        for part in bindings.split(separator: " ") {
            if part.hasPrefix(":") {
                if sawEx { continue }
                sawEx = true
            }
            parts.append(
                part.replacingOccurrences(of: "<leader>", with: "leader ")
                    .replacingOccurrences(of: "<CR>", with: "↩")
            )
        }
        return parts.joined(separator: "   ")
    }

    private var queryPlaceholder: String {
        switch opened?.kind {
        case .files: "File name"
        case .grep: "Pattern"
        case .references: "Reference"
        case .codeAction: "Action"
        case .commands: "Command"
        case .comments: "Comment"
        case nil: "Search"
        }
    }

    private func caretX(query: String, cursor: Int, font: NSFont) -> CGFloat {
        let clamped = min(max(0, cursor), query.count)
        let end = query.index(query.startIndex, offsetBy: clamped)
        let before = String(query[..<end])
        if before.isEmpty { return 0 }
        return ceil((before as NSString).size(withAttributes: [.font: font]).width)
    }
}

@MainActor
private func pickerAttributed(
    _ string: String,
    query: String,
    style: PickerHighlight.Style,
    font: NSFont,
    matched: NSColor,
    unmatched: NSColor
) -> NSAttributedString {
    let ranges = PickerHighlight.ranges(query: query, candidate: string, style: style)
    let text = NSMutableAttributedString(string: string)
    let length = text.length
    guard length > 0 else { return text }
    let plain = query.isEmpty || ranges.isEmpty ? matched : unmatched
    text.setAttributes(
        [.font: font, .foregroundColor: plain],
        range: NSRange(location: 0, length: length)
    )
    guard !query.isEmpty, !ranges.isEmpty else { return text }
    let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    for range in ranges {
        guard let ns = utf16Range(range, in: string), NSMaxRange(ns) <= length else { continue }
        text.setAttributes(
            [.font: bold, .foregroundColor: matched],
            range: ns
        )
    }
    return text
}

private func utf16Range(_ range: Range<Int>, in string: String) -> NSRange? {
    guard range.lowerBound >= 0, range.upperBound <= string.count, range.lowerBound < range.upperBound else {
        return nil
    }
    let start = string.index(string.startIndex, offsetBy: range.lowerBound)
    let end = string.index(string.startIndex, offsetBy: range.upperBound)
    let location = string.utf16.distance(from: string.startIndex, to: start)
    let length = string.utf16.distance(from: start, to: end)
    return NSRange(location: location, length: length)
}

private struct PickerLineField: NSViewRepresentable {
    var text: String
    var attributed: NSAttributedString?
    var placeholder: String = ""
    var font: NSFont
    var color: NSColor
    var placeholderFont: NSFont?
    var placeholderColor: NSColor?
    var identifier: String
    var style: Style
    var alignment: NSTextAlignment = .left

    enum Style {
        case query
        case plain
        case rich
    }

    func makeNSView(context: Context) -> PickerReadOnlyField {
        let field = PickerReadOnlyField(string: "")
        switch style {
        case .query:
            field.cell = PickerFlushCell(textCell: "")
        case .rich:
            field.cell = PickerRichCell(textCell: "")
        case .plain:
            break
        }
        apply(field)
        return field
    }

    func updateNSView(_ field: PickerReadOnlyField, context: Context) {
        apply(field)
    }

    private func apply(_ field: NSTextField) {
        field.isEditable = false
        field.isSelectable = false
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.font = font
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.lineBreakMode = .byTruncatingTail
        (field.cell as? NSTextFieldCell)?.drawsBackground = false
        field.cell?.isBordered = false
        field.cell?.isBezeled = false
        field.setAccessibilityIdentifier(identifier)
        if style == .query {
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        } else {
            field.setContentHuggingPriority(.required, for: .horizontal)
        }
        if style == .rich, let attributed {
            field.attributedStringValue = attributed
        } else {
            field.stringValue = text
        }
        if placeholder.isEmpty {
            field.placeholderAttributedString = nil
            field.placeholderString = ""
        } else {
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [
                    .font: placeholderFont ?? font,
                    .foregroundColor: placeholderColor ?? color,
                ]
            )
        }
        field.invalidateIntrinsicContentSize()
    }
}

private final class PickerReadOnlyField: NSTextField {
    override var acceptsFirstResponder: Bool { false }
}

/// Query text starts at the field's leading edge so the caret can sit on the same x.
private final class PickerFlushCell: NSTextFieldCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect { rect }
    override func drawingRect(forBounds rect: NSRect) -> NSRect { rect }
}

/// Draws per-range fonts and colors. The default cell paints the whole line in `textColor`.
private final class PickerRichCell: NSTextFieldCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let rect = super.titleRect(forBounds: cellFrame)
        attributedStringValue.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
    }
}

private struct PickerCaret: NSViewRepresentable {
    var color: NSColor

    func makeNSView(context: Context) -> PickerCaretView {
        let view = PickerCaretView()
        view.color = color
        view.setAccessibilityIdentifier("quill.picker.caret")
        return view
    }

    func updateNSView(_ view: PickerCaretView, context: Context) {
        view.color = color
        view.setAccessibilityIdentifier("quill.picker.caret")
    }
}

private final class PickerCaretView: NSView {
    var color: NSColor = .labelColor {
        didSet {
            layer?.backgroundColor = color.cgColor
            needsDisplay = true
        }
    }

    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

/// Hidden view that receives key events while the picker is open.
struct PickerKeyCatcher: NSViewRepresentable {
    var model: AppModel

    func makeNSView(context: Context) -> PickerKeyView {
        let view = PickerKeyView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: PickerKeyView, context: Context) {
        nsView.model = model
        nsView.claimFirstResponder()
    }
}

final class PickerKeyView: NSView {
    var model: AppModel?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        claimFirstResponder()
    }

    func claimFirstResponder() {
        guard let window else { return }
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let model else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        if flags.contains(.control), let ch = event.charactersIgnoringModifiers?.lowercased().first {
            model.handlePicker(.ctrl(ch))
            return
        }
        switch event.keyCode {
        case 53: model.handlePicker(.escape)
        case 36, 76: model.handlePicker(.enter)
        case 51: model.handlePicker(.backspace)
        case 125: model.handlePicker(.down)
        case 126: model.handlePicker(.up)
        case 123: model.handlePicker(.left)
        case 124: model.handlePicker(.right)
        default:
            if let ch = event.characters?.first {
                model.handlePicker(.character(ch))
            }
        }
    }
}

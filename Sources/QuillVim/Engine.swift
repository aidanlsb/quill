/// A from-scratch vim engine: parse count, then operator, then motion or text object.
import QuillText
/// Motions and text objects return ranges; operators act on those ranges so they compose.
/// Every change is recorded as a replayable command for `.` and grouped undo.
public final class Engine {
    public private(set) var buffer: TextBuffer
    public var mode: Mode = .normal
    /// Where buffer lines break into screen lines. The host's text view, or no wrapping.
    public var layout: any ScreenLayout
    public var clipboard: any Clipboard
    public var shiftWidth: Int = 2
    /// Enter, `o`, and `O` keep the line's indentation and continue a markdown
    /// list or blockquote. Off for directory listings.
    public var continuesLines = true
    /// Lines Ctrl-d / Ctrl-u move when the user did not type a count.
    /// The host sets this to half the visible window. A count updates it, matching vim's `scroll`.
    public var scrollLineCount: Int = 10
    /// Leader key in normal mode. Space by default; configurable by the host.
    /// The keymap spells leader sequences as this character plus the rest.
    public var leaderKey: Character = " "
    /// Normal-mode sequences → registry command id. The host rebuilds this.
    public var keymap = Keymap()
    public private(set) var isModified: Bool = false
    public private(set) var statusMessage: String = ""
    public private(set) var commandLine: String = ""
    public private(set) var lastEdit: TextEdit?

    var unnamed = Register.empty
    var registers = RegisterStore()
    var visualAnchor: Int = 0
    /// Visual mode waiting for `f`, `/`, or `r` to finish. The selection stays up.
    private var suspendedVisual: Mode?
    /// `.` on fewer lines than the original change covers the ones there are.
    private var isRepeating = false
    private var jumpBack: [Int] = []
    private var jumpForward: [Int] = []

    var count: Int?
    var operatorKind: OperatorKind?
    var operatorCount: Int?
    var pendingG = false
    var pendingQuote = false
    var pendingRegister: RegisterName = .unnamed
    var pendingFind: FindKind?
    var pendingTextObjectInner: Bool?
    var pendingMarkSet = false
    var pendingMarkJump: Character?
    var mapPrefix = ""
    /// Exact command waiting on a longer mapping (`<leader>c` vs `<leader>cr`).
    var pendingAmbiguousCommand: String?
    /// True while the first character of a failed mapping is fed back to the parser.
    private var mapSuppressed = false

    var lastFind: (FindKind, Character)?
    var searchPattern: String = ""
    var searchForward: Bool = true
    var commandHistory: [String] = []
    var historyCursor: Int = 0

    private struct UndoEntry {
        var forward: [TextEdit]
        var inverse: [TextEdit]
        var cursorBefore: Int
        var cursorAfter: Int
        var stamp: Int
    }

    private var undoStack: [UndoEntry] = []
    private var redoStack: [UndoEntry] = []
    private var strokeEdits: [TextEdit] = []
    private var groupDepth = 0
    private var groupForward: [TextEdit] = []
    /// Start of the last line when a group began, if that line had content and no
    /// newline. Edits in the group carry it along; see `keepEmptiedLastLine`.
    private var groupBareLastLineStart: Int?
    private var groupInverse: [TextEdit] = []
    private var groupCursorBefore = 0
    private var nextStamp = 1
    private var currentStamp = 0
    private var savedStamp = 0
    var lastRepeatable: Repeatable?

    var insertKind: InsertKind = .i
    var insertCount: Int = 1
    /// UTF-16 range of text typed since the last insert break. Arrow keys and
    /// mouse moves restart it, so `.` repeats only the text after the break.
    private struct InsertSpan {
        var start: Int
        var end: Int
    }
    private var insertSpan: InsertSpan?

    public init(
        text: String = "",
        cursor: Int = 0,
        clipboard: (any Clipboard)? = nil,
        layout: (any ScreenLayout)? = nil
    ) {
        self.buffer = TextBuffer(text: text, cursor: cursor)
        self.clipboard = clipboard ?? MemoryClipboard()
        self.layout = layout ?? LogicalLineLayout.shared
    }

    /// Buffer and screen lines for the current text and layout.
    public var screen: ScreenModel {
        ScreenModel(buffer: buffer, layout: layout)
    }

    public var text: String { buffer.text }
    public var cursor: Int { buffer.cursor }
    public var unnamedRegister: Register { unnamed }

    public var visualSelection: Range<Int>? {
        let shape = suspendedVisual ?? mode
        guard shape.isVisual else { return nil }
        let a = min(min(visualAnchor, buffer.cursor), buffer.count)
        let b = max(visualAnchor, buffer.cursor)
        if shape == .visualLine {
            let l1 = buffer.lineIndex(containing: a)
            let l2 = buffer.lineIndex(containing: b)
            return buffer.linesRange(from: l1, through: l2)
        }
        // On a line's break the selection takes the break, except the file's last one.
        let limit = buffer.isEmpty ? 0 : buffer.line(buffer.lastLine).contentEnd
        let end = b < limit ? buffer.graphemeSpan(containing: b).upperBound : limit
        return a..<max(a, end)
    }

    public func load(text: String, cursor: Int = 0) {
        buffer = TextBuffer(text: text, cursor: cursor)
        resetCurswant()
        mode = .normal
        isModified = false
        undoStack = []
        redoStack = []
        groupDepth = 0
        groupForward = []
        groupInverse = []
        groupBareLastLineStart = nil
        strokeEdits = []
        nextStamp = 1
        currentStamp = 0
        savedStamp = 0
        lastRepeatable = nil
        insertSpan = nil
        resetParser()
        statusMessage = ""
        commandLine = ""
    }

    /// Text of the buffer line containing the cursor, excluding the newline.
    public func lineTextUnderCursor() -> String {
        let line = buffer.lineIndex(containing: buffer.cursor)
        let range = buffer.lineContentRange(at: line)
        return buffer.substring(range)
    }

    /// Id of the last committed edit. A save captures this and passes it to
    /// `markSaved(stamp:)` so keystrokes during the write stay modified.
    public var changeStamp: Int { currentStamp }

    /// Records `stamp` as the bytes on disk. A newer `changeStamp` stays modified.
    public func markSaved(stamp: Int) {
        savedStamp = stamp
        isModified = currentStamp != savedStamp
    }

    public func markSaved() {
        markSaved(stamp: changeStamp)
    }

    /// Host-initiated edit (completion, snippet). Goes through the same funnel as keys.
    /// `insertAt` leaves insert mode open in the same undo group so typed text
    /// undoes with the replacement.
    @discardableResult
    public func applyHostEdit(replacing range: Range<Int>, with text: String, insertAt: Int? = nil) -> EngineResult {
        let text = LineIndex.normalizingNewlines(text)
        strokeEdits.removeAll(keepingCapacity: true)
        let before = buffer.cursor
        let nested = groupDepth > 0
        if !nested { beginTransaction() }
        replace(range, with: text)
        if let insertAt {
            if mode.isVisual {
                mode = .normal
            }
            buffer.cursor = min(max(0, insertAt), buffer.count)
            resetCurswant()
            lastRepeatable = .insert(kind: .i, text: "", count: 1)
            insertCount = 1
            enterInsertMode(.i)
            return finishStroke(EngineResult(didChangeText: true, beep: false, actions: []), cursorBefore: before)
        }
        let width = buffer.measure(text)
        buffer.cursor = buffer.clampedCursor(range.lowerBound + width, normalMode: mode != .insert)
        resetCurswant()
        if !nested { commitTransaction() }
        return finishStroke(EngineResult(didChangeText: true, beep: false, actions: []), cursorBefore: before)
    }

    public var hasPendingAmbiguousMap: Bool { pendingAmbiguousCommand != nil }

    /// Fire the shorter mapping after the host's map timeout, matching vim.
    @discardableResult
    public func flushPendingMap() -> EngineResult {
        strokeEdits.removeAll(keepingCapacity: true)
        let before = buffer.cursor
        guard let name = pendingAmbiguousCommand else {
            return finishStroke(.noop, cursorBefore: before)
        }
        pendingAmbiguousCommand = nil
        mapPrefix = ""
        statusMessage = ""
        resetParser()
        return finishStroke(
            EngineResult(didChangeText: false, beep: false, actions: [.command(name)]),
            cursorBefore: before
        )
    }

    public func rememberRepeatableCommand(_ id: String) {
        lastRepeatable = .command(id)
    }

    /// Several host edits (a code action, `workspace/applyEdit`) as one undo group.
    /// Ranges are against the original text. They are applied end-to-start.
    /// An empty list does not mark the buffer modified.
    @discardableResult
    public func applyHostEdits(_ edits: [TextEdit], cursor: Int? = nil) -> EngineResult {
        strokeEdits.removeAll(keepingCapacity: true)
        let before = buffer.cursor
        if edits.isEmpty {
            return finishStroke(.noop, cursorBefore: before)
        }
        let applyOrder = edits.map {
            TextEdit(range: $0.range, replacement: LineIndex.normalizingNewlines($0.replacement))
        }.sorted { lhs, rhs in
            if lhs.range.lowerBound != rhs.range.lowerBound {
                return lhs.range.lowerBound > rhs.range.lowerBound
            }
            return lhs.range.upperBound > rhs.range.upperBound
        }
        let nested = groupDepth > 0
        if !nested { beginTransaction() }
        for edit in applyOrder {
            replace(edit.range, with: edit.replacement)
        }
        if let cursor {
            buffer.cursor = buffer.clampedCursor(cursor, normalMode: mode != .insert)
            resetCurswant()
        } else if let earliest = applyOrder.last {
            let width = buffer.measure(earliest.replacement)
            buffer.cursor = buffer.clampedCursor(earliest.range.lowerBound + width, normalMode: mode != .insert)
            resetCurswant()
        }
        if !nested { commitTransaction() }
        return finishStroke(EngineResult(didChangeText: true, beep: false, actions: []), cursorBefore: before)
    }

    /// Install a directory-line identity at the start of `line`.
    public func setDirectoryAnchor(line: Int, id: UInt64, sourcePath: String, isDirectory: Bool) {
        guard line >= 0, line <= buffer.lastLine else { return }
        let offset = buffer.line(line).start
        buffer.addAnchor(Anchor(
            id: AnchorID(raw: id),
            offset: offset,
            gravity: .left,
            kind: .directoryEntry(sourcePath: sourcePath, isDirectory: isDirectory, transfer: .identity)
        ))
    }

    /// Drag-select in the text view. The anchor stays put; the caret follows the mouse.
    public func beginMouseSelection(anchor: Int, caret: Int) {
        visualAnchor = min(anchor, buffer.count)
        mode = .visual
        buffer.cursor = buffer.clampedCursor(max(anchor, caret), normalMode: true)
        resetCurswant()
    }

    @discardableResult
    public func moveCursor(to offset: Int) -> EngineResult {
        let before = buffer.cursor
        buffer.cursor = buffer.clampedCursor(offset, normalMode: mode != .insert)
        resetCurswant()
        if mode == .insert {
            breakInsert()
        }
        return EngineResult(
            didChangeText: false,
            beep: false,
            actions: [],
            cursorBefore: before,
            cursorAfter: buffer.cursor
        )
    }

    @discardableResult
    public func type(_ notation: String) -> EngineResult {
        var last = EngineResult.noop
        for event in KeyEvent.parse(notation) {
            last = handle(event)
        }
        return last
    }

    @discardableResult
    public func handle(_ event: KeyEvent) -> EngineResult {
        strokeEdits.removeAll(keepingCapacity: true)
        let before = buffer.cursor
        let result = dispatch(event)
        return finishStroke(result, cursorBefore: before)
    }

    private func finishStroke(_ result: EngineResult, cursorBefore: Int) -> EngineResult {
        var result = result
        result.edits = strokeEdits
        result.cursorBefore = cursorBefore
        result.cursorAfter = buffer.cursor
        lastEdit = strokeEdits.last
        return result
    }

    /// Control keys vim treats as another key everywhere.
    private func canonical(_ event: KeyEvent) -> KeyEvent {
        switch event.key {
        case .ctrl("["), .ctrl("c"): return KeyEvent(.escape)
        case .ctrl("m"), .ctrl("j"): return KeyEvent(.enter)
        case .ctrl("h"): return KeyEvent(.backspace)
        default: return event
        }
    }

    private func dispatch(_ event: KeyEvent) -> EngineResult {
        let event = canonical(event)
        switch mode {
        case .insert:
            return handleInsert(event)
        case .commandLine:
            return handleCommandLine(event)
        case .search:
            return handleSearchCollect(event)
        case .replaceChar:
            return handleReplaceChar(event)
        case .findChar:
            return handleFindChar(event)
        case .normal, .visual, .visualLine, .operatorPending:
            let result = handleNormalLike(event)
            // A command that failed takes its count, operator, and register with it.
            if result.beep, mode == .normal || mode == .operatorPending || mode.isVisual { resetParser() }
            return result
        }
    }

    // MARK: Parser

    private func resetParser() {
        count = nil
        operatorKind = nil
        operatorCount = nil
        pendingG = false
        pendingQuote = false
        pendingRegister = .unnamed
        pendingFind = nil
        pendingTextObjectInner = nil
        pendingMarkSet = false
        pendingMarkJump = nil
        mapPrefix = ""
        pendingAmbiguousCommand = nil
        suspendedVisual = nil
        if mode == .operatorPending {
            mode = .normal
        }
    }

    private func effectiveCount() -> Int {
        let a = operatorCount ?? 1
        let b = count ?? 1
        if operatorCount != nil || count != nil {
            return max(1, a * b)
        }
        return 1
    }

    private func handleNormalLike(_ event: KeyEvent) -> EngineResult {
        switch event.key {
        case .escape:
            let pendingMap = !mapPrefix.isEmpty
            resetParser()
            mode = .normal
            buffer.clampCursor(normalMode: true)
            if pendingMap { statusMessage = "" }
            return .noop
        case .enter:
            if mode == .normal, mapPrefix.isEmpty, parserIsIdle,
               case .command(let name) = keymap.lookup("<CR>") {
                resetParser()
                statusMessage = ""
                return EngineResult(didChangeText: false, beep: false, actions: [.command(name)])
            }
            if mode == .normal, !mapPrefix.isEmpty {
                let buffered = mapPrefix
                mapPrefix = ""
                statusMessage = ""
                let replayed = replayUnmapped(buffered)
                let motion = applyMotion(.lineDown, find: nil)
                return merge(replayed, motion)
            }
            return applyMotion(.lineDown, find: nil)
        case .backspace:
            return applyMotion(.leftAcrossLines, find: nil)
        case .left:
            return applyMotion(.left, find: nil)
        case .right:
            return applyMotion(.right, find: nil)
        case .up:
            return applyMotion(.up, find: nil)
        case .down:
            return applyMotion(.down, find: nil)
        case .tab, .delete:
            return .noop
        case .ctrl(let c):
            if c == "r" {
                return repeated(redo)
            }
            if c == "o" {
                return jumpList(older: true)
            }
            if c == "i" {
                return jumpList(older: false)
            }
            if c == "d" || c == "u" {
                if let explicit = count {
                    scrollLineCount = max(1, explicit)
                }
                count = max(1, scrollLineCount)
                return applyMotion(c == "d" ? .down : .up, find: nil)
            }
            return beepResult()
        case .character(let ch):
            return handleNormalCharacter(ch)
        case .text(let text):
            guard let ch = text.first else { return beepResult() }
            return handleNormalCharacter(ch)
        }
    }

    private func handleNormalCharacter(_ ch: Character) -> EngineResult {
        if pendingMarkSet {
            pendingMarkSet = false
            return setMark(ch)
        }
        if pendingMarkJump != nil {
            pendingMarkJump = nil
            return jumpToMark(ch)
        }
        if (mode == .normal || mode.isVisual), !mapSuppressed, parserIsIdle {
            let next = mapPrefix + String(ch)
            switch keymap.lookup(next) {
            case .command(let name):
                mapPrefix = ""
                pendingAmbiguousCommand = nil
                statusMessage = ""
                resetParser()
                return EngineResult(didChangeText: false, beep: false, actions: [.command(name)])
            case .ambiguous(let name):
                mapPrefix = next
                pendingAmbiguousCommand = name
                if next.first == leaderKey {
                    statusMessage = "<leader>" + String(next.dropFirst())
                }
                return .noop
            case .prefix:
                mapPrefix = next
                pendingAmbiguousCommand = nil
                if next.first == leaderKey {
                    statusMessage = "<leader>" + String(next.dropFirst())
                }
                return .noop
            case .none:
                if let pending = pendingAmbiguousCommand {
                    pendingAmbiguousCommand = nil
                    mapPrefix = ""
                    statusMessage = ""
                    resetParser()
                    return EngineResult(
                        didChangeText: false,
                        beep: false,
                        actions: [.command(pending)],
                        pendingKeys: String(ch)
                    )
                }
                if !mapPrefix.isEmpty {
                    let buffered = mapPrefix + String(ch)
                    mapPrefix = ""
                    statusMessage = ""
                    return replayUnmapped(buffered)
                }
            }
        }
        if pendingQuote {
            pendingQuote = false
            switch ch {
            case "+", "*":
                pendingRegister = .clipboard
            case "\"":
                pendingRegister = .unnamed
            case "_":
                pendingRegister = .blackHole
            case "-":
                pendingRegister = .smallDelete
            case ".":
                pendingRegister = .lastInsert
            case ":":
                pendingRegister = .lastCommand
            case "/":
                pendingRegister = .lastSearch
            case let digit where digit.isNumber:
                pendingRegister = .numbered(digit.wholeNumberValue ?? 0)
            case let letter where letter.isLetter:
                pendingRegister = .named(letter)
            default:
                return beepResult()
            }
            return .noop
        }

        if pendingG {
            pendingG = false
            if ch == "g" {
                let n = count ?? 1
                count = n
                return applyMotion(.fileStart, find: nil)
            }
            if ch == "j" {
                return applyMotion(.down, find: nil)
            }
            if ch == "k" {
                return applyMotion(.up, find: nil)
            }
            if ch == "0" {
                return applyMotion(.lineStart, find: nil)
            }
            if ch == "$" {
                return applyMotion(.lineEnd, find: nil)
            }
            if ch == "e" {
                return applyMotion(.wordEndBack, find: nil)
            }
            if ch == "E" {
                return applyMotion(.WORDEndBack, find: nil)
            }
            if ch == "_" {
                return applyMotion(.lastNonBlank, find: nil)
            }
            if ch == "J" {
                return joinLines(count: count, spaced: false)
            }
            if let op = OperatorKind(afterG: ch) {
                return handleOperatorKey(op)
            }
            resetParser()
            return beepResult()
        }

        if let inner = pendingTextObjectInner {
            pendingTextObjectInner = nil
            guard let object = TextObjectKind.parse(inner: inner, specifier: ch) else {
                resetParser()
                return beepResult()
            }
            return applyTextObject(object)
        }

        if ch.isNumber, let digit = ch.wholeNumberValue {
            if ch == "0" && count == nil {
                return applyMotion(.screenLineStart, find: nil)
            }
            count = (count ?? 0) * 10 + digit
            return .noop
        }

        if let inner = iaSpecifier(ch), operatorKind != nil || mode.isVisual {
            pendingTextObjectInner = inner
            return .noop
        }

        if let op = OperatorKind(character: ch) {
            return handleOperatorKey(op)
        }
        if let op = operatorKind, op.doubledKey == ch {
            return applyLinewiseOperator(op)
        }
        if mode.isVisual, let result = visualCommand(ch) {
            return result
        }

        switch ch {
        case "\"":
            pendingQuote = true
            return .noop
        case "m":
            if operatorKind == nil, !mode.isVisual {
                pendingMarkSet = true
                return .noop
            }
            return beepResult()
        case "'", "`":
            if operatorKind == nil, !mode.isVisual {
                pendingMarkJump = ch
                return .noop
            }
            return beepResult()
        case "g":
            pendingG = true
            return .noop
        case "v":
            return enterVisual(line: false)
        case "V":
            return enterVisual(line: true)
        case "h":
            return applyMotion(.left, find: nil)
        case "j":
            return applyMotion(.down, find: nil)
        case "k":
            return applyMotion(.up, find: nil)
        case "l":
            return applyMotion(.right, find: nil)
        case "w":
            return applyMotion(.word, find: nil)
        case "W":
            return applyMotion(.WORD, find: nil)
        case "e":
            return applyMotion(.wordEnd, find: nil)
        case "E":
            return applyMotion(.WORDEnd, find: nil)
        case "b":
            return applyMotion(.wordBack, find: nil)
        case "B":
            return applyMotion(.WORDBack, find: nil)
        case "^":
            return applyMotion(.firstNonBlank, find: nil)
        case "$":
            return applyMotion(.screenLineEnd, find: nil)
        case "+":
            return applyMotion(.lineDown, find: nil)
        case "-":
            return applyMotion(.lineUp, find: nil)
        case "_":
            return applyMotion(.currentLine, find: nil)
        case "%":
            return applyMotion(.matchPair, find: nil)
        case "{":
            return applyMotion(.paragraph(forward: false), find: nil)
        case "}":
            return applyMotion(.paragraph(forward: true), find: nil)
        case "(":
            return applyMotion(.sentence(forward: false), find: nil)
        case ")":
            return applyMotion(.sentence(forward: true), find: nil)
        case "G":
            if count == nil && operatorCount == nil {
                count = 0
            }
            return applyMotion(.gotoLine, find: nil)
        case "f":
            return beginFind(.findForward)
        case "t":
            return beginFind(.tillForward)
        case "F":
            return beginFind(.findBackward)
        case "T":
            return beginFind(.tillBackward)
        case ";":
            return repeatFind(opposite: false)
        case ",":
            return repeatFind(opposite: true)
        case "/", "?":
            return beginSearch(forward: ch == "/")
        case "n":
            return applyMotion(.search(forward: true), find: nil)
        case "N":
            return applyMotion(.search(forward: false), find: nil)
        case "x":
            return commandDeleteChars(count: effectiveCount(), enterInsert: false)
        case "s":
            return commandDeleteChars(count: effectiveCount(), enterInsert: true)
        case "X":
            return applyNamedCommand(motion: .left, op: .delete)
        case "S":
            return applyNamedCommand(linewise: true, op: .change)
        case "r":
            mode = .replaceChar
            return .noop
        case "~":
            return toggleCase(count: effectiveCount())
        case "J":
            return joinLines(count: count, spaced: true)
        case "u":
            return repeated(undo)
        case "p":
            return put(after: true, count: effectiveCount())
        case "P":
            return put(after: false, count: effectiveCount())
        case ".":
            return repeatLast()
        case "i":
            return beginInsert(.i)
        case "a":
            return beginInsert(.a)
        case "I":
            return beginInsert(.I)
        case "A":
            return beginInsert(.A)
        case "o":
            return beginInsert(.o)
        case "O":
            return beginInsert(.O)
        case "D":
            return applyNamedCommand(motion: .screenLineEnd, op: .delete)
        case "C":
            return applyNamedCommand(motion: .screenLineEnd, op: .change)
        case "Y":
            return applyNamedCommand(linewise: true, op: .yank)
        case ":":
            if mode.isVisual { return beepResult() }
            mode = .commandLine
            commandLine = ":"
            historyCursor = commandHistory.count
            return .noop
        case " ":
            return applyMotion(.rightAcrossLines, find: nil)
        default:
            return beepResult()
        }
    }

    /// Keys that mean something else over a selection. Nil falls through to the
    /// normal-mode meaning (motions).
    private func visualCommand(_ ch: Character) -> EngineResult? {
        switch ch {
        case "x":
            return applyOperatorToVisual(.delete)
        case "s":
            return applyOperatorToVisual(.change)
        case "X", "D":
            mode = .visualLine
            return applyOperatorToVisual(.delete)
        case "S", "C", "R":
            mode = .visualLine
            return applyOperatorToVisual(.change)
        case "Y":
            mode = .visualLine
            return applyOperatorToVisual(.yank)
        case "u":
            return applyOperatorToVisual(.lowercase)
        case "U":
            return applyOperatorToVisual(.uppercase)
        case "~":
            return applyOperatorToVisual(.toggleCase)
        case "J":
            return joinLines(count: nil, spaced: true)
        case "p", "P":
            return putOverSelection(keepsRegister: ch == "P")
        case "r":
            suspendedVisual = mode
            mode = .replaceChar
            return .noop
        case "o", "O":
            let anchor = visualAnchor
            visualAnchor = buffer.cursor
            buffer.cursor = clampedVisual(anchor)
            resetCurswant()
            resetParser()
            return .noop
        case ".":
            return beepResult()
        default:
            return nil
        }
    }

    /// A selection's caret may stand on a line's break, but not past the last line.
    private func clampedVisual(_ offset: Int) -> Int {
        guard !buffer.isEmpty else { return 0 }
        let limit = buffer.line(buffer.lastLine).contentEnd
        return buffer.clampedCursor(min(offset, limit), normalMode: false)
    }

    /// Feeds a failed mapping back through the parser. The first character skips
    /// the keymap so a prefix such as `g` cannot match itself again.
    private func replayUnmapped(_ text: String) -> EngineResult {
        var combined = EngineResult.noop
        var suppress = true
        for ch in text {
            mapSuppressed = suppress
            let result = handleNormalCharacter(ch)
            mapSuppressed = false
            suppress = false
            combined = merge(combined, result)
        }
        return combined
    }

    private func merge(_ a: EngineResult, _ b: EngineResult) -> EngineResult {
        EngineResult(
            didChangeText: a.didChangeText || b.didChangeText,
            beep: a.beep || b.beep,
            actions: a.actions + b.actions,
            pendingKeys: a.pendingKeys + b.pendingKeys
        )
    }

    private func iaSpecifier(_ ch: Character) -> Bool? {
        if ch == "i" { return true }
        if ch == "a" { return false }
        return nil
    }

    private func handleOperatorKey(_ op: OperatorKind) -> EngineResult {
        if mode.isVisual {
            return applyOperatorToVisual(op)
        }
        if let pending = operatorKind, pending == op {
            return applyLinewiseOperator(op)
        }
        if operatorKind != nil {
            resetParser()
            return beepResult()
        }
        operatorKind = op
        operatorCount = count
        count = nil
        mode = .operatorPending
        return .noop
    }

    private func beginFind(_ kind: FindKind) -> EngineResult {
        pendingFind = kind
        suspendedVisual = mode.isVisual ? mode : nil
        mode = .findChar
        return .noop
    }

    private func handleFindChar(_ event: KeyEvent) -> EngineResult {
        let restore = suspendedVisual ?? (operatorKind != nil ? Mode.operatorPending : Mode.normal)
        suspendedVisual = nil
        let character: Character?
        switch event.key {
        case .character(let ch): character = ch
        case .text(let text): character = text.first
        default: character = nil
        }
        guard let ch = character, event.key != .escape else {
            mode = restore
            pendingFind = nil
            if event.key == .escape { resetParser() }
            return event.key == .escape ? .noop : beepResult()
        }
        guard let kind = pendingFind else {
            mode = restore
            return beepResult()
        }
        pendingFind = nil
        lastFind = (kind, ch)
        mode = restore
        return applyMotion(.find(kind), find: (kind, ch))
    }

    private func repeatFind(opposite: Bool) -> EngineResult {
        guard var find = lastFind else { return beepResult() }
        if opposite { find.0 = find.0.reversed }
        return applyMotion(.findRepeat(find.0), find: find)
    }

    private func beginSearch(forward: Bool) -> EngineResult {
        searchForward = forward
        suspendedVisual = mode.isVisual ? mode : nil
        mode = .search
        commandLine = forward ? "/" : "?"
        return .noop
    }

    private func enterVisual(line: Bool) -> EngineResult {
        let wanted: Mode = line ? .visualLine : .visual
        if mode.isVisual {
            // The same key leaves; the other one changes the shape.
            mode = mode == wanted ? .normal : wanted
            buffer.cursor = mode == .normal ? buffer.clampedCursor(buffer.cursor, normalMode: true) : buffer.cursor
            resetParser()
            return .noop
        }
        let extra = effectiveCount() - 1
        visualAnchor = buffer.cursor
        mode = wanted
        resetParser()
        if extra > 0 {
            count = extra
            return applyMotion(line ? .down : .right, find: nil)
        }
        return .noop
    }

    // MARK: Motions

    private func applyMotion(_ kind: MotionKind, find: (FindKind, Character)?) -> EngineResult {
        var motionCount = operatorKind != nil ? effectiveCount() : (count ?? 1)
        if kind == .gotoLine, let c = count, c == 0 {
            motionCount = 0
        }
        if kind == .matchPair, count == nil, operatorCount == nil {
            motionCount = 0
        }
        if operatorKind == nil, kind == .down || kind == .up {
            settleCurswant()
        }
        let resolved = MotionResolver.resolve(
            kind,
            count: motionCount,
            buffer: buffer,
            layout: layout,
            find: find,
            searchPattern: searchPattern,
            searchForward: searchForward,
            operatorKind: operatorKind,
            visual: mode.isVisual
        )
        return finishMotion(resolved, kind: kind, find: find, motionCount: motionCount)
    }

    private func finishMotion(
        _ resolved: ResolvedMotion,
        kind: MotionKind,
        find: (FindKind, Character)?,
        motionCount: Int
    ) -> EngineResult {
        if let op = operatorKind {
            if resolved.failed {
                resetParser()
                buffer.cursor = buffer.clampedCursor(resolved.position, normalMode: true)
                return beepResult()
            }
            let spec = find.map { FindSpec(kind: $0.0, target: $0.1) }
            return applyOperator(op, motion: resolved, target: .motion(kind, count: motionCount, find: spec))
        }
        if resolved.failed {
            resetParser()
            if resolved.position != buffer.cursor {
                buffer.cursor = mode.isVisual ? clampedVisual(resolved.position) : buffer.clampedCursor(resolved.position, normalMode: true)
                resetCurswant()
            }
            return beepResult()
        }
        if mode.isVisual {
            buffer.cursor = clampedVisual(resolved.position)
            updateCurswant(after: kind)
            resetParser()
            return .noop
        }
        switch kind {
        case .gotoLine, .fileStart, .search, .paragraph, .sentence, .matchPair:
            recordJump(from: buffer.cursor)
        default:
            break
        }
        buffer.cursor = buffer.clampedCursor(resolved.position, normalMode: true)
        updateCurswant(after: kind)
        resetParser()
        return .noop
    }

    private func updateCurswant(after kind: MotionKind) {
        switch kind {
        case .up, .down:
            break
        case .screenLineEnd:
            buffer.curswant = .end
        default:
            resetCurswant()
        }
    }

    /// Horizontal motions and edits. The next `j` / `k` reads the column from the caret,
    /// after the host has laid out the edit, so wrapping is current.
    private func resetCurswant() {
        buffer.curswant = .fresh
    }

    /// First `j` / `k` after a reset: pin the caret's display column on its screen line.
    private func settleCurswant() {
        if buffer.curswant == .fresh {
            buffer.curswant = .column(screen.displayColumn(of: buffer.cursor))
        }
    }

    private func applyTextObject(_ object: TextObjectKind) -> EngineResult {
        if mode.isVisual { return selectTextObject(object) }
        guard let op = operatorKind,
              let span = TextObjectResolver.resolve(object, count: effectiveCount(), buffer: buffer),
              let (range, style) = OperatorRange.compute(
                  from: span.start, motion: span.motion, buffer: buffer, deleting: op == .delete
              )
        else {
            resetParser()
            return beepResult()
        }
        return applyOperator(op, range: range, style: style, target: .textObject(object), caret: span.start)
    }

    /// `viw` selects the object. On a selection already longer than one character
    /// that runs forward, `aw`, `is`, and `ap` extend it by the next one.
    private func selectTextObject(_ object: TextObjectKind) -> EngineResult {
        var probe = buffer
        let extends = object.extendsSelection && buffer.cursor > visualAnchor
        if extends {
            var next = TextStepper(buffer, at: buffer.cursor)
            next.forwardSkippingLineEnd()
            probe.cursor = next.position
        }
        guard probe.cursor > buffer.cursor || !extends,
              let span = TextObjectResolver.resolve(object, count: effectiveCount(), buffer: probe),
              span.linewise || span.inclusive || span.end > span.start
        else {
            resetParser()
            return beepResult()
        }
        if !extends { visualAnchor = span.start }
        buffer.cursor = clampedVisual(span.inclusive || span.linewise ? span.end : buffer.graphemeStart(before: span.end))
        if span.linewise { mode = .visualLine }
        resetCurswant()
        resetParser()
        return .noop
    }

    private func applyLinewiseOperator(_ op: OperatorKind) -> EngineResult {
        let n = effectiveCount()
        let line = buffer.lineIndex(containing: buffer.cursor)
        // A count runs over what is left, but on the last line there is nothing to count.
        if n > 1, line >= buffer.lastLine, !isRepeating {
            resetParser()
            return beepResult()
        }
        let end = min(buffer.lastLine, line + n - 1)
        let range = buffer.linesRange(from: line, through: end)
        return applyOperator(op, range: range, style: .linewise, target: .line(n), caret: op == .yank ? buffer.cursor : min(buffer.cursor, buffer.firstNonBlankCaret(onLine: end)))
    }

    private func applyNamedCommand(motion: MotionKind? = nil, linewise: Bool = false, op: OperatorKind) -> EngineResult {
        operatorKind = op
        operatorCount = count
        count = nil
        if linewise {
            return applyLinewiseOperator(op)
        }
        if let motion {
            return applyMotion(motion, find: nil)
        }
        resetParser()
        return beepResult()
    }

    private func applyOperatorToVisual(_ op: OperatorKind) -> EngineResult {
        guard let range = visualSelection else { return beepResult() }
        let style: RangeStyle = mode == .visualLine ? .linewise : .characterwise
        let target: RepeatTarget
        // `>` and `<` shift whole lines from any visual mode, so `.` repeats them by line.
        if style == .linewise || op == .indent || op == .unindent {
            let l1 = buffer.lineIndex(containing: range.lowerBound)
            let l2 = buffer.lineIndex(containing: max(range.lowerBound, range.upperBound - 1))
            target = .visualLines(abs(l2 - l1) + 1)
        } else {
            // The replay counts characters, not UTF-16 units.
            target = .characterCount(max(1, buffer.graphemes(in: range).count))
        }
        return applyOperator(op, range: range, style: style, target: target, caret: range.lowerBound)
    }

    private func applyOperator(
        _ op: OperatorKind,
        motion: ResolvedMotion,
        target: RepeatTarget
    ) -> EngineResult {
        guard let (range, style) = OperatorRange.compute(from: buffer.cursor, motion: motion, buffer: buffer, deleting: op == .delete) else {
            resetParser()
            return beepResult()
        }
        return applyOperator(op, range: range, style: style, target: target, caret: min(buffer.cursor, motion.position))
    }

    private func applyOperator(
        _ op: OperatorKind,
        range: Range<Int>,
        style: RangeStyle,
        target: RepeatTarget,
        caret: Int
    ) -> EngineResult {
        let n = effectiveCount()
        switch op {
        case .yank:
            if !range.isEmpty || style == .linewise { yank(range, style: style) }
            buffer.cursor = buffer.clampedCursor(caret, normalMode: true)
            resetCurswant()
            resetParser()
            mode = .normal
            return .noop
        case .lowercase, .uppercase, .toggleCase:
            beginTransaction()
            changeCase(in: range, op)
            buffer.cursor = buffer.clampedCursor(caret, normalMode: true)
            resetCurswant()
            commitTransaction()
            lastRepeatable = .operate(op, count: n, target: target, inserted: nil)
            mode = .normal
            resetParser()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        case .delete, .change:
            if range.isEmpty, op == .delete, style == .characterwise {
                mode = .normal
                buffer.cursor = buffer.clampedCursor(caret, normalMode: true)
                resetParser()
                return .noop
            }
            beginTransaction()
            if !range.isEmpty || style == .linewise { yank(range, style: style, deleting: true) }
            if style == .linewise {
                buffer.removeAnchors(in: range)
            }
            if style == .linewise, op == .change {
                // `cc` empties the lines but keeps one to type on.
                let keepsNewline = range.upperBound > range.lowerBound && buffer.character(at: range.upperBound - 1) == "\n"
                // The indentation stays too, as it does for Enter and `o`.
                let first = buffer.lineIndex(containing: range.lowerBound)
                let from = continuesLines ? buffer.firstNonBlank(onLine: first) : range.lowerBound
                replace(from..<(range.upperBound - (keepsNewline ? 1 : 0)), with: "")
                buffer.cursor = from
            } else if style == .linewise {
                let removed = buffer.linewiseDeletion(range)
                replace(removed, with: "")
                let landing = buffer.clampedCursor(removed.lowerBound, normalMode: true)
                buffer.cursor = buffer.firstNonBlankCaret(onLine: buffer.lineIndex(containing: landing))
            } else {
                replace(range, with: "")
                buffer.cursor = buffer.clampedCursor(range.lowerBound, normalMode: op == .delete)
            }
            resetCurswant()
            if op == .change {
                lastRepeatable = .operate(.change, count: n, target: target, inserted: nil)
                insertCount = 1
                enterInsertMode(.change)
                return EngineResult(didChangeText: true, beep: false, actions: [])
            }
            commitTransaction()
            lastRepeatable = .operate(.delete, count: n, target: target, inserted: nil)
            mode = .normal
            resetParser()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        case .indent, .unindent:
            beginTransaction()
            indent(range: range, direction: op == .indent ? 1 : -1)
            commitTransaction()
            lastRepeatable = .operate(op, count: n, target: target, inserted: nil)
            mode = .normal
            resetParser()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        }
    }

    private func yank(_ range: Range<Int>, style: RangeStyle, deleting: Bool = false) {
        var text = buffer.substring(range)
        if style == .linewise, !text.hasSuffix("\n") {
            text += "\n"
        }
        let transfer: DirectoryTransfer = deleting ? .move : .copy
        let anchors = buffer.anchors(in: range).map { anchor -> Anchor in
            var copy = anchor
            copy.offset -= range.lowerBound
            if case .directoryEntry(let path, let isDir, _) = copy.kind {
                copy.kind = .directoryEntry(sourcePath: path, isDirectory: isDir, transfer: transfer)
            }
            return copy
        }
        let register = Register(text: text, style: style, anchors: anchors)
        storeYank(register)
    }

    private func storeYank(_ register: Register) {
        switch pendingRegister {
        case .clipboard:
            clipboard.text = register.text
            unnamed = register
            registers.unnamed = register
        case .blackHole:
            break
        case .named, .numbered, .smallDelete, .lastInsert, .lastSearch, .lastCommand:
            registers.write(register, to: pendingRegister)
            unnamed = registers.unnamed
        case .unnamed:
            unnamed = register
            registers.unnamed = register
            if register.style == .linewise || register.text.contains("\n") {
                registers.shiftNumbered(register)
                unnamed = registers.unnamed
            } else {
                registers.smallDelete = register
            }
        }
    }

    private func recordJump(from offset: Int) {
        if jumpBack.last != offset {
            jumpBack.append(offset)
        }
        if jumpBack.count > 100 { jumpBack.removeFirst() }
        jumpForward.removeAll()
    }

    private func jumpList(older: Bool) -> EngineResult {
        if older {
            guard let pos = jumpBack.popLast() else { return beepResult() }
            jumpForward.append(buffer.cursor)
            buffer.cursor = buffer.clampedCursor(pos, normalMode: mode != .insert)
        } else {
            guard let pos = jumpForward.popLast() else { return beepResult() }
            jumpBack.append(buffer.cursor)
            buffer.cursor = buffer.clampedCursor(pos, normalMode: mode != .insert)
        }
        resetCurswant()
        return .noop
    }

    // MARK: Insert

    private func beginInsert(_ kind: InsertKind) -> EngineResult {
        if mode.isVisual {
            resetParser()
            return beepResult()
        }
        insertCount = effectiveCount()
        prepareInsertPosition(kind)
        resetCurswant()
        lastRepeatable = .insert(kind: kind, text: "", count: insertCount)
        enterInsertMode(kind)
        resetParser()
        return EngineResult(didChangeText: kind == .o || kind == .O, beep: false, actions: [])
    }

    private func prepareInsertPosition(_ kind: InsertKind) {
        switch kind {
        case .i, .change, .s:
            break
        case .a:
            if !buffer.isEmpty {
                let line = buffer.lineIndex(containing: buffer.cursor)
                if buffer.cursor < buffer.lineEnd(at: line) {
                    buffer.cursor = buffer.graphemeSpan(containing: buffer.cursor).upperBound
                }
            }
        case .I:
            let line = buffer.lineIndex(containing: buffer.cursor)
            let content = buffer.line(line).content
            let first = buffer.firstNonBlankCaret(onLine: line)
            // On a line of only blanks, type after them.
            let onBlank = first < content.upperBound && (buffer.character(at: first) == " " || buffer.character(at: first) == "\t")
            buffer.cursor = onBlank ? content.upperBound : first
        case .A:
            let line = buffer.lineIndex(containing: buffer.cursor)
            buffer.cursor = buffer.lineEnd(at: line)
        case .o:
            beginTransaction()
            let line = buffer.lineIndex(containing: buffer.cursor)
            if let prefix = continuation(onLine: line)?.below, !prefix.isEmpty {
                // Break at the end of this line's content so the prefix starts the new line.
                let insertAt = buffer.line(line).contentEnd
                replace(insertAt..<insertAt, with: "\n" + prefix)
                buffer.cursor = buffer.line(line + 1).start + buffer.measure(prefix)
            } else {
                let insertAt = buffer.lineFullRange(at: line).upperBound
                replace(insertAt..<insertAt, with: "\n")
                buffer.cursor = buffer.line(line + 1).start
            }
        case .O:
            beginTransaction()
            let line = buffer.lineIndex(containing: buffer.cursor)
            let prefix = continuation(onLine: line)?.above ?? ""
            let insertAt = buffer.bufferLine(containing: buffer.cursor).start
            // An empty file has one empty line, and it stays below the new one.
            replace(insertAt..<insertAt, with: prefix + (buffer.isEmpty ? "\n\n" : "\n"))
            buffer.cursor = insertAt + buffer.measure(prefix)
        }
    }

    private func enterInsertMode(_ kind: InsertKind) {
        insertKind = kind
        if groupDepth == 0 {
            beginTransaction()
        }
        insertSpan = InsertSpan(start: buffer.cursor, end: buffer.cursor)
        mode = .insert
        count = nil
        operatorKind = nil
        operatorCount = nil
        pendingG = false
        pendingQuote = false
        pendingFind = nil
        pendingTextObjectInner = nil
    }

    private func handleInsert(_ event: KeyEvent) -> EngineResult {
        switch event.key {
        case .escape:
            return finishInsert()
        case .enter:
            return insertLineBreak()
        case .backspace:
            if buffer.cursor == 0 { return beepResult() }
            let start = buffer.graphemeStart(before: buffer.cursor)
            replace(start..<buffer.cursor, with: "")
            buffer.cursor = start
            resetCurswant()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        case .delete:
            if buffer.cursor >= buffer.count { return beepResult() }
            let end = buffer.graphemeSpan(containing: buffer.cursor).upperBound
            replace(buffer.cursor..<end, with: "")
            resetCurswant()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        case .tab:
            let tab = String(repeating: " ", count: max(1, shiftWidth))
            replace(buffer.cursor..<buffer.cursor, with: tab)
            buffer.cursor += buffer.measure(tab)
            resetCurswant()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        case .left:
            // Arrows stay on the buffer line, like vim's default `whichwrap`.
            if buffer.cursor > buffer.bufferLine(containing: buffer.cursor).start {
                buffer.cursor = buffer.graphemeStart(before: buffer.cursor)
            }
            resetCurswant()
            breakInsert()
            return .noop
        case .right:
            if buffer.cursor < buffer.bufferLine(containing: buffer.cursor).contentEnd {
                buffer.cursor = buffer.graphemeSpan(containing: buffer.cursor).upperBound
            }
            resetCurswant()
            breakInsert()
            return .noop
        case .up, .down:
            settleCurswant()
            let resolved = MotionResolver.resolve(
                event.key == .up ? .up : .down,
                count: 1,
                buffer: buffer,
                layout: layout,
                insert: true
            )
            if !resolved.failed {
                buffer.cursor = resolved.position
            }
            breakInsert()
            return .noop
        case .character(let ch):
            return insertText(String(ch))
        case .text(let text):
            return insertText(text)
        case .ctrl(let c):
            if c == "w" || c == "u" { return deleteBackward(wholeLine: c == "u") }
            return beepResult()
        }
    }

    /// Ctrl-w and Ctrl-u in insert mode. At the start of a line both join it to the
    /// one above; otherwise neither leaves the line.
    private func deleteBackward(wholeLine: Bool) -> EngineResult {
        if buffer.cursor == 0 { return beepResult() }
        let lineStart = buffer.bufferLine(containing: buffer.cursor).start
        var start = buffer.graphemeStart(before: buffer.cursor)
        if buffer.cursor > lineStart {
            if wholeLine {
                let indent = buffer.firstNonBlank(onLine: buffer.lineIndex(containing: buffer.cursor))
                start = indent < buffer.cursor ? indent : lineStart
            } else {
                while start > lineStart, buffer.charClass(at: start) == .whitespace { start = buffer.graphemeStart(before: start) }
                let word = buffer.charClass(at: start)
                while start > lineStart, buffer.charClass(at: buffer.graphemeStart(before: start)) == word {
                    start = buffer.graphemeStart(before: start)
                }
            }
        }
        replace(start..<buffer.cursor, with: "")
        buffer.cursor = start
        resetCurswant()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    /// Enter in insert mode. After the marker of a list item or quote, the new
    /// line starts with the next marker; on an item that is only a marker, Enter
    /// clears it and ends the list. Elsewhere the new line keeps the indentation.
    private func insertLineBreak() -> EngineResult {
        var text = "\n"
        if continuesLines {
            let line = buffer.bufferLine(containing: buffer.cursor)
            let continuation = LineContinuation.parse(buffer.substring(line.content))
            let column = buffer.cursor - line.start
            if column >= continuation.prefixLength {
                if continuation.isEmptyItem {
                    replace(line.start..<line.contentEnd, with: "")
                    buffer.cursor = line.start
                    resetCurswant()
                    return EngineResult(didChangeText: true, beep: false, actions: [])
                }
                text += continuation.below
            }
        }
        replace(buffer.cursor..<buffer.cursor, with: text)
        buffer.cursor += buffer.measure(text)
        resetCurswant()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func continuation(onLine line: Int) -> LineContinuation? {
        guard continuesLines else { return nil }
        return LineContinuation.parse(buffer.substring(buffer.line(line).content))
    }

    private func insertText(_ text: String) -> EngineResult {
        let text = LineIndex.normalizingNewlines(text)
        if text.isEmpty { return .noop }
        replace(buffer.cursor..<buffer.cursor, with: text)
        buffer.cursor += buffer.measure(text)
        resetCurswant()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func finishInsert() -> EngineResult {
        let inserted = insertedText()
        insertSpan = nil
        if insertCount > 1, insertKind == .o || insertKind == .O {
            // A count on `o` opens that many lines.
            for _ in 1..<insertCount {
                let line = buffer.lineIndex(containing: buffer.cursor)
                let text = "\n" + (continuation(onLine: line)?.below ?? "") + inserted
                let at = buffer.line(line).contentEnd
                replace(at..<at, with: text)
                buffer.cursor = at + buffer.measure(text)
            }
        } else if insertCount > 1, !inserted.isEmpty {
            let extra = String(repeating: inserted, count: insertCount - 1)
            replace(buffer.cursor..<buffer.cursor, with: extra)
            buffer.cursor += buffer.measure(extra)
        }
        switch lastRepeatable {
        case .insert(let kind, _, let count):
            lastRepeatable = .insert(kind: kind, text: inserted, count: count)
        case .operate(let op, let count, let target, _):
            lastRepeatable = .operate(op, count: count, target: target, inserted: inserted)
        default:
            lastRepeatable = .insert(kind: insertKind, text: inserted, count: insertCount)
        }
        mode = .normal
        operatorKind = nil
        operatorCount = nil
        count = nil
        if !groupForward.isEmpty, buffer.cursor == buffer.count, buffer.lines.endsWithNewline {
            // The edit left the caret on the empty text after a final newline, which
            // is not a line in normal mode. One more newline makes it one, so
            // `o<Esc>` and `A<CR><Esc>` keep the line they made.
            let at = buffer.count
            replace(at..<at, with: "\n")
            buffer.cursor = at
            groupBareLastLineStart = nil
        }
        if buffer.cursor > buffer.bufferLine(containing: buffer.cursor).start {
            buffer.cursor = buffer.graphemeStart(before: buffer.cursor)
        }
        buffer.clampCursor(normalMode: true)
        resetCurswant()
        commitTransaction()
        if !inserted.isEmpty {
            registers.lastInsert = Register(text: inserted, style: .characterwise)
        }
        return EngineResult(didChangeText: inserted.count > 0, beep: false, actions: [])
    }

    /// Text inside the insert span. O(span), not O(document).
    private func insertedText() -> String {
        guard let span = insertSpan else { return "" }
        let start = min(max(0, span.start), buffer.count)
        let end = min(max(start, span.end), buffer.count)
        return buffer.substring(start..<end)
    }

    /// An arrow key or a mouse move ends the current insert for `.`.
    private func breakInsert() {
        guard insertSpan != nil else { return }
        insertSpan = InsertSpan(start: buffer.cursor, end: buffer.cursor)
    }

    /// Keep the span aligned with an insert-mode edit. Typing at the end extends
    /// it, a change inside it shrinks or grows it, and a change outside restarts
    /// it on the replacement.
    private func noteInsert(replacing range: Range<Int>, with new: String) {
        guard var span = insertSpan else { return }
        let width = buffer.measure(new)
        if range.isEmpty, range.lowerBound == span.end {
            span.end += width
            insertSpan = span
            return
        }
        if range.lowerBound >= span.start, range.upperBound <= span.end {
            span.end += width - range.count
            if span.end < span.start { span.end = span.start }
            insertSpan = span
            return
        }
        insertSpan = InsertSpan(start: range.lowerBound, end: range.lowerBound + width)
    }

    // MARK: Commands

    private func commandDeleteChars(count: Int, enterInsert: Bool) -> EngineResult {
        if buffer.isEmpty {
            if enterInsert {
                lastRepeatable = .insert(kind: .s, text: "", count: 1)
                enterInsertMode(.s)
                return .noop
            }
            return beepResult()
        }
        beginTransaction()
        let line = buffer.lineIndex(containing: buffer.cursor)
        let endLimit = buffer.lineEnd(at: line)
        let end = buffer.endOfGraphemes(from: buffer.cursor, count: count, limit: endLimit)
        let range = buffer.cursor..<max(buffer.cursor, end)
        if range.isEmpty {
            abortTransaction()
            if enterInsert {
                lastRepeatable = .operate(.change, count: count, target: .characterCount(count), inserted: nil)
                insertCount = 1
                enterInsertMode(.s)
                return .noop
            }
            resetParser()
            return beepResult()
        }
        yank(range, style: .characterwise, deleting: true)
        replace(range, with: "")
        buffer.cursor = buffer.clampedCursor(range.lowerBound, normalMode: !enterInsert)
        resetCurswant()
        if enterInsert {
            lastRepeatable = .operate(.change, count: count, target: .characterCount(count), inserted: nil)
            insertCount = 1
            enterInsertMode(.s)
        } else {
            commitTransaction()
            lastRepeatable = .operate(.delete, count: count, target: .characterCount(count), inserted: nil)
        }
        resetParser()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func handleReplaceChar(_ event: KeyEvent) -> EngineResult {
        let selection = suspendedVisual == nil ? nil : visualSelection
        mode = suspendedVisual ?? .normal
        suspendedVisual = nil
        let replacementChar: Character?
        switch event.key {
        case .character(let ch): replacementChar = ch
        case .text(let text): replacementChar = text.first
        case .enter: replacementChar = "\n"
        default: replacementChar = nil
        }
        guard let ch = replacementChar else {
            mode = .normal
            buffer.clampCursor(normalMode: true)
            resetParser()
            return event.key == .escape ? .noop : beepResult()
        }
        mode = .normal
        if let selection {
            // Every character selected becomes `ch`; line breaks stay.
            beginTransaction()
            let graphemes = buffer.graphemes(in: selection)
            replace(selection, with: graphemes.map { $0.character == "\n" ? "\n" : String(ch) }.joined())
            buffer.cursor = buffer.clampedCursor(selection.lowerBound, normalMode: true)
            resetCurswant()
            commitTransaction()
            lastRepeatable = .replace(count: max(1, graphemes.count), ch)
            resetParser()
            return EngineResult(didChangeText: true, beep: false, actions: [])
        }
        let n = effectiveCount()
        let start = buffer.cursor
        let limit = buffer.isEmpty ? 0 : buffer.bufferLine(containing: start).contentEnd
        let end = buffer.endOfGraphemes(from: start, count: n, limit: limit)
        // Like vim, a count past the end of the line replaces nothing.
        guard start < end, buffer.graphemes(in: start..<end).count == n else {
            resetParser()
            return beepResult()
        }
        beginTransaction()
        if ch == "\n" {
            // Emptying the last line still leaves a line, which needs its own newline.
            replace(start..<end, with: end == buffer.count ? "\n\n" : "\n")
            buffer.cursor = buffer.clampedCursor(start + 1, normalMode: true)
        } else {
            replace(start..<end, with: String(repeating: String(ch), count: n))
            buffer.cursor = buffer.clampedCursor(start + (n - 1) * String(ch).utf16.count, normalMode: true)
        }
        resetCurswant()
        lastRepeatable = .replace(count: n, ch)
        resetParser()
        commitTransaction()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func toggleCase(count n: Int) -> EngineResult {
        if buffer.isEmpty { return beepResult() }
        beginTransaction()
        let endLimit = buffer.bufferLine(containing: buffer.cursor).contentEnd
        var end = buffer.cursor
        for _ in 0..<n where end < endLimit {
            end = buffer.graphemeSpan(containing: end).upperBound
        }
        changeCase(in: buffer.cursor..<end, .toggleCase)
        buffer.cursor = buffer.clampedCursor(end, normalMode: true)
        resetCurswant()
        lastRepeatable = .toggleCase(count: n)
        resetParser()
        commitTransaction()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func changeCase(in range: Range<Int>, _ op: OperatorKind) {
        guard !range.isEmpty else { return }
        var out = ""
        out.reserveCapacity(range.count)
        for (_, ch) in buffer.graphemes(in: range.clamped(to: 0..<buffer.count)) {
            switch op {
            case .lowercase: out += ch.lowercased()
            case .uppercase: out += ch.uppercased()
            default: out += ch.isUppercase ? ch.lowercased() : ch.uppercased()
            }
        }
        replace(range, with: out)
    }

    /// `J` and `gJ`, on a count of lines or on the selected ones. `J` puts one space
    /// at each break unless the line already ends in one or the next starts with `)`.
    private func joinLines(count typed: Int?, spaced: Bool) -> EngineResult {
        let first: Int
        var last: Int
        if mode.isVisual, let range = visualSelection {
            first = buffer.lineIndex(containing: range.lowerBound)
            last = max(first + 1, min(buffer.lastLine, buffer.lineIndex(containing: max(range.lowerBound, range.upperBound - 1))))
        } else {
            first = buffer.lineIndex(containing: buffer.cursor)
            last = first + max(2, typed ?? 2) - 1
            if last > buffer.lastLine, (typed ?? 2) > 2 { last = buffer.lastLine }
        }
        mode = .normal
        guard last <= buffer.lastLine, last > first else {
            resetParser()
            buffer.clampCursor(normalMode: true)
            return beepResult()
        }
        beginTransaction()
        func lastCharacter(of range: Range<Int>) -> Character? {
            range.isEmpty ? nil : buffer.character(at: buffer.graphemeStart(before: range.upperBound))
        }
        var tail = lastCharacter(of: buffer.line(first).content)
        for _ in first..<last {
            let end = buffer.line(first).contentEnd
            let next = buffer.line(first + 1).content
            var from = next.lowerBound
            var glue = ""
            if spaced {
                while from < next.upperBound, buffer.character(at: from) == " " || buffer.character(at: from) == "\t" { from += 1 }
                if from < next.upperBound, buffer.character(at: from) != ")", end > buffer.line(first).start,
                   tail != " ", tail != "\t" {
                    glue = " "
                }
            }
            tail = lastCharacter(of: from..<next.upperBound)
            replace(end..<from, with: glue)
            buffer.cursor = end
        }
        buffer.clampCursor(normalMode: true)
        resetCurswant()
        lastRepeatable = .join(count: last - first + 1, spaced: spaced)
        resetParser()
        commitTransaction()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func registerForPut() -> Register {
        switch pendingRegister {
        case .clipboard:
            let text = LineIndex.normalizingNewlines(clipboard.text)
            return Register(text: text, style: text.hasSuffix("\n") ? .linewise : .characterwise)
        case .unnamed:
            return unnamed
        default:
            return registers.read(pendingRegister)
        }
    }

    /// `p` over a selection swaps it with the register. `P` leaves the register alone.
    private func putOverSelection(keepsRegister: Bool) -> EngineResult {
        guard let range = visualSelection else { return beepResult() }
        let source = registerForPut()
        let n = effectiveCount()
        let linewise = mode == .visualLine
        let kept = (unnamed, registers)
        beginTransaction()
        pendingRegister = .unnamed
        if !range.isEmpty { yank(range, style: linewise ? .linewise : .characterwise, deleting: true) }
        if keepsRegister { (unnamed, registers) = kept }
        if linewise { buffer.removeAnchors(in: range) }
        var text = String(repeating: source.text, count: n)
        var lead = 0
        if linewise {
            let endsWithBreak = range.upperBound > range.lowerBound && buffer.character(at: range.upperBound - 1) == "\n"
            if source.style == .characterwise { text = String(repeating: source.text + "\n", count: n) }
            if !endsWithBreak, text.hasSuffix("\n") { text.removeLast() }
        } else if source.style == .linewise {
            // Whole lines split the line the selection was on.
            text = "\n" + text
            lead = 1
        }
        replace(range, with: text)
        installPutAnchors(source, at: range.lowerBound + lead)
        let start = range.lowerBound + lead
        if linewise || source.style == .linewise {
            buffer.cursor = buffer.firstNonBlankCaret(onLine: min(buffer.lineIndex(containing: start), buffer.lastLine))
        } else if text.isEmpty || text.contains("\n") {
            buffer.cursor = buffer.clampedCursor(start, normalMode: true)
        } else {
            buffer.cursor = buffer.clampedCursor(buffer.graphemeStart(before: start + buffer.measure(text)), normalMode: true)
        }
        resetCurswant()
        mode = .normal
        resetParser()
        commitTransaction()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func put(after: Bool, count n: Int) -> EngineResult {
        let source = registerForPut()
        if source.text.isEmpty {
            resetParser()
            return beepResult()
        }
        beginTransaction()
        let payload = String(repeating: source.text, count: max(1, n))
        if source.style == .linewise {
            let target = buffer.line(min(buffer.lineIndex(containing: buffer.cursor), buffer.lastLine))
            var text = payload
            if !text.hasSuffix("\n") { text += "\n" }
            let insertAt = after ? target.end : target.start
            // After a last line with no newline, the lines go in as `"\n" + lines`
            // minus their final newline, so the buffer still ends without one.
            // An empty last line keeps its newline, since empty text after a final
            // newline is no line at all.
            let shift = after && !target.hasNewline ? 1 : 0
            // `P` in an empty file goes above its one empty line.
            if buffer.isEmpty, !after { text += "\n" }
            if shift == 1 { text = "\n" + (text == "\n" || text.hasSuffix("\n\n") ? text : String(text.dropLast())) }
            replace(insertAt..<insertAt, with: text)
            installPutAnchors(source, at: insertAt + shift)
            buffer.cursor = buffer.firstNonBlankCaret(onLine: min(buffer.lineIndex(containing: insertAt + shift), buffer.lastLine))
        } else {
            var at = buffer.cursor
            if after, !buffer.isEmpty {
                if at < buffer.bufferLine(containing: at).contentEnd {
                    at = buffer.graphemeSpan(containing: at).upperBound
                }
            }
            replace(at..<at, with: payload)
            installPutAnchors(source, at: at)
            let pastPut = at + buffer.measure(payload)
            buffer.cursor = buffer.clampedCursor(pastPut > at && !payload.contains("\n") ? buffer.graphemeStart(before: pastPut) : at, normalMode: true)
        }
        resetCurswant()
        lastRepeatable = .put(after: after, count: n)
        resetParser()
        mode = .normal
        commitTransaction()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func installPutAnchors(_ source: Register, at insertAt: Int) {
        for anchor in source.anchors {
            var installed = anchor
            installed.offset += insertAt
            buffer.addAnchor(installed)
        }
    }

    private func indent(range: Range<Int>, direction: Int) {
        let startLine = min(buffer.lineIndex(containing: range.lowerBound), buffer.lastLine)
        let lastUnit = range.isEmpty ? range.lowerBound : range.upperBound - 1
        let endLine = max(startLine, min(buffer.lineIndex(containing: lastUnit), buffer.lastLine))
        indent(lines: startLine...endLine, direction: direction)
    }

    /// Shift whole buffer lines. Like vim, `>` leaves empty lines alone.
    private func indent(lines: ClosedRange<Int>, direction: Int) {
        let startLine = lines.lowerBound
        let pad = String(repeating: " ", count: max(1, shiftWidth))
        if direction > 0 {
            for line in lines.reversed() where !buffer.isBlankLine(line) {
                let at = buffer.line(line).start
                replace(at..<at, with: pad)
            }
        } else {
            for line in lines.reversed() {
                let content = buffer.lineContentRange(at: line)
                var removed = 0
                var i = content.lowerBound
                while i < content.upperBound, removed < shiftWidth {
                    let ch = buffer.character(at: i)
                    if ch == " " {
                        removed += 1
                        i += 1
                    } else if ch == "\t" {
                        removed = shiftWidth
                        i += 1
                    } else {
                        break
                    }
                }
                if i > content.lowerBound {
                    replace(content.lowerBound..<i, with: "")
                }
            }
        }
        buffer.cursor = buffer.firstNonBlankCaret(onLine: startLine)
        resetCurswant()
    }

    // MARK: Repeat / undo

    /// `.` replays the last change. A count typed before it replaces the recorded one.
    private func repeatLast() -> EngineResult {
        guard var command = lastRepeatable else { return beepResult() }
        if count != nil { command = command.withCount(effectiveCount()) }
        resetParser()
        isRepeating = true
        defer { isRepeating = false }
        switch command {
        case .insert(let kind, let text, let n):
            count = n
            _ = beginInsert(kind)
            if !text.isEmpty {
                replace(buffer.cursor..<buffer.cursor, with: text)
                buffer.cursor += buffer.measure(text)
            }
            return finishInsertKeepingRepeatable(command)
        case .operate(let op, _, let target, let inserted):
            operatorKind = op
            let result: EngineResult
            switch target {
            case .line(let lines), .visualLines(let lines):
                count = lines
                result = applyLinewiseOperator(op)
            case .motion(let kind, let mc, let find):
                count = mc
                result = applyMotion(kind, find: find.map { ($0.kind, $0.target) })
            case .textObject(let obj):
                count = command.count
                result = applyTextObject(obj)
            case .characterCount(let c):
                switch op {
                case .delete, .change:
                    operatorKind = nil
                    result = commandDeleteChars(count: c, enterInsert: op == .change)
                default:
                    count = c
                    result = applyMotion(.right, find: nil)
                }
            }
            if op == .change, mode == .insert {
                if let inserted, !inserted.isEmpty {
                    replace(buffer.cursor..<buffer.cursor, with: inserted)
                    buffer.cursor += buffer.measure(inserted)
                }
                _ = finishInsertKeepingRepeatable(command)
            }
            lastRepeatable = command
            if mode != .insert { resetParser() }
            return result
        case .replace(let n, let ch):
            count = n
            mode = .replaceChar
            return handleReplaceChar(KeyEvent(ch == "\n" ? .enter : .character(ch)))
        case .toggleCase(let n):
            return toggleCase(count: n)
        case .join(let n, let spaced):
            return joinLines(count: n, spaced: spaced)
        case .put(let after, let n):
            return put(after: after, count: n)
        case .command(let id):
            return EngineResult(didChangeText: false, beep: false, actions: [.command(id)])
        }
    }

    private func finishInsertKeepingRepeatable(_ command: Repeatable) -> EngineResult {
        let result = finishInsert()
        lastRepeatable = command
        return result
    }

    private func beginTransaction() {
        if groupDepth == 0 {
            groupForward.removeAll(keepingCapacity: true)
            groupInverse.removeAll(keepingCapacity: true)
            groupCursorBefore = buffer.cursor
            redoStack.removeAll()
            groupBareLastLineStart = buffer.isEmpty || buffer.lines.endsWithNewline ? nil : buffer.line(buffer.lastLine).start
        }
        groupDepth += 1
    }

    /// Empty text after a final newline is not a line, so emptying a last line that
    /// has no newline (`x` on the `b` of `"a\nb"`) would delete the line itself.
    /// Vim keeps it as an empty line; one more newline does the same here. A newline
    /// added after the line's content (a formatter's final newline) leaves its start
    /// where it was, so it does not trigger this.
    private func keepEmptiedLastLine() {
        guard let start = groupBareLastLineStart, start == buffer.count, buffer.lines.endsWithNewline else { return }
        let onLine = buffer.cursor >= start || groupCursorBefore >= start
        replace(start..<start, with: "\n")
        if onLine { buffer.cursor = start }
    }

    private func commitTransaction() {
        guard groupDepth > 0 else { return }
        if groupDepth == 1 { keepEmptiedLastLine() }
        groupBareLastLineStart = groupDepth == 1 ? nil : groupBareLastLineStart
        groupDepth -= 1
        if groupDepth == 0 {
            if !groupForward.isEmpty {
                let stamp = nextStamp
                nextStamp += 1
                currentStamp = stamp
                undoStack.append(UndoEntry(
                    forward: groupForward,
                    inverse: groupInverse,
                    cursorBefore: groupCursorBefore,
                    cursorAfter: buffer.cursor,
                    stamp: stamp
                ))
                isModified = currentStamp != savedStamp
            }
            groupForward.removeAll(keepingCapacity: true)
            groupInverse.removeAll(keepingCapacity: true)
        }
    }

    private func abortTransaction() {
        groupDepth = 0
        groupBareLastLineStart = nil
        groupForward.removeAll(keepingCapacity: true)
        groupInverse.removeAll(keepingCapacity: true)
    }

    /// `3u`: as many steps as there are, up to the count.
    private func repeated(_ step: () -> EngineResult) -> EngineResult {
        let n = effectiveCount()
        var result = step()
        for _ in 1..<n where !result.beep {
            let next = step()
            if next.beep { break }
            result = next
        }
        return result
    }

    private func undo() -> EngineResult {
        guard let entry = undoStack.popLast() else { return beepResult() }
        redoStack.append(entry)
        applyHistory(entry.inverse.reversed(), cursor: entry.cursorBefore)
        currentStamp = undoStack.last?.stamp ?? 0
        isModified = currentStamp != savedStamp
        mode = .normal
        resetParser()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func redo() -> EngineResult {
        guard let entry = redoStack.popLast() else { return beepResult() }
        undoStack.append(entry)
        applyHistory(entry.forward, cursor: entry.cursorAfter)
        currentStamp = entry.stamp
        isModified = currentStamp != savedStamp
        mode = .normal
        resetParser()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func applyHistory<S: Sequence>(_ edits: S, cursor: Int) where S.Element == TextEdit {
        for edit in edits {
            let lower = min(max(0, edit.range.lowerBound), buffer.count)
            let upper = min(max(lower, edit.range.upperBound), buffer.count)
            buffer.replace(lower..<upper, with: edit.replacement)
            strokeEdits.append(TextEdit(range: lower..<upper, replacement: edit.replacement))
        }
        buffer.cursor = buffer.clampedCursor(cursor, normalMode: true)
        resetCurswant()
    }

    // MARK: Search / ex

    private func handleSearchCollect(_ event: KeyEvent) -> EngineResult {
        switch event.key {
        case .escape:
            leaveSearch()
            resetParser()
            return .noop
        case .enter:
            let pattern = String(commandLine.dropFirst())
            leaveSearch()
            if !pattern.isEmpty {
                searchPattern = pattern
            }
            if searchPattern.isEmpty { return beepResult() }
            return applyMotion(.search(forward: true), find: nil)
        case .backspace:
            if commandLine.count <= 1 {
                leaveSearch()
                resetParser()
                return .noop
            }
            commandLine.removeLast()
            return .noop
        case .character(let ch):
            commandLine.append(ch)
            return .noop
        case .text(let text):
            commandLine.append(text)
            return .noop
        default:
            return .noop
        }
    }

    /// Back to the mode `/` was typed in: a selection or a waiting operator goes on.
    private func leaveSearch() {
        mode = suspendedVisual ?? (operatorKind != nil ? .operatorPending : .normal)
        suspendedVisual = nil
        commandLine = ""
    }

    private func handleCommandLine(_ event: KeyEvent) -> EngineResult {
        switch event.key {
        case .escape:
            mode = .normal
            commandLine = ""
            return .noop
        case .backspace:
            if commandLine.count <= 1 {
                mode = .normal
                commandLine = ""
                return .noop
            }
            commandLine.removeLast()
            return .noop
        case .enter:
            let cmd = String(commandLine.dropFirst()).trimASCIISpaces()
            mode = .normal
            commandLine = ""
            if !cmd.isEmpty { commandHistory.append(cmd) }
            return executeEx(cmd)
        case .left:
            return .noop
        case .right:
            return .noop
        case .up:
            guard !commandHistory.isEmpty else { return .noop }
            historyCursor = max(0, historyCursor - 1)
            if historyCursor >= commandHistory.count { historyCursor = commandHistory.count - 1 }
            commandLine = ":" + commandHistory[historyCursor]
            return .noop
        case .down:
            if historyCursor + 1 < commandHistory.count {
                historyCursor += 1
                commandLine = ":" + commandHistory[historyCursor]
            }
            return .noop
        case .character(let ch):
            commandLine.append(ch)
            return .noop
        case .text(let text):
            commandLine.append(text)
            return .noop
        default:
            return .noop
        }
    }

    // MARK: Buffer writes

    private func replace(_ range: Range<Int>, with new: String) {
        let lower = min(max(0, range.lowerBound), buffer.count)
        let upper = min(max(lower, range.upperBound), buffer.count)
        let span = lower..<upper
        noteInsert(replacing: span, with: new)
        let old = buffer.substring(span)
        let edit = TextEdit(range: span, replacement: new)
        if groupDepth > 0 {
            let width = buffer.measure(new)
            groupForward.append(edit)
            groupInverse.append(TextEdit(range: lower..<(lower + width), replacement: old))
            if let start = groupBareLastLineStart {
                if span.isEmpty ? start >= lower : start >= upper {
                    groupBareLastLineStart = start + width - span.count
                } else if start > lower {
                    groupBareLastLineStart = lower
                }
            }
        }
        buffer.replace(span, with: new)
        strokeEdits.append(edit)
        lastEdit = edit
        isModified = true
        if groupDepth == 0 {
            currentStamp = nextStamp
            nextStamp += 1
        }
    }

    private var parserIsIdle: Bool {
        count == nil && operatorKind == nil && !pendingG && !pendingQuote
            && !pendingMarkSet && pendingMarkJump == nil
    }

    private func setMark(_ ch: Character) -> EngineResult {
        guard ch.isLetter || ch == "<" || ch == ">" else { return beepResult() }
        let kind = AnchorKind.mark(String(ch))
        buffer.removeAnchors { $0.kind == kind }
        buffer.addAnchor(Anchor(
            id: AnchorID(raw: UInt64(ch.asciiValue ?? 1)),
            offset: buffer.cursor,
            gravity: .right,
            kind: kind
        ))
        return .noop
    }

    private func jumpToMark(_ ch: Character) -> EngineResult {
        guard let anchor = buffer.anchors.first(where: {
            if case .mark(let name) = $0.kind { return name == String(ch) }
            return false
        }) else { return beepResult() }
        recordJump(from: buffer.cursor)
        buffer.cursor = buffer.clampedCursor(anchor.offset, normalMode: true)
        resetCurswant()
        return .noop
    }

    private func executeEx(_ cmd: String) -> EngineResult {
        let parsed = Ex.parse(cmd)
        switch parsed.name {
        case "set":
            return applySet(parsed.args)
        case "s":
            return substitute(parsed)
        case "" where parsed.rangeStart != nil && parsed.args.isEmpty:
            // `:N`, `:$`, `:'a`: a buffer line, wherever it wraps on screen.
            let last = buffer.lastLine
            let current = buffer.lineIndex(containing: buffer.cursor)
            let target = resolveAddress(parsed.rangeEnd ?? parsed.rangeStart, current: current, last: last)
            recordJump(from: buffer.cursor)
            buffer.cursor = buffer.clampedCursor(buffer.firstNonBlankCaret(onLine: target), normalMode: true)
            resetCurswant()
            return .noop
        default:
            let call = ExCall(
                name: parsed.name,
                args: parsed.args,
                lines: resolvedLines(parsed),
                bang: parsed.bang
            )
            return EngineResult(didChangeText: false, beep: false, actions: [.ex(call)])
        }
    }

    /// Inclusive 0-based lines. Nil when the command was typed with no address.
    private func resolvedLines(_ parsed: ParsedEx) -> ClosedRange<Int>? {
        if parsed.rangeStart == nil && parsed.rangeEnd == nil { return nil }
        let last = buffer.lastLine
        let current = buffer.lineIndex(containing: buffer.cursor)
        if parsed.rangeStart == .all || parsed.rangeEnd == .all {
            return 0...last
        }
        let start = resolveAddress(parsed.rangeStart, current: current, last: last)
        let end = resolveAddress(parsed.rangeEnd ?? parsed.rangeStart, current: current, last: last)
        return min(start, end)...max(start, end)
    }

    private func applySet(_ args: String) -> EngineResult {
        let parts = args.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0] == "shiftwidth" || parts[0] == "sw", let width = Int(parts[1]) else {
            statusMessage = "Not an editor command"
            return beepResult()
        }
        shiftWidth = max(1, width)
        return .noop
    }

    private func substitute(_ parsed: ParsedEx) -> EngineResult {
        guard let parts = Searcher.substituteParts(parsed.args), !parts.pattern.isEmpty else {
            statusMessage = "Not an editor command"
            return beepResult()
        }
        let last = buffer.lastLine
        let current = buffer.lineIndex(containing: buffer.cursor)
        let startLine: Int
        let endLine: Int
        if parsed.rangeStart == .all {
            startLine = 0
            endLine = last
        } else {
            startLine = resolveAddress(parsed.rangeStart, current: current, last: last)
            endLine = resolveAddress(parsed.rangeEnd ?? parsed.rangeStart, current: current, last: last)
        }
        let lower = min(startLine, endLine)
        let upper = max(startLine, endLine)
        beginTransaction()
        // UTF-16 distance from the end of the last changed text to the end of the
        // buffer. Edits above it (which may add lines) leave this distance alone.
        var lastChangedFromEnd: Int?
        for line in stride(from: upper, through: lower, by: -1) {
            let content = buffer.lineContentRange(at: line)
            let text = buffer.substring(content)
            let updated = replaceInLine(text, pattern: parts.pattern, with: LineIndex.normalizingNewlines(parts.replacement), global: parts.global)
            if updated != text {
                replace(content, with: updated)
                if lastChangedFromEnd == nil {
                    lastChangedFromEnd = buffer.count - (content.lowerBound + buffer.measure(updated))
                }
            }
        }
        guard let lastChangedFromEnd else {
            abortTransaction()
            return beepResult()
        }
        // Like vim, the caret goes to the last line changed.
        let landing = buffer.lineIndex(containing: buffer.count - lastChangedFromEnd)
        buffer.cursor = buffer.firstNonBlankCaret(onLine: min(landing, buffer.lastLine))
        resetCurswant()
        commitTransaction()
        return EngineResult(didChangeText: true, beep: false, actions: [])
    }

    private func resolveAddress(_ address: ParsedEx.Address?, current: Int, last: Int) -> Int {
        switch address {
        case .none, .current?: return current
        case .last, .all: return last
        case .number(let n): return min(max(0, n - 1), last)
        case .mark(let name):
            if let anchor = buffer.anchors.first(where: {
                if case .mark(let mark) = $0.kind { return mark == String(name) }
                return false
            }) {
                return min(buffer.lineIndex(containing: anchor.offset), last)
            }
            return current
        }
    }

    private func replaceInLine(_ text: String, pattern: String, with replacement: String, global: Bool) -> String {
        let units = Array(text.utf16)
        var out: [UInt16] = []
        var index = 0
        for hit in Searcher.literalMatches(in: text, pattern: pattern) where hit.lowerBound >= index {
            out.append(contentsOf: units[index..<hit.lowerBound])
            out.append(contentsOf: replacement.utf16)
            index = hit.upperBound
            if !global { break }
        }
        out.append(contentsOf: units[index...])
        return String(decoding: out, as: UTF16.self)
    }

    private func beepResult() -> EngineResult {
        EngineResult(didChangeText: false, beep: true, actions: [])
    }
}

public enum FindKind: Equatable, Sendable {
    case findForward
    case tillForward
    case findBackward
    case tillBackward

    public var isForward: Bool {
        self == .findForward || self == .tillForward
    }

    public var isTill: Bool {
        self == .tillForward || self == .tillBackward
    }

    public var reversed: FindKind {
        switch self {
        case .findForward: return .findBackward
        case .tillForward: return .tillBackward
        case .findBackward: return .findForward
        case .tillBackward: return .tillForward
        }
    }
}

public enum MotionKind: Equatable, Sendable {
    case left
    case right
    /// `j`, `gj`: the next screen line at `curswant`. Under an operator, the next
    /// buffer line, linewise.
    case down
    /// `k`, `gk`.
    case up
    case word
    case wordEnd
    case wordBack
    /// `ge`: the end of the previous word. Inclusive.
    case wordEndBack
    case WORD
    case WORDEnd
    case WORDBack
    /// `gE`.
    case WORDEndBack
    case lineStart
    case firstNonBlank
    case lineEnd
    /// `0`: the start of the screen line. Under an operator, the buffer line.
    case screenLineStart
    /// `$`: the last character of the screen line. Under an operator, the buffer line.
    case screenLineEnd
    case fileStart
    case gotoLine
    case find(FindKind)
    /// `;` / `,`. Unlike `t`, a repeated `t` moves off a target it already touches.
    case findRepeat(FindKind)
    /// `+`, Enter: first non-blank, that many lines down. Linewise.
    case lineDown
    /// `-`.
    case lineUp
    /// `_`: first non-blank, count - 1 lines down. Linewise.
    case currentLine
    /// `g_`: last non-blank of the line. Inclusive.
    case lastNonBlank
    /// Space and Backspace: like `l` and `h`, but they cross line breaks.
    case rightAcrossLines
    case leftAcrossLines
    /// `%`: the bracket matching the next one on the line. With a count, that
    /// percentage of the way through the file.
    case matchPair
    case paragraph(forward: Bool)
    case sentence(forward: Bool)
    case search(forward: Bool)
}

public struct ResolvedMotion: Equatable, Sendable {
    public var position: Int
    public var inclusive: Bool
    public var linewise: Bool
    public var failed: Bool
    /// The end stays put even at the start of a line. `d<BS>` there takes the line break.
    public var keepsEnd = false

    public static func move(_ position: Int, inclusive: Bool = false, linewise: Bool = false) -> ResolvedMotion {
        ResolvedMotion(position: position, inclusive: inclusive, linewise: linewise, failed: false)
    }

    public static func fail(_ position: Int) -> ResolvedMotion {
        ResolvedMotion(position: position, inclusive: false, linewise: false, failed: true)
    }
}

enum MotionResolver {
    static func resolve(
        _ kind: MotionKind,
        count: Int,
        buffer: TextBuffer,
        layout: any ScreenLayout,
        find: (FindKind, Character)? = nil,
        searchPattern: String? = nil,
        searchForward: Bool = true,
        operatorKind: OperatorKind? = nil,
        visual: Bool = false,
        insert: Bool = false
    ) -> ResolvedMotion {
        let n = max(1, count)
        let operatorPending = operatorKind != nil
        let screen = ScreenModel(buffer: buffer, layout: layout, insert: insert, visual: visual)
        let line = min(buffer.lineIndex(containing: buffer.cursor), buffer.lastLine)
        switch kind {
        case .left:
            return left(buffer, count: n, acrossLines: false, operatorKind: operatorKind)
        case .leftAcrossLines:
            return left(buffer, count: n, acrossLines: true, operatorKind: operatorKind)
        case .right:
            return right(buffer, count: n, acrossLines: false, operatorPending: operatorPending, visual: visual)
        case .rightAcrossLines:
            return right(buffer, count: n, acrossLines: true, operatorPending: operatorPending, visual: visual)
        case .down:
            if operatorPending { return bufferVertical(buffer, delta: n) }
            return screenVertical(screen, delta: n)
        case .up:
            if operatorPending { return bufferVertical(buffer, delta: -n) }
            return screenVertical(screen, delta: -n)
        case .word:
            return word(buffer, count: n, big: false, operatorKind: operatorKind, visual: visual)
        case .WORD:
            return word(buffer, count: n, big: true, operatorKind: operatorKind, visual: visual)
        case .wordEnd:
            return wordEnd(buffer, count: n, big: false, visual: visual)
        case .WORDEnd:
            return wordEnd(buffer, count: n, big: true, visual: visual)
        case .wordBack:
            return backward(buffer, inclusive: false) { $0.previousWord(count: n, big: false) }
        case .WORDBack:
            return backward(buffer, inclusive: false) { $0.previousWord(count: n, big: true) }
        case .wordEndBack:
            return backward(buffer, inclusive: true) { $0.previousWordEnd(count: n, big: false) }
        case .WORDEndBack:
            return backward(buffer, inclusive: true) { $0.previousWordEnd(count: n, big: true) }
        case .lineStart:
            return .move(buffer.line(line).start)
        case .firstNonBlank:
            return .move(buffer.firstNonBlankCaret(onLine: line))
        case .lineEnd:
            guard n == 1 || line < buffer.lastLine else { return .fail(buffer.cursor) }
            let target = min(line + n - 1, buffer.lastLine)
            if visual { return .move(buffer.line(target).contentEnd, inclusive: true) }
            return .move(buffer.lastCharacterOffset(onLine: target), inclusive: true)
        case .screenLineStart:
            if operatorPending { return .move(buffer.line(line).start) }
            return .move(screen.screenLine(containing: buffer.cursor).range.lowerBound)
        case .screenLineEnd:
            if operatorPending {
                return resolve(.lineEnd, count: n, buffer: buffer, layout: layout, operatorKind: operatorKind)
            }
            let (row, moved) = screen.step(from: screen.screenLine(containing: buffer.cursor), by: n - 1)
            if n > 1, moved == 0 { return .fail(buffer.cursor) }
            return .move(screen.offset(on: row, want: .end), inclusive: true)
        case .lineDown:
            guard line < buffer.lastLine else { return .fail(buffer.cursor) }
            return .move(buffer.firstNonBlankCaret(onLine: min(line + n, buffer.lastLine)), linewise: true)
        case .lineUp:
            guard line > 0 else { return .fail(buffer.cursor) }
            return .move(buffer.firstNonBlankCaret(onLine: max(line - n, 0)), linewise: true)
        case .currentLine:
            // `y_` is `yy`: the caret does not move.
            if operatorKind == .yank, n == 1 { return .move(buffer.cursor, linewise: true) }
            guard n == 1 || line < buffer.lastLine else { return .fail(buffer.cursor) }
            return .move(buffer.firstNonBlankCaret(onLine: min(line + n - 1, buffer.lastLine)), linewise: true)
        case .lastNonBlank:
            guard n == 1 || line < buffer.lastLine else { return .fail(buffer.cursor) }
            let content = buffer.line(min(line + n - 1, buffer.lastLine)).content
            var at = content.upperBound
            repeat {
                if at <= content.lowerBound { break }
                at = buffer.graphemeStart(before: at)
            } while buffer.character(at: at) == " " || buffer.character(at: at) == "\t"
            return .move(at, inclusive: true)
        case .fileStart:
            return .move(buffer.firstNonBlankCaret(onLine: min(n - 1, buffer.lastLine)), linewise: true)
        case .gotoLine:
            let target = count <= 0 ? buffer.lastLine : min(n - 1, buffer.lastLine)
            return .move(buffer.firstNonBlankCaret(onLine: target), linewise: true)
        case .find(let kind):
            guard let find else { return .fail(buffer.cursor) }
            return findChar(buffer, kind: kind, target: find.1, count: n, leavesAdjacent: false)
        case .findRepeat(let kind):
            guard let find else { return .fail(buffer.cursor) }
            return findChar(buffer, kind: kind, target: find.1, count: n, leavesAdjacent: n == 1)
        case .matchPair:
            if count > 0 {
                guard count <= 100 else { return .fail(buffer.cursor) }
                let target = (count * (buffer.lastLine + 1) + 99) / 100 - 1
                return .move(buffer.firstNonBlankCaret(onLine: min(max(0, target), buffer.lastLine)), linewise: true)
            }
            return matchPair(buffer, line: line)
        case .paragraph(let forward):
            return paragraph(buffer, line: line, count: n, forward: forward, visual: visual)
        case .sentence(let forward):
            var at = TextStepper(buffer, at: buffer.cursor)
            guard at.sentence(count: n, forward: forward) else { return .fail(buffer.cursor) }
            return settled(at, inclusive: false, visual: visual)
        case .search(let forward):
            guard let pattern = searchPattern, !pattern.isEmpty else {
                return .fail(buffer.cursor)
            }
            return search(buffer, pattern: pattern, count: n, forward: forward == searchForward)
        }
    }

    /// A caret cannot rest past the last character. Stepping back off the line end
    /// makes the motion inclusive, so `dw` on a last word still takes all of it.
    private static func settled(_ at: TextStepper, inclusive: Bool, visual: Bool) -> ResolvedMotion {
        if at.isAtLineEnd, !at.isAtLineStart, !visual {
            return .move(at.buffer.graphemeStart(before: at.position), inclusive: true)
        }
        return .move(at.position, inclusive: inclusive)
    }

    // MARK: Characters

    /// `h` and Backspace. Never looks at layout, so wrapping cannot make it skip.
    private static func left(
        _ buffer: TextBuffer,
        count: Int,
        acrossLines: Bool,
        operatorKind: OperatorKind?
    ) -> ResolvedMotion {
        var at = TextStepper(buffer, at: buffer.cursor)
        var keepsEnd = false
        for _ in 0..<count {
            if !at.isAtLineStart {
                _ = at.backward()
                continue
            }
            guard acrossLines, at.position > 0 else { break }
            _ = at.backward()
            if operatorKind == .delete || operatorKind == .change, !at.isAtLineStart {
                keepsEnd = true
            } else if !at.isAtLineStart {
                _ = at.backward()
            }
        }
        if at.position == buffer.cursor, operatorKind == nil { return .fail(buffer.cursor) }
        var motion = ResolvedMotion.move(at.position)
        motion.keepsEnd = keepsEnd
        return motion
    }

    /// `l` and Space. Under an operator the last character counts, so `dl` takes it.
    private static func right(
        _ buffer: TextBuffer,
        count: Int,
        acrossLines: Bool,
        operatorPending: Bool,
        visual: Bool
    ) -> ResolvedMotion {
        var at = TextStepper(buffer, at: buffer.cursor)
        var inclusive = false
        for _ in 0..<count {
            var next = at
            let step = next.forward()
            if step == .character || (step == .lineEnd && visual) {
                at = next
                continue
            }
            if acrossLines, buffer.lineIndex(containing: at.position) < buffer.lastLine {
                if operatorPending, !inclusive, !at.isAtLineEnd {
                    inclusive = true
                } else {
                    if step == .lineEnd { _ = next.forward() }
                    at = next
                    inclusive = false
                }
                continue
            }
            if operatorPending, !at.isAtLineEnd { inclusive = true }
            break
        }
        if at.position == buffer.cursor, !operatorPending { return .fail(buffer.cursor) }
        return .move(at.position, inclusive: inclusive)
    }

    // MARK: Lines

    /// `j` / `k`: `delta` screen lines, straight down or up, at `curswant`.
    /// A count past the document stops on the last row it reaches.
    private static func screenVertical(_ screen: ScreenModel, delta: Int) -> ResolvedMotion {
        let buffer = screen.buffer
        let (row, moved) = screen.step(from: screen.screenLine(containing: buffer.cursor), by: delta)
        if moved == 0 { return .fail(buffer.cursor) }
        var want = buffer.curswant
        if want == .fresh {
            want = .column(screen.displayColumn(of: buffer.cursor))
        }
        return .move(screen.offset(on: row, want: want))
    }

    /// `dj` / `yk` / `>j`: whole buffer lines. Wrapping never changes what an operator covers.
    private static func bufferVertical(_ buffer: TextBuffer, delta: Int) -> ResolvedMotion {
        let line = buffer.lineIndex(containing: buffer.cursor)
        let last = buffer.lastLine
        if delta > 0, line >= last { return .fail(buffer.cursor) }
        if delta < 0, line <= 0 { return .fail(buffer.cursor) }
        let target = min(max(0, line + delta), last)
        let screen = ScreenModel(buffer: buffer, layout: LogicalLineLayout.shared)
        let row = screen.screenLine(containing: buffer.line(target).start)
        return .move(screen.offset(on: row, want: .column(screen.displayColumn(of: buffer.cursor))), linewise: true)
    }

    // MARK: Words

    private static func word(
        _ buffer: TextBuffer,
        count: Int,
        big: Bool,
        operatorKind: OperatorKind?,
        visual: Bool
    ) -> ResolvedMotion {
        var at = TextStepper(buffer, at: buffer.cursor)
        if operatorKind == .change, at.wordClass(big: big) != .blank {
            // `cw` on a word is `ce`, except that a word ending here is not skipped.
            _ = at.wordEnd(count: count, big: big, stays: true)
            return settled(at, inclusive: true, visual: visual)
        }
        let moved = at.nextWord(count: count, big: big, stopsAtLineEnd: operatorKind != nil)
        let motion = settled(at, inclusive: false, visual: visual)
        if !moved, operatorKind == nil, motion.position == buffer.cursor { return .fail(buffer.cursor) }
        return motion
    }

    private static func wordEnd(_ buffer: TextBuffer, count: Int, big: Bool, visual: Bool) -> ResolvedMotion {
        var at = TextStepper(buffer, at: buffer.cursor)
        _ = at.wordEnd(count: count, big: big)
        return settled(at, inclusive: true, visual: visual)
    }

    private static func backward(
        _ buffer: TextBuffer,
        inclusive: Bool,
        _ step: (inout TextStepper) -> Bool
    ) -> ResolvedMotion {
        var at = TextStepper(buffer, at: buffer.cursor)
        // Running out of words cancels an operator but still moves the caret.
        if !step(&at) { return .fail(at.position) }
        return .move(at.position, inclusive: inclusive)
    }

    // MARK: Find

    /// `f` / `t` / `F` / `T`: one buffer line, one grapheme at a time.
    private static func findChar(
        _ buffer: TextBuffer,
        kind: FindKind,
        target: Character,
        count: Int,
        leavesAdjacent: Bool
    ) -> ResolvedMotion {
        var at = TextStepper(buffer, at: buffer.cursor)
        var previous = at
        var remaining = count
        var ignores = leavesAdjacent && kind.isTill
        while remaining > 0 {
            previous = at
            if kind.isForward {
                guard at.forward() == .character else { return .fail(buffer.cursor) }
            } else {
                guard !at.isAtLineStart, at.backward() == .character else { return .fail(buffer.cursor) }
            }
            if at.character == target, !ignores { remaining -= 1 }
            ignores = false
        }
        return .move(kind.isTill ? previous.position : at.position, inclusive: kind.isForward)
    }

    // MARK: Blocks

    private static func paragraph(
        _ buffer: TextBuffer,
        line: Int,
        count: Int,
        forward: Bool,
        visual: Bool
    ) -> ResolvedMotion {
        let last = buffer.lastLine
        let step = forward ? 1 : -1
        var line = line
        for remaining in stride(from: count - 1, through: 0, by: -1) {
            var sawText = false
            var first = true
            while true {
                let empty = buffer.isBlankLine(line)
                if !empty { sawText = true }
                if !first, sawText, empty { break }
                first = false
                if line + step < 0 || line + step > last {
                    if remaining > 0 { return .fail(buffer.cursor) }
                    break
                }
                line += step
            }
        }
        if forward, line == last, !buffer.isBlankLine(line) {
            // No blank line ahead: the last character, so `d}` takes the rest.
            return .move(buffer.lastCharacterOffset(onLine: line), inclusive: true)
        }
        return .move(buffer.line(line).start)
    }

    private static let pairs: [Character: (other: Character, forward: Bool)] = [
        "(": (")", true), "[": ("]", true), "{": ("}", true),
        ")": ("(", false), "]": ("[", false), "}": ("{", false),
    ]

    private static func matchPair(_ buffer: TextBuffer, line: Int) -> ResolvedMotion {
        let end = buffer.line(line).contentEnd
        var at = buffer.cursor
        while at < end, pairs[buffer.character(at: at)] == nil { at = buffer.nextGrapheme(after: at) }
        guard at < end, let pair = pairs[buffer.character(at: at)] else { return .fail(buffer.cursor) }
        let here = buffer.character(at: at)
        var depth = 0
        while true {
            let ch = buffer.character(at: at)
            if ch == here { depth += 1 }
            if ch == pair.other {
                depth -= 1
                if depth == 0 { return .move(at, inclusive: true) }
            }
            if pair.forward {
                at = buffer.nextGrapheme(after: at)
                if at >= buffer.count { return .fail(buffer.cursor) }
            } else {
                if at == 0 { return .fail(buffer.cursor) }
                at = buffer.graphemeStart(before: at)
            }
        }
    }

    private static func search(
        _ buffer: TextBuffer,
        pattern: String,
        count: Int,
        forward: Bool
    ) -> ResolvedMotion {
        guard !pattern.isEmpty, !buffer.isEmpty else { return .fail(buffer.cursor) }
        var pos = buffer.cursor
        for _ in 0..<count {
            guard let found = findPattern(buffer, pattern: pattern, from: pos, forward: forward, wrap: true) else {
                return .fail(buffer.cursor)
            }
            if found == pos { break }
            pos = found
        }
        return .move(pos)
    }

    static func findPattern(
        _ buffer: TextBuffer,
        pattern: String,
        from: Int,
        forward: Bool,
        wrap: Bool
    ) -> Int? {
        return Searcher.find(text: buffer.text, pattern: pattern, from: from, forward: forward, wrap: wrap)
    }
}

enum OperatorRange {
    /// What an operator covers between `start` and the end of `motion`, with vim's
    /// rules for a characterwise motion that ends at a line break.
    static func compute(
        from cursor: Int,
        motion: ResolvedMotion,
        buffer: TextBuffer,
        deleting: Bool = false
    ) -> (Range<Int>, RangeStyle)? {
        if motion.failed { return nil }
        let start = min(cursor, motion.position)
        var end = max(cursor, motion.position)
        let firstLine = min(buffer.lineIndex(containing: start), buffer.lastLine)
        var lastLine = min(buffer.lineIndex(containing: end), buffer.lastLine)
        if motion.linewise {
            return (buffer.linesRange(from: firstLine, through: lastLine), .linewise)
        }
        let first = buffer.line(firstLine)
        let startsInIndent = buffer.substring(first.start..<start).allSatisfy { $0 == " " || $0 == "\t" }

        if !motion.inclusive, !motion.keepsEnd, lastLine > firstLine, buffer.line(lastLine).start == end {
            // An exclusive motion that ends at column 0 stops at the end of the line
            // before. If it also began in the indentation, it covers whole lines.
            lastLine -= 1
            if startsInIndent {
                return (buffer.linesRange(from: firstLine, through: lastLine), .linewise)
            }
            end = buffer.line(lastLine).contentEnd
        } else if motion.inclusive, end < buffer.line(lastLine).contentEnd {
            end = buffer.nextGrapheme(after: end)
        }
        if deleting, lastLine > firstLine, startsInIndent {
            let tail = buffer.substring(end..<max(end, buffer.line(lastLine).contentEnd))
            if tail.allSatisfy({ $0 == " " || $0 == "\t" }) {
                return (buffer.linesRange(from: firstLine, through: lastLine), .linewise)
            }
        }
        return (start..<max(start, end), .characterwise)
    }
}

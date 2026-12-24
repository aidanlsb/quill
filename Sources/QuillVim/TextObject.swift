public enum TextObjectKind: Equatable, Sendable {
    case innerWord
    case aWord
    case innerWORD
    case aWORD
    case innerSentence
    case aSentence
    case innerParagraph
    case aParagraph
    case innerQuote(Character)
    case aQuote(Character)
    case innerBracket(Character, Character)
    case aBracket(Character, Character)

    /// Repeating it in visual mode adds the next one to the selection.
    var extendsSelection: Bool {
        switch self {
        case .innerQuote, .aQuote, .innerBracket, .aBracket: return false
        default: return true
        }
    }

    public static func parse(inner: Bool, specifier: Character) -> TextObjectKind? {
        switch (inner, specifier) {
        case (true, "w"): return .innerWord
        case (false, "w"): return .aWord
        case (true, "W"): return .innerWORD
        case (false, "W"): return .aWORD
        case (true, "s"): return .innerSentence
        case (false, "s"): return .aSentence
        case (true, "p"): return .innerParagraph
        case (false, "p"): return .aParagraph
        case (true, "\""), (true, "'"), (true, "`"):
            return .innerQuote(specifier)
        case (false, "\""), (false, "'"), (false, "`"):
            return .aQuote(specifier)
        case (true, "("), (true, ")"), (true, "b"):
            return .innerBracket("(", ")")
        case (false, "("), (false, ")"), (false, "b"):
            return .aBracket("(", ")")
        case (true, "["), (true, "]"):
            return .innerBracket("[", "]")
        case (false, "["), (false, "]"):
            return .aBracket("[", "]")
        case (true, "{"), (true, "}"), (true, "B"):
            return .innerBracket("{", "}")
        case (false, "{"), (false, "}"), (false, "B"):
            return .aBracket("{", "}")
        case (true, "<"), (true, ">"):
            return .innerBracket("<", ">")
        case (false, "<"), (false, ">"):
            return .aBracket("<", ">")
        default:
            return nil
        }
    }
}

/// Where a text object starts and ends, before an operator applies the same
/// line-break rules it applies to motions.
struct TextObjectSpan {
    var start: Int
    var end: Int
    var inclusive: Bool
    var linewise = false

    var motion: ResolvedMotion { .move(end, inclusive: inclusive, linewise: linewise) }
}

enum TextObjectResolver {
    static func resolve(
        _ kind: TextObjectKind,
        count: Int = 1,
        buffer: TextBuffer
    ) -> TextObjectSpan? {
        if buffer.isEmpty { return nil }
        switch kind {
        case .innerWord:
            return word(buffer, count: count, inner: true, big: false)
        case .aWord:
            return word(buffer, count: count, inner: false, big: false)
        case .innerWORD:
            return word(buffer, count: count, inner: true, big: true)
        case .aWORD:
            return word(buffer, count: count, inner: false, big: true)
        case .innerSentence:
            return sentence(buffer, count: count, inner: true)
        case .aSentence:
            return sentence(buffer, count: count, inner: false)
        case .innerParagraph:
            return paragraph(buffer, count: count, inner: true)
        case .aParagraph:
            return paragraph(buffer, count: count, inner: false)
        case .innerQuote(let q):
            return quotes(buffer, quote: q, inner: true)
        case .aQuote(let q):
            return quotes(buffer, quote: q, inner: false)
        case .innerBracket(let open, let close):
            return brackets(buffer, open: open, close: close, inner: true)
        case .aBracket(let open, let close):
            return brackets(buffer, open: open, close: close, inner: false)
        }
    }

    /// `iw` / `aw`. Stays on the line unless a count asks for more.
    private static func word(_ buffer: TextBuffer, count: Int, inner: Bool, big: Bool) -> TextObjectSpan? {
        var at = TextStepper(buffer, at: buffer.cursor)
        at.startOfRun(big: big)
        var start = at.position
        var inclusive = true
        var takesTrailing = false
        func stepLeft(_ at: inout TextStepper) -> Bool {
            if at.isAtLineStart { return false }
            _ = at.backward()
            return true
        }

        if (at.wordClass(big: big) == .blank) == !inner {
            guard at.wordEnd(count: 1, big: big, stays: true, stopsOnEmptyLine: true) else { return nil }
        } else {
            _ = at.nextWord(count: 1, big: big, stopsAtLineEnd: true)
            if at.isAtLineStart {
                at.backwardSkippingLineEnd()
            } else {
                _ = at.backward()
            }
            takesTrailing = !inner
        }
        for remaining in stride(from: count - 1, to: 0, by: -1) {
            inclusive = true
            if at.forwardSkippingLineEnd() == .edge { return nil }
            if inner {
                if at.wordClass(big: big) == .blank {
                    _ = at.nextWord(count: 1, big: big, stopsAtLineEnd: true)
                    if !stepLeft(&at) { inclusive = false }
                } else if !at.wordEnd(count: 1, big: big, stays: true, stopsOnEmptyLine: true) {
                    return nil
                }
            } else if at.wordClass(big: big) == .blank {
                if !at.wordEnd(count: 1, big: big, stays: true, stopsOnEmptyLine: true) { return nil }
            } else {
                if !at.nextWord(count: 1, big: big, stopsAtLineEnd: true), remaining > 1 { return nil }
                if !stepLeft(&at) { inclusive = false }
            }
        }
        if takesTrailing, at.wordClass(big: big) != .blank || (at.isAtLineStart && !inclusive) {
            // No blank after the word: take the ones before it, but not indentation.
            var lead = TextStepper(buffer, at: start)
            if stepLeft(&lead) {
                lead.startOfRun(big: big)
                if lead.wordClass(big: big) == .blank, !lead.isAtLineStart { start = lead.position }
            }
        }
        // An empty last line has no word to go forward to.
        if at.position < start { return TextObjectSpan(start: start, end: start, inclusive: false) }
        return TextObjectSpan(start: start, end: at.position, inclusive: inclusive)
    }

    private static func sentence(_ buffer: TextBuffer, count: Int, inner: Bool) -> TextObjectSpan? {
        let origin = TextStepper(buffer, at: buffer.cursor)
        var at = origin
        _ = at.sentence(count: 1, forward: true)
        var start = origin
        var probe = origin
        while probe.isWhite {
            if probe.forwardSkippingLineEnd() == .edge { break }
        }
        let startsBlank = probe.position == at.position
        if startsBlank {
            start.firstBlankBefore()
        } else {
            _ = at.sentence(count: 1, forward: false)
            start = at
        }
        var steps = inner ? count - (startsBlank ? 1 : 0) : count * 2
        if steps > 0 {
            var atSentenceStart = true
            while steps > 0 {
                steps -= 1
                _ = at.sentence(count: 1, forward: true)
                if atSentenceStart { at.firstBlankBefore() }
                if steps == 0 || atSentenceStart { at.backwardSkippingLineEnd() }
                atSentenceStart.toggle()
            }
        } else {
            at.backwardSkippingLineEnd()
        }
        if !inner {
            if startsBlank {
                at.firstBlankBefore()
                if at.isWhite { at.backwardSkippingLineEnd() }
            } else if !at.isWhite {
                start.firstBlankBefore()
            }
        }
        let inclusive = at.forwardSkippingLineEnd() == .edge
        return TextObjectSpan(start: start.position, end: at.position, inclusive: inclusive)
    }

    /// `ip` is the run of lines sharing the cursor line's blankness. `ap` adds the
    /// run after it, or for a paragraph at the end of the buffer the blanks before it.
    private static func paragraph(_ buffer: TextBuffer, count: Int, inner: Bool) -> TextObjectSpan? {
        let last = buffer.lastLine
        func white(_ line: Int) -> Bool {
            buffer.substring(buffer.line(line).content).allSatisfy { $0 == " " || $0 == "\t" }
        }
        var first = min(buffer.lineIndex(containing: buffer.cursor), last)
        let startsWhite = white(first)
        while first > 0, white(first - 1) == startsWhite { first -= 1 }
        var end = first - 1
        while end < last, white(end + 1) { end += 1 }
        var steps = inner && startsWhite ? count - 1 : count
        while steps > 0 {
            steps -= 1
            if end >= last { return nil }
            let nextIsWhite = white(end + 1)
            if !inner || !nextIsWhite {
                end += 1
                while end < last, !white(end + 1) { end += 1 }
            }
            if steps == 0, startsWhite, !inner { break }
            if !inner || nextIsWhite {
                while end < last, white(end + 1) { end += 1 }
            }
        }
        if !inner, !startsWhite, !white(end) {
            while first > 0, white(first - 1) { first -= 1 }
        }
        return TextObjectSpan(start: buffer.line(first).start, end: buffer.line(end).start, inclusive: false, linewise: true)
    }

    /// `i"` / `a"`. One line. `a"` takes the blanks after the string, or before it.
    private static func quotes(_ buffer: TextBuffer, quote: Character, inner: Bool) -> TextObjectSpan? {
        let content = buffer.bufferLine(containing: buffer.cursor).content
        let graphemes = buffer.graphemes(in: content)
        guard let cursor = graphemes.firstIndex(where: { $0.span.contains(buffer.cursor) }) else { return nil }
        /// Next quote that is not escaped with a backslash.
        func next(from index: Int, escapes: Bool = true) -> Int? {
            var i = index
            while i < graphemes.count {
                if escapes, graphemes[i].character == "\\" {
                    i += 2
                    continue
                }
                if graphemes[i].character == quote { return i }
                i += 1
            }
            return nil
        }
        func previous(before index: Int) -> Int? {
            var i = index - 1
            while i >= 0 {
                if graphemes[i].character == quote {
                    var slashes = 0
                    while i - slashes - 1 >= 0, graphemes[i - slashes - 1].character == "\\" { slashes += 1 }
                    if slashes % 2 == 0 { return i }
                }
                i -= 1
            }
            return nil
        }
        var open: Int
        var close: Int
        if graphemes[cursor].character == quote {
            // Pair quotes from the line start to learn whether this one opens or closes.
            var from = 0
            while true {
                guard let a = next(from: from, escapes: false), a <= cursor, let b = next(from: a + 1) else { return nil }
                if cursor <= b {
                    (open, close) = (a, b)
                    break
                }
                from = b + 1
            }
        } else {
            guard let a = previous(before: cursor) ?? next(from: cursor, escapes: false),
                  let b = next(from: a + 1) else { return nil }
            (open, close) = (a, b)
        }
        if inner {
            return TextObjectSpan(start: graphemes[open].span.upperBound, end: graphemes[close].span.lowerBound, inclusive: false)
        }
        func white(_ index: Int) -> Bool {
            graphemes.indices.contains(index) && (graphemes[index].character == " " || graphemes[index].character == "\t")
        }
        if white(close + 1) {
            while white(close + 1) { close += 1 }
        } else {
            while white(open - 1) { open -= 1 }
        }
        return TextObjectSpan(start: graphemes[open].span.lowerBound, end: graphemes[close].span.lowerBound, inclusive: true)
    }

    private static func brackets(
        _ buffer: TextBuffer,
        open: Character,
        close: Character,
        inner: Bool
    ) -> TextObjectSpan? {
        if buffer.isEmpty { return nil }
        let cursor = buffer.clampedCursor(min(buffer.cursor, buffer.graphemeStart(before: buffer.count)), normalMode: false)
        var depth = 0
        var start: Int?
        var i = cursor
        // If on the closing bracket, start just inside.
        if buffer.character(at: i) == close, i > 0 {
            i = buffer.graphemeStart(before: i)
        }
        while true {
            let ch = buffer.character(at: i)
            if ch == close { depth += 1 }
            else if ch == open {
                if depth == 0 {
                    start = i
                    break
                }
                depth -= 1
            }
            if i == 0 { break }
            i = buffer.graphemeStart(before: i)
        }
        guard let openAt = start else { return nil }
        depth = 0
        var j = buffer.nextGrapheme(after: openAt)
        var end: Int?
        while j < buffer.count {
            let ch = buffer.character(at: j)
            if ch == open { depth += 1 }
            else if ch == close {
                if depth == 0 {
                    end = j
                    break
                }
                depth -= 1
            }
            j = buffer.nextGrapheme(after: j)
        }
        guard let closeAt = end else { return nil }
        if inner {
            // A line break right inside a bracket is not part of the text.
            var start = TextStepper(buffer, at: openAt)
            start.forwardSkippingLineEnd()
            var end = TextStepper(buffer, at: closeAt)
            let closesLine = end.isAtLineStart
            end.backwardSkippingLineEnd()
            if open == "{" {
                while !end.isAtLineStart, isIndentation(buffer, through: end.position) { _ = end.backward() }
                if end.isAtLineStart, isIndentation(buffer, through: end.position), end.position > openAt {
                    return TextObjectSpan(start: start.position, end: end.position, inclusive: false)
                }
            }
            if closesLine {
                end.forwardSkippingLineEnd()
                return TextObjectSpan(start: start.position, end: max(start.position, end.position), inclusive: false)
            }
            if start.position <= end.position {
                return TextObjectSpan(start: start.position, end: end.position, inclusive: true)
            }
            return TextObjectSpan(start: start.position, end: start.position, inclusive: false)
        }
        return TextObjectSpan(start: openAt, end: closeAt, inclusive: true)
    }

    private static func isIndentation(_ buffer: TextBuffer, through offset: Int) -> Bool {
        let start = buffer.bufferLine(containing: offset).start
        let end = min(buffer.count, buffer.nextGrapheme(after: offset))
        return buffer.substring(start..<end).allSatisfy { $0 == " " || $0 == "\t" }
    }
}

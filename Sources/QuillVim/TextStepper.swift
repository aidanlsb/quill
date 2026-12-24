import QuillText

/// A position that walks text the way vim's `inc` / `dec` do. Every line ends in
/// a stop of its own: the newline's offset, or the end of the buffer on a last
/// line without one. Word, sentence, and text-object motions are defined in
/// terms of that stop, so stepping over it silently is what makes `w`, `dw`,
/// or `d)` go wrong at a line break. The empty text after a final newline is
/// not a line and cannot be reached.
struct TextStepper {
    enum Step {
        /// Onto a character of the same line.
        case character
        /// Onto the first position of another line.
        case line
        /// Onto the stop at the end of the same line.
        case lineEnd
        /// Nowhere left to go.
        case edge
    }

    let buffer: TextBuffer
    var position: Int
    /// The stop of the last line.
    let limit: Int

    init(_ buffer: TextBuffer, at position: Int) {
        self.buffer = buffer
        self.limit = buffer.isEmpty ? 0 : buffer.line(buffer.lastLine).contentEnd
        self.position = min(max(0, position), limit)
    }

    /// The character here, or nil on the stop at the end of a line.
    var character: Character? {
        guard position < limit else { return nil }
        let ch = buffer.character(at: position)
        return ch == "\n" ? nil : ch
    }

    var isAtLineEnd: Bool { character == nil }
    var isAtLineStart: Bool { position == 0 || buffer.character(at: position - 1) == "\n" }
    var isOnEmptyLine: Bool { isAtLineEnd && isAtLineStart }

    var isWhite: Bool { character == " " || character == "\t" }

    mutating func forward() -> Step {
        if position >= limit { return .edge }
        if character == nil {
            position += 1
            return .line
        }
        position = buffer.nextGrapheme(after: position)
        return isAtLineEnd ? .lineEnd : .character
    }

    mutating func backward() -> Step {
        if position == 0 { return .edge }
        if isAtLineStart {
            position -= 1
            return .line
        }
        position = buffer.graphemeStart(before: position)
        return .character
    }

    /// `forward`, but a non-empty line's end is not a place to stop (vim's `incl`).
    @discardableResult
    mutating func forwardSkippingLineEnd() -> Step {
        let step = forward()
        if step == .lineEnd { return forward() }
        return step
    }

    /// `backward`, but a non-empty line's end is not a place to stop (vim's `decl`).
    @discardableResult
    mutating func backwardSkippingLineEnd() -> Step {
        let step = backward()
        if step == .line, !isAtLineStart { return backward() }
        return step
    }

    // MARK: Words

    enum WordClass {
        case blank
        case keyword
        case other
    }

    func wordClass(big: Bool) -> WordClass {
        guard character != nil else { return .blank }
        switch buffer.charClass(at: position) {
        case .whitespace, .newline: return .blank
        case .keyword: return big ? .other : .keyword
        case .other: return .other
        }
    }

    /// `w` / `W`. An empty line is a word. With `stopsAtLineEnd` (operators) the
    /// last word moved over ends at its line's end, so `dw` keeps the line break.
    mutating func nextWord(count: Int, big: Bool, stopsAtLineEnd: Bool) -> Bool {
        for remaining in stride(from: count - 1, through: 0, by: -1) {
            let start = wordClass(big: big)
            let onLastLine = isOnLastLine
            var step = forward()
            if step == .edge || (step != .character && onLastLine) { return false }
            if step != .character, stopsAtLineEnd, remaining == 0 { return true }
            if start != .blank {
                while wordClass(big: big) == start {
                    step = forward()
                    if step == .edge || (step != .character && stopsAtLineEnd && remaining == 0) { return true }
                }
            }
            while wordClass(big: big) == .blank {
                if isOnEmptyLine { break }
                let last = isOnLastLine
                step = forward()
                if step == .edge || (step != .character && last) { return true }
                if step == .lineEnd, stopsAtLineEnd, remaining == 0 { return true }
            }
        }
        return true
    }

    /// `e` / `E`. With `stays` (`cw`, `iw`) a word that ends here counts.
    mutating func wordEnd(count: Int, big: Bool, stays: Bool = false, stopsOnEmptyLine: Bool = false) -> Bool {
        var stays = stays
        for _ in 0..<count {
            let start = wordClass(big: big)
            if forward() == .edge { return false }
            if start != .blank, wordClass(big: big) == start {
                if !skipForward(start, big: big) { return false }
            } else if !stays || start == .blank {
                var stopped = false
                while wordClass(big: big) == .blank {
                    if stopsOnEmptyLine, isOnEmptyLine {
                        stopped = true
                        break
                    }
                    if forward() == .edge { return false }
                }
                if stopped {
                    stays = false
                    continue
                }
                if !skipForward(wordClass(big: big), big: big) { return false }
            }
            _ = backward()
            stays = false
        }
        return true
    }

    /// `b` / `B`.
    mutating func previousWord(count: Int, big: Bool) -> Bool {
        for _ in 0..<count {
            if backward() == .edge { return false }
            var onEmptyLine = false
            while wordClass(big: big) == .blank {
                if isOnEmptyLine {
                    onEmptyLine = true
                    break
                }
                if backward() == .edge { return true }
            }
            if onEmptyLine { continue }
            let word = wordClass(big: big)
            while wordClass(big: big) == word {
                if backward() == .edge { return true }
            }
            _ = forward()
        }
        return true
    }

    /// `ge` / `gE`.
    mutating func previousWordEnd(count: Int, big: Bool) -> Bool {
        for _ in 0..<count {
            let start = wordClass(big: big)
            if backward() == .edge { return false }
            if start != .blank {
                while wordClass(big: big) == start {
                    if backward() == .edge { return true }
                }
            }
            while wordClass(big: big) == .blank {
                if isOnEmptyLine { break }
                if backward() == .edge { return true }
            }
        }
        return true
    }

    /// Back to the start of the word or blank run here, within the line.
    mutating func startOfRun(big: Bool) {
        let run = wordClass(big: big)
        while !isAtLineStart {
            _ = backward()
            if wordClass(big: big) != run {
                _ = forward()
                return
            }
        }
    }

    private mutating func skipForward(_ run: WordClass, big: Bool) -> Bool {
        while wordClass(big: big) == run {
            if forward() == .edge { return false }
        }
        return true
    }

    private var isOnLastLine: Bool {
        buffer.lineIndex(containing: position) >= buffer.lastLine
    }

    // MARK: Sentences

    private static let enders: Set<Character> = [".", "!", "?"]
    private static let closers: Set<Character> = [")", "]", "\"", "'"]

    /// `)` and `(`. A sentence also ends at an empty line. False when there is no
    /// sentence that way; the position may still have moved to the edge.
    mutating func sentence(count: Int, forward goesForward: Bool) -> Bool {
        var at = self
        func advance(_ stepper: inout TextStepper) -> Step {
            goesForward ? stepper.forwardSkippingLineEnd() : stepper.backwardSkippingLineEnd()
        }
        var remaining = count
        while remaining > 0 {
            remaining -= 1
            let previous = at.position
            var found = false
            var atEdge = false
            if at.isAtLineEnd {
                repeat {
                    if advance(&at) == .edge { break }
                } while at.isAtLineEnd
                found = goesForward
            } else if !goesForward {
                at.backwardSkippingLineEnd()
            }

            if !found {
                // Back to the last character that is neither blank nor sentence punctuation.
                var sawEnder = false
                while let ch = at.character, ch == " " || ch == "\t" || Self.enders.contains(ch) || Self.closers.contains(ch) {
                    var before = at
                    if before.backwardSkippingLineEnd() == .edge || (goesForward && before.isOnEmptyLine) { break }
                    if sawEnder { break }
                    if Self.enders.contains(ch) { sawEnder = true }
                    if Self.closers.contains(ch) {
                        guard let next = before.character, Self.enders.contains(next) || Self.closers.contains(next) else { break }
                    }
                    at = before
                }
                let startLine = buffer.lineIndex(containing: at.position)
                while true {
                    guard let ch = at.character else {
                        let line = buffer.lineIndex(containing: at.position)
                        if !goesForward, line != startLine, line < buffer.lastLine {
                            at.position = buffer.line(line + 1).start
                        }
                        break
                    }
                    if Self.enders.contains(ch) {
                        var after = at
                        var step = after.forward()
                        while step != .edge, let next = after.character, Self.closers.contains(next) {
                            step = after.forward()
                        }
                        if step == .edge || after.isAtLineEnd || after.isWhite {
                            at = after
                            if at.isAtLineEnd { _ = at.forward() }
                            break
                        }
                    }
                    if advance(&at) == .edge {
                        if remaining > 0 { return false }
                        atEdge = true
                        break
                    }
                }
            }
            while !atEdge, at.isWhite {
                if at.forwardSkippingLineEnd() == .edge { break }
            }
            if at.position == previous {
                if advance(&at) == .edge {
                    if remaining > 0 { return false }
                    break
                }
                remaining += 1
            }
        }
        self = at
        return true
    }

    /// Back to the first blank of the run just before here.
    mutating func firstBlankBefore() {
        while backwardSkippingLineEnd() != .edge {
            if !isWhite {
                forwardSkippingLineEnd()
                return
            }
        }
    }
}

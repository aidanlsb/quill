/// What Enter, `o`, and `O` carry onto a new line: the indentation and, in a
/// markdown list or blockquote, the marker. Text only; no markdown parser.
public struct LineContinuation: Equatable, Sendable {
    /// Text to put at the start of the new line below.
    public var below: String
    /// Text to put at the start of the new line above (`O`). Ordered lists keep the number.
    public var above: String
    /// UTF-16 length of the indentation and markers on the source line.
    public var prefixLength: Int
    /// The line has a list or quote marker.
    public var hasMarker: Bool
    /// The line is only a marker (`- `, `1. `, `- [ ] `, `> `). Enter there ends the list.
    public var isEmptyItem: Bool

    /// `line` is one buffer line without its newline.
    public static func parse(_ line: String) -> LineContinuation {
        let units = Array(line.utf16)
        var i = 0
        func at(_ k: Int) -> UInt16? { k < units.count ? units[k] : nil }
        let space: UInt16 = 0x20
        let tab: UInt16 = 0x09
        while let u = at(i), u == space || u == tab { i += 1 }
        let indent = String(decoding: units[0..<i], as: UTF16.self)
        var below = indent
        var above = indent
        var hasMarker = false

        // Blockquote markers: `>` or `> `, possibly nested.
        while at(i) == 0x3E {
            hasMarker = true
            i += 1
            if at(i) == space { i += 1 }
            below += "> "
            above += "> "
        }

        // Bullet: `-`, `*`, `+` then a space.
        if let u = at(i), u == 0x2D || u == 0x2A || u == 0x2B, at(i + 1) == space {
            let bullet = String(decoding: [u], as: UTF16.self) + " "
            below += bullet
            above += bullet
            hasMarker = true
            i += 2
        } else {
            // Ordered: 1–9 digits, `.` or `)`, then a space.
            var j = i
            while let u = at(j), u >= 0x30, u <= 0x39, j - i < 9 { j += 1 }
            if j > i, let delimiter = at(j), delimiter == 0x2E || delimiter == 0x29, at(j + 1) == space,
               let number = Int(String(decoding: units[i..<j], as: UTF16.self)) {
                let mark = String(decoding: [delimiter], as: UTF16.self) + " "
                below += String(number + 1) + mark
                above += String(number) + mark
                hasMarker = true
                i = j + 2
            }
        }

        // Task box after a list marker: `[ ] `, `[x] `, `[X] `. The next task starts open.
        if hasMarker, at(i) == 0x5B, let mark = at(i + 1), mark == space || mark == 0x78 || mark == 0x58,
           at(i + 2) == 0x5D, at(i + 3) == space || at(i + 3) == nil {
            below += "[ ] "
            above += "[ ] "
            i = min(units.count, i + 4)
        }

        let rest = units[i...]
        let empty = rest.allSatisfy { $0 == space || $0 == tab }
        return LineContinuation(
            below: below,
            above: above,
            prefixLength: i,
            hasMarker: hasMarker,
            isEmptyItem: hasMarker && empty
        )
    }
}

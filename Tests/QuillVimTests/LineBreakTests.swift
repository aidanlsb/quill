import XCTest
@testable import QuillVim

/// Where motions, operators, and selections meet line breaks. Every expected
/// result is what Neovim 0.12 does with the same text and keys.
final class LineBreakTests: XCTestCase {
    func testWordsStopOnEmptyLinesAndLineEnds() {
        XCTAssertVim("█foo\n\nbar", keys: "w", "foo\n█\nbar")
        XCTAssertVim("foo\n\n█bar", keys: "b", "foo\n█\nbar")
        XCTAssertVim("fo█o\n\nbar", keys: "e", "foo\n\nba█r")
        XCTAssertVim("█foo\n  bar", keys: "dw", "█\n  bar")
        XCTAssertVim("foo █bar\n  baz", keys: "dw", "foo█ \n  baz")
        XCTAssertVim("█foo\n\nbar", keys: "d2w", "█bar")
        XCTAssertVim("█foo\n  bar baz", keys: "d2w", "█baz")
        XCTAssertVim("foo █bar\nbaz", keys: "cwX<Esc>", "foo █X\nbaz")
        XCTAssertVim("foo█  \nbar", keys: "dw", "fo█o\nbar")
        XCTAssertVim("█x  \nbar", keys: "yw$p", "x  x █ \nbar")
        XCTAssertVim("foo\n█\nbar", keys: "dw", "foo\n█bar")
        XCTAssertVim("a b█c\nd", keys: "2dw", "a █b")
    }

    func testExclusiveMotionsAtALineStart() {
        XCTAssertVim("fo█o\nbar\n\nbaz", keys: "d}", "f█o\n\nbaz")
        XCTAssertVim("  █foo\nbar\n\nbaz", keys: "d}", "█\nbaz")
        XCTAssertVim("foo\nba█r", keys: "d{", "█r")
        XCTAssertVim("One. Tw█o\n\nthree", keys: "d)", "One. T█w\n\nthree")
        XCTAssertVim("foo\n█bar", keys: "dh", "foo\n█bar")
        XCTAssertVim("foo\n█bar", keys: "d<BS>", "foo█bar")
        XCTAssertVim("fo█o\nbar", keys: "d<Space>", "f█o\nbar")
        XCTAssertVim("fo█o\nbar", keys: "2d<Space>", "f█o\nbar")
    }

    func testMotionsAcrossLines() {
        XCTAssertVim("fo█o\nbar", keys: "<Space>", "foo\n█bar")
        XCTAssertVim("foo\n█bar", keys: "<BS>", "fo█o\nbar")
        XCTAssertVim("fo█o\n  bar", keys: "+", "foo\n  █bar")
        XCTAssertVim("  foo\nba█r", keys: "-", "  █foo\nbar")
        XCTAssertVim("  fo█o", keys: "_", "  █foo")
        XCTAssertVim("foo b█ar  ", keys: "g_", "foo ba█r  ")
        XCTAssertVim("fo█o\n  bar", keys: "<CR>", "foo\n  █bar")
        XCTAssertVim("f█(a\nb) c", keys: "%", "f(a\nb█) c")
        XCTAssertVim("█foo(a\nb) c", keys: "d%", "█ c")
    }

    func testOperatorsLeaveTheCaretWhereVimDoes() {
        XCTAssertVim("foo b█ar", keys: "yb", "foo █bar")
        XCTAssertVim("foo\nba█r", keys: "yk", "fo█o\nbar")
        XCTAssertVim("fo█o\nbar", keys: "yj", "fo█o\nbar")
        XCTAssertVim("fo█o\nbar", keys: "yy", "fo█o\nbar")
        XCTAssertVim("foo b█ar", keys: "yiw", "foo █bar")
        XCTAssertVim("foo █bar\n   ", keys: "jdk", "█")
    }

    func testCounts() {
        XCTAssertVim("█a\nb\nc\nd\ne", keys: "2D", "█c\nd\ne")
        XCTAssertVim("█a b c d e", keys: "2dw.", "█e")
        XCTAssertVim("█a", keys: "3ox<Esc>", "a\nx\nx\n█x")
        XCTAssertVim("█a", keys: "2Ox<Esc>", "x\n█x\na")
        XCTAssertVim("█a b c d", keys: "dw2.", "█d")
        XCTAssertVim("█abc", keys: "5rx", "█abc")
        XCTAssertVim("a\n█b", keys: "2dd", "a\n█b")
        XCTAssertVim("█a", keys: "2ix<Esc>ccy<Esc>", "█y")
        XCTAssertVim("█abcd", keys: "xxx2u", "█bcd")
    }

    func testVisualModeReachesLineBreaks() {
        XCTAssertVim("f█oo\nbar", keys: "v$d", "f█bar")
        XCTAssertVim("f█oo\nbar", keys: "v$y", "f█oo\nbar")
        XCTAssertVim("█foo\nbar\nbaz", keys: "vjd", "█ar\nbaz")
        XCTAssertVim("█foo bar", keys: "vfbd", "█ar")
        XCTAssertVim("█foo bar baz", keys: "v/baz<CR>d", "█az")
        XCTAssertVim("a█bc", keys: "vlod", "█a")
        XCTAssertVim("a█b\ncd", keys: "vjrx", "a█x\nxx")
        XCTAssertVim("a█b\ncd\nef", keys: "VjJ", "ab█ cd\nef")
        XCTAssertVim("fo█o\nbar", keys: "vVd", "█bar")
        XCTAssertVim("a█B c", keys: "viwU", "█AB c")
        XCTAssertVim("fo█o b", keys: "vD", "█")
        XCTAssertVim("█foo bar baz", keys: "vawawd", "█baz")
    }

    func testPutOverASelection() {
        XCTAssertVim("█foo bar", keys: "ywwviwp", "foo foo█ ")
        XCTAssertVim("█foo\nbar", keys: "yyjVp", "foo\n█foo")
        XCTAssertVim("█foo\na bar c", keys: "yyjwviwp", "foo\na \n█foo\n c")
        XCTAssertVim("█foo\nbar\nbaz", keys: "ywjVp", "foo\n█foo\nbaz")
    }

    func testJoins() {
        XCTAssertVim("foo█\n   bar", keys: "J", "foo█ bar")
        XCTAssertVim("foo █\nbar", keys: "J", "foo █bar")
        XCTAssertVim("foo█(\n)", keys: "J", "foo(█)")
        XCTAssertVim("█foo\n\nbar", keys: "3J", "foo█ bar")
        XCTAssertVim("foo█\n  bar", keys: "gJ", "foo█  bar")
    }

    func testLineBreakEdits() {
        XCTAssertVim("fo█o bar", keys: "r<CR>", "fo\n█ bar")
        XCTAssertVim("fo█o\nbar", keys: "S<Esc>", "█\nbar")
        XCTAssertVim("foo\nb█ar", keys: "S<Esc>", "foo\n█\n")
        XCTAssertVim("foo\n█bar", keys: "X", "foo\n█bar")
        XCTAssertVim("fo█o", keys: "X", "f█o")
        XCTAssertVim("█foo\nbar", keys: "ylp", "f█foo\nbar")
        XCTAssertVim("█a\nb c", keys: "v$yjp", "a\nb█a\n c")
    }

    func testCaseOperators() {
        XCTAssertVim("foo b█ar", keys: "gUiw", "foo █BAR")
        XCTAssertVim("fo█o\nbar", keys: "gUU", "█FOO\nbar")
        XCTAssertVim("F█OO\nBAR", keys: "guj", "f█oo\nbar")
        XCTAssertVim("f█oO", keys: "g~~", "█FOo")
    }

    func testFind() {
        XCTAssertVim("█axbxcx", keys: "tx;", "ax█bxcx")
        XCTAssertVim("█axb", keys: "tx", "█axb")
        XCTAssertVim("a█b", keys: "dTa", "a█b")
        XCTAssertVim("█ab", keys: "dtb", "█b")
    }

    func testSentencesAndParagraphs() {
        XCTAssertVim("One. █Two\nthree. Four", keys: ")", "One. Two\nthree. █Four")
        XCTAssertVim("One.\n\n█Two", keys: "(", "One.\n█\nTwo")
        XCTAssertVim("One. T█wo. Three", keys: "dis", "One. █ Three")
        XCTAssertVim("One. T█wo. Three", keys: "das", "One. █Three")
        XCTAssertVim("a\n  \nb█b\n\nc", keys: "dap", "a\n  \n█c")
        XCTAssertVim("a█a\nb", keys: "}", "aa\n█b")
        XCTAssertVim("a\n\nb█b", keys: "2{", "█a\n\nbb")
    }

    func testInsertModeDeletesBackward() {
        XCTAssertVim("foo bar█", keys: "A<C-w>", "foo █")
        XCTAssertVim("foo bar  █", keys: "A<C-w>", "foo █")
        XCTAssertVim("foo\n█bar", keys: "i<C-w>", "foo█bar")
        XCTAssertVim("  foo bar█", keys: "A<C-u>", "  █")
    }

    func testAFailedCommandDropsItsCount() {
        XCTAssertVim("█a b c d", keys: "3udw", "█b c d")
    }

    func testChangeLineKeepsIndentation() {
        XCTAssertVim("  - on█e\ntwo", keys: "ccx<Esc>", "  █x\ntwo")
    }
}

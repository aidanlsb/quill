import XCTest
@testable import QuillVim

final class LineContinuationTests: XCTestCase {
    func testParseMarkers() {
        let bullet = LineContinuation.parse("- item")
        XCTAssertEqual(bullet.below, "- ")
        XCTAssertEqual(bullet.prefixLength, 2)
        XCTAssertTrue(bullet.hasMarker)
        XCTAssertFalse(bullet.isEmptyItem)

        let ordered = LineContinuation.parse("  9) item")
        XCTAssertEqual(ordered.below, "  10) ")
        XCTAssertEqual(ordered.above, "  9) ")

        let task = LineContinuation.parse("* [X] done")
        XCTAssertEqual(task.below, "* [ ] ")
        XCTAssertEqual(task.prefixLength, 6)

        let quote = LineContinuation.parse("> > - nested")
        XCTAssertEqual(quote.below, "> > - ")

        XCTAssertTrue(LineContinuation.parse("- ").isEmptyItem)
        XCTAssertTrue(LineContinuation.parse("1. ").isEmptyItem)
        XCTAssertTrue(LineContinuation.parse("- [ ] ").isEmptyItem)
        XCTAssertTrue(LineContinuation.parse(">").isEmptyItem)
    }

    func testParseLeavesNonListsAlone() {
        for line in ["-not a list", "**bold** start", "12345678901. too long", "plain", "#heading"] {
            let parsed = LineContinuation.parse(line)
            XCTAssertFalse(parsed.hasMarker, line)
            XCTAssertEqual(parsed.below, "", line)
        }
        let indented = LineContinuation.parse("\t  code")
        XCTAssertFalse(indented.hasMarker)
        XCTAssertEqual(indented.below, "\t  ")
        XCTAssertEqual(indented.prefixLength, 3)
    }

    func testEnterContinuesLists() {
        XCTAssertVim("- on█e", keys: "A<CR>two<Esc>", "- one\n- tw█o")
        XCTAssertVim("1. on█e", keys: "A<CR>two<Esc>", "1. one\n2. tw█o")
        XCTAssertVim("- [x] don█e", keys: "A<CR>next<Esc>", "- [x] done\n- [ ] nex█t")
        XCTAssertVim("  - su█b", keys: "A<CR>x<Esc>", "  - sub\n  - █x")
        XCTAssertVim("> quo█te", keys: "A<CR>x<Esc>", "> quote\n> █x")
    }

    func testEnterOnEmptyItemEndsTheList() {
        XCTAssertVim("- on█e", keys: "A<CR><CR>after<Esc>", "- one\nafte█r")
        // Like `A<CR><Esc>` on any last line, Escape keeps the emptied line.
        XCTAssertVim("1. on█e", keys: "A<CR><CR><Esc>", "1. one\n█\n")
    }

    func testEnterKeepsIndentation() {
        XCTAssertVim("    co█de", keys: "A<CR>x<Esc>", "    code\n    █x")
        XCTAssertVim("hel█lo", keys: "A<CR>x<Esc>", "hello\n█x")
    }

    func testEnterBeforeTheMarkerIsPlain() {
        XCTAssertVim("█- item", keys: "i<CR><Esc>", "\n█- item")
        XCTAssertVim("- one █two", keys: "i<CR><Esc>", "- one \n-█ two")
    }

    func testOpenLineContinuesLists() {
        XCTAssertVim("- on█e", keys: "otwo<Esc>", "- one\n- tw█o")
        XCTAssertVim("- on█e\nend", keys: "otwo<Esc>", "- one\n- tw█o\nend")
        XCTAssertVim("2. tw█o", keys: "Oone<Esc>", "2. on█e\n2. two")
        XCTAssertVim("  in█dented", keys: "ox<Esc>", "  indented\n  █x")
        XCTAssertVim("pl█ain\nnext", keys: "ox<Esc>", "plain\n█x\nnext")
    }

    func testContinuationUndoesInOneStep() {
        let engine = vim("- on█e", keys: "A<CR>two<Esc>u")
        XCTAssertEqual(engine.text, "- one")
    }

    func testDirectoryListingsDoNotContinue() {
        let engine = Engine(text: "  - notes.md")
        engine.continuesLines = false
        engine.type("A<CR>x<Esc>")
        XCTAssertEqual(engine.text, "  - notes.md\nx")
        engine.type("ox<Esc>")
        XCTAssertEqual(engine.text, "  - notes.md\nx\nx")
    }
}

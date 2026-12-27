import XCTest
import BigBangCore

final class NoteInputTests: XCTestCase {
    private func check(_ raw: String, _ expected: String, line: UInt = #line) {
        let cleaned = NoteInput.modelText(raw)
        XCTAssertEqual(Array(cleaned.utf8), Array(expected.utf8), line: line)
        XCTAssertEqual(NoteInput.hasContent(raw), !expected.isEmpty, line: line)
        XCTAssertTrue(NoteInput.modelText(cleaned).utf8.elementsEqual(expected.utf8), line: line)
    }

    func testPastedProseKeepsParagraphsAndRemovesCopyArtifactsThroughout() {
        check("\u{FEFF} \r\n\t一\u{200B}二\u{FFFC}\u{00AD}三 \r\n  \n\t\r\n\n四\u{2060}五\u{0}\u{7F} \t", "一二三\n\n四五")
        check("\u{3000}Alpha\u{A0}beta\u{202F}kg \rline\u{85}two\u{2028}three\n\n\n\nend\u{3000}", "Alpha beta kg\nline\ntwo\nthree\n\nend")
        check("one\n\u{200B} \n\u{FEFF}\n\u{FFFC}\ntwo", "one\n\ntwo")
        check(" \u{1B}[1;31mError\u{1B}[0m at 10:00 ", "Error at 10:00")
        check("start\u{1B}[31", "start[31")
        let osc = "\u{1B}]8;;"
        check(osc + "https://example.com\u{7}label" + osc + "\u{7}", "label")
        check(osc + "file:///tmp/test\u{1B}\\file" + osc + "\u{1B}\\", "file")
        check(osc + "unfinished\nnext line", "]8;;unfinished\nnext line")
    }

    func testInvisibleInputCannotSubmit() {
        for noise in ["", " \t\r\n\u{A0}", "\u{FEFF}\u{00AD}\u{200B}\u{2060}\u{FFFC}",
                      "\u{0}\u{7}\u{7F}\u{80}", "\u{200C}\u{200D}\u{FE0F}", "\u{1B}[0m"] {
            check(noise, "")
        }
    }

    func testFormattingAndUnicodeAreNotFolded() {
        let text = "👩🏽‍💻 👨‍👩‍👧‍👦 🏳️‍🌈 1️⃣ می\u{200C}خواهم e\u{301} é  Ａ"
        check(" \n" + text + "\n  ", text)
        check("\u{A0}\u{301}", "\u{301}")
        check("  title  \nsecond \n \n  - item\n\t- subitem\nA\tB   C    ", "title  \nsecond\n\n  - item\n\t- subitem\nA\tB   C")
        check("    if ready:\n        run()\n", "    if ready:\n        run()")
        check("hello    world  ", "hello    world")
        let excerpt = "  if ok:\n    run()\n  done()"
        check(excerpt, excerpt)
        let columns = "\tB\tC\n1\t2\t"
        check(columns, columns)
        check(" \tB\tC \r\n1\t2\t  \n", columns)
        check("Title\n\t\n\t\n\nBody", "Title\n\nBody")
        check("let x = \"\\n\\u{0}\"", "let x = \"\\n\\u{0}\"")
    }

    func testCodeSpanAndClosingFenceDoNotSuppressCleanupOfFollowingText() {
        check("```value```\n\n\ntext\u{200B} \n", "```value```\n\ntext")
        check(" \u{301}```js\nHello\u{200B}\n\n\nEnd ", "\u{301}```js\nHello\n\nEnd")
        let code = "```swift\n    a  \n\n\nb\n  ```"
        check(code + "\u{200B} \n\n\ntext\u{200B} \n", code + "\n\ntext")
    }

    func testEmptyTabSeparatedRowsPreserveColumnPositions() {
        let table = "\tB\tC\n\t\t\n1\t2\t"
        check(table, table)
        let padded = "\t\t\n\t\t\n" + table + "\n\t\t"
        check(padded, padded)
        check("\t\t\n\t\u{200B}\t\n\t\t", "")
        check("```swift\t\n```\t\n\t", "```swift\n```")
    }

    func testIndentationUsesCleanedContinuationAndLiteralFenceMarkers() {
        check("  if example:\n\u{200B}    run()\n  else:\n    reset()", "  if example:\n    run()\n  else:\n    reset()")
        for indent in ["    ", "\t"] {
            let code = "```text\n" + indent + "```\n    a  \n\n\nb\n```"
            check(code + "\n\n\nend  ", code + "\n\nend")
            let snippet = indent + "```swift\nvalue\n" + indent + "```"
            check(snippet + "\n\n\nend  ", snippet + "\n\nend")
        }
        let nested = "- item\n\n    ```swift\n    a  \n    ```"
        check(nested + "\n\n\nend  ", nested + "\n\nend")
    }

    func testFencedCodeKeepsInternalBlankLinesAndLiteralWhitespace() {
        for marker in ["````", "~~~"] {
            let block = marker + "swift\n    let a = 1  \n\n\t\n\n```\n  a\n" + marker
            check(" \n" + block + "\n\n \n\nafter  ", block + "\n\nafter")
        }
        check("```text\na  \n\n\nb\n```\n", "```text\na  \n\n\nb\n```")
    }
}

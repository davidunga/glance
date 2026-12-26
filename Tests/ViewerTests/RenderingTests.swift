import Foundation
import JavaScriptCore
import Testing
@testable import vu

private func md(_ s: String) -> String { MarkdownRenderer.render(s) }

@Suite struct EmbeddedHTML {
    @Test(arguments: [
        "<script>alert(1)</script>", "<img src=x onerror=alert(1)>", "<svg onload=alert(1)>",
        "<iframe src=\"https://example.com\"></iframe>", "<style>*{display:none}</style>",
        "<a href=\"javascript:alert(1)\">x</a>", "<a href=\"java&#10;script:alert(1)\">x</a>",
        "<a href=' &#x6A;avascript:alert(1)'>x</a>", "<base href=\"https://example.com\">",
        "<meta http-equiv=refresh content=\"0;url=https://example.com\">",
        "<form action=\"https://example.com\"><input></form>", "<object data=x></object>",
        "<b style=\"background:url(https://example.com)\">x</b>", "<b onclick=\"x()\">x</b>",
        "<<b>script>alert(1)</script>", "<b\u{0}><script>", "<img src=\"x\" alt=\"\"onerror=\"y\">",
    ])
    func isInert(_ html: String) {
        for out in [md(html), md("text " + html)] {
            let tags = out.matches(of: #/<\/?([a-zA-Z][a-zA-Z0-9]*)[^>]*>/#)
            for tag in tags {
                #expect(!["script", "svg", "iframe", "style", "base", "meta", "form", "input", "object"]
                    .contains(tag.1.lowercased()), "\(out)")
                #expect(!tag.0.contains(#/\son[a-z]+\s*=|style=|href="\s*java/#.ignoresCase()), "\(out)")
            }
        }
    }

    @Test func usefulTagsSurvive() {
        #expect(md("Press <kbd>⌘</kbd>").contains("<kbd>⌘</kbd>"))
        #expect(md("<p align=\"center\">\nhi &nbsp; there\n</p>").contains("<p align=\"center\">\nhi &nbsp; there"))
        #expect(md("a <!-- hidden --> b") == "<p>a  b</p>\n")
        #expect(md("<picture><source srcset=\"d.png\"><img src=\"a.png\" width=\"96\"></picture>")
            .contains("<img src=\"a.png\" alt=\"\" width=\"96\">"))
    }

    @Test func altAndTitleAreEscapedText() {
        let out = md("![A `\"quoted\"` **bold** <b onclick=x>](f.png \"t\\\"q\")")
        #expect(out.contains("alt=\"A `&quot;quoted&quot;` bold &lt;b onclick=x&gt;\""), "\(out)")
        #expect(out.contains("title=\"t&quot;q\""), "\(out)")
    }

    @Test func markdownLinkSchemes() {
        #expect(!md("[x](javascript:alert(1))").contains("href"))
        #expect(!md("[x](data:text/html,hi)").contains("href"))
        #expect(md("[x](https://example.com?a=1&b=2)").contains("href=\"https://example.com?a=1&amp;b=2\""))
        #expect(!md("![x](javascript:alert(1))").contains("<img"))
    }

    @Test func linesStartingWithAtSurvive() {
        #expect(md("@someone please check\n\nafter").contains("@someone please check"))
    }

    @Test func combiningMarkCannotHideATag() {
        #expect(!HTML.escape("<\u{0301}script>").unicodeScalars.contains("<"))
    }
}

@Suite struct Anchors {
    @Test func uniqueAndMultilingual() {
        let out = md("# Details\n# Details\n# Details-1\n# שלום עולם\n# `code` & *more*\n# !!!\n")
        let ids = out.matches(of: #/id="([^"]*)"/#).map { String($0.1) }
        #expect(ids == ["details", "details-1", "details-1-1", "שלום-עולם", "code--more", "section"])
    }
}

@Suite struct Tables {
    private func parse(_ s: String) -> [[String]] { CsvRenderer.parse(s, separator: ",") }

    @Test func fixtures() throws {
        let csv = CsvRenderer.parse(try fixtureText("table.csv"), separator: ",")
        #expect(csv == [["name", "description", "count"], ["A", "alpha, beta", "1"],
                        ["B", "line one\r\nline two", "2"], ["C", "say \"hi\"", ""], ["", "", ""]])
        let tsv = CsvRenderer.parse(try fixtureText("table.tsv"), separator: "\t")
        #expect(tsv == [["key", "value"], ["first", "1"], ["second", "2"]])
    }

    @Test(arguments: ["\n", "\r", "\r\n"]) func lineEndings(_ eol: String) {
        #expect(parse(["a,b", "1,2", "", ",", "3,"].joined(separator: eol)) ==
                [["a", "b"], ["1", "2"], ["", ""], ["3", ""]])
        #expect(parse("a,b" + eol + "1,2" + eol).count == 2)
    }

    @Test func quoting() {
        #expect(parse("\"\"\nx") == [[""], ["x"]])
        #expect(parse("5\" pipe,b\nc,d") == [["5\" pipe", "b"], ["c", "d"]])
        #expect(parse("") == [])
    }

    @Test func rowsArePaddedToTheWidest() {
        let out = CsvRenderer.render("a\n1,2,3", url: URL(fileURLWithPath: "/t.csv"))
        #expect(out.components(separatedBy: "<th>").count == 4)
        #expect(out.components(separatedBy: "<td>").count == 4)
    }
}

@Suite struct Kinds {
    @Test func byName() {
        func kind(_ n: String) -> FileKind { .of(URL(fileURLWithPath: "/x/" + n)) }
        #expect(kind("a.txt") == .plainText)
        #expect(kind("CMakeLists.txt") == .code(language: "cmake"))
        #expect(kind("a.json") == .json)
        #expect(kind("a.TSV") == .table)
        #expect(kind("README") == .markdown)
        #expect(kind("Makefile") == .code(language: "makefile"))
    }

    @Test func plainTextIsLiteral() throws {
        let out = DocumentRenderer.render(try fixtureText("literal.txt"), url: URL(fileURLWithPath: "/literal.txt"))
        #expect(out.contains("# This is plain text\n\n**keep both asterisks**  &amp;  &lt;tag&gt;\n    indentation\n"))
    }

    /// Languages the bundled highlight.js lacks must fall back to plain text,
    /// and the common ones must really be there.
    @Test func highlightingCoverage() throws {
        let js = try #require(JSContext())
        js.evaluateScript(try String(contentsOf: resources.appendingPathComponent("highlight.min.js"), encoding: .utf8))
        for name in ["swift", "python", "javascript", "typescript", "xml", "css", "bash", "json", "yaml", "toml",
                     "c", "cpp", "rust", "go", "java", "kotlin", "ruby", "sql", "makefile", "diff", "ini"] {
            #expect(js.evaluateScript("!!hljs.getLanguage('\(name)')")?.toBool() == true, "\(name)")
        }
    }
}

@Suite struct Links {
    let dir = fixtures.appendingPathComponent("A")

    @Test func decisions() {
        func d(_ s: String) -> LinkDecision { LinkPolicy.decide(s, directory: dir) }
        #expect(d("https://example.com/a?b#c") == .web(URL(string: "https://example.com/a?b#c")!))
        #expect(d("mailto:a@example.com") == .web(URL(string: "mailto:a@example.com")!))
        #expect(d("note.md") == .document(dir.appendingPathComponent("note.md")))
        #expect(d("note.md#part") == .document(dir.appendingPathComponent("note.md")))
        #expect(d("../B/note.md") == .document(fixtures.appendingPathComponent("B/note.md")))
        #expect(d("my%20file%20%D7%A9.md") == .document(dir.appendingPathComponent("my file ש.md")))
        #expect(d("figure.png") == .otherFile(dir.appendingPathComponent("figure.png")))
        #expect(d("/System/Applications/Calculator.app") == .otherFile(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        for bad in ["javascript:alert(1)", "java\nscript:x", "x-apple.systempreferences:", "ssh://host", "shortcuts://run",
                    "//host/share", "file://server/share/a.md", "https://", "", "  ", "data:text/html,x", "a\0.md",
                    "https://e.com/" + String(repeating: "a", count: 9000)] {
            #expect(d(bad) == .reject, "\(bad)")
        }
        #expect(LinkPolicy.decide("note.md", directory: nil) == .reject)
    }
}

@Suite struct Editors {
    let jot = URL(fileURLWithPath: "/A/Jot.app"), me = URL(fileURLWithPath: "/A/Me.app"), other = URL(fileURLWithPath: "/A/O.app")

    @Test func choice() {
        func c(_ configured: URL?, _ system: URL?) -> EditorChoice {
            .resolve(configured: configured, systemDefault: system, exists: { $0 != jot }, isViewer: { $0 == me })
        }
        #expect(c(other, me) == .open(other))
        #expect(c(jot, other) == .missing(jot))
        #expect(c(me, other) == .isViewer)
        #expect(c(nil, me) == EditorChoice.none)
        #expect(c(nil, nil) == EditorChoice.none)
        #expect(c(nil, other) == .open(other))
    }
}

@Suite struct CommandLineTests {
    private func run(_ args: String..., stdin: String = "") -> CLI.Result? {
        CLI.handle(["vu"] + args, stdin: { Data(stdin.utf8) })
    }

    @Test func rendering() throws {
        let ok = try #require(run("--render", fixtures.appendingPathComponent("safe.md").path))
        #expect(ok.status == 0 && ok.err.isEmpty && ok.out.contains("<strong>strong</strong>"))
        #expect(run("--render", "-", "x.txt", stdin: "# a <b>")?.out.contains("# a &lt;b&gt;") == true)
        for bad in [run("--render"), run("--render", "/nope/x.md"), run("--render", "a", "b"),
                    run("--render", fixtures.appendingPathComponent("invalid-utf8.txt").path)] {
            let bad = try #require(bad)
            #expect(bad.status != 0 && bad.out.isEmpty && !bad.err.isEmpty)
        }
        #expect(run() == nil)
        #expect(run("/some/file.md") == nil)
    }
}

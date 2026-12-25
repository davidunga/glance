import Foundation
import Markdown

enum MarkdownRenderer {
    static func render(_ source: String, images: ImageResolver = PassthroughImages()) -> String {
        let document = Document(parsing: source, options: [.parseBlockDirectives])
        var visitor = HTMLVisitor(images: images)
        return visitor.visit(document)
    }
}

// MARK: - Raw source

/// "Show as Raw": the file's bytes as they are on disk — no markdown
/// rendering, no syntax highlighting, no reflowing. Long lines scroll
/// horizontally rather than wrapping, so the text matches what an editor
/// would show.
enum RawRenderer {
    static func render(_ source: String) -> String {
        """
        <style>
        /* Inherits `max-width` from the page stylesheet, so raw view follows
           the View ▸ Page Width setting like the rendered view does. */
        main { margin: 24px auto !important; }
        pre.glance-raw {
            margin: 0;
            padding: 0;
            background: transparent;
            border-radius: 0;
            overflow-x: auto;
        }
        pre.glance-raw code { font-size: 0.92em; }
        </style>
        <pre class="glance-raw"><code class="no-highlight">\(HTML.escape(source))</code></pre>
        """
    }
}

/// A .txt file is shown as typed: every character, space and line break.
/// Unlike raw view, long lines wrap.
enum PlainTextRenderer {
    static func render(_ source: String) -> String {
        """
        <style>
        main { margin: 24px auto !important; }
        pre.glance-text {
            margin: 0;
            padding: 0;
            background: transparent;
            border-radius: 0;
            white-space: pre-wrap;
            overflow-wrap: anywhere;
        }
        </style>
        <pre class="glance-text"><code class="no-highlight">\(HTML.escape(source))</code></pre>
        """
    }
}

// MARK: - JSON

enum JsonRenderer {
    static func isJsonFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "json"
    }

    static func render(_ source: String) -> String {
        // Re-serialize through JSONSerialization for consistent pretty-printing.
        let pretty: String
        if let data = source.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data),
           let formatted = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let str = String(data: formatted, encoding: .utf8) {
            pretty = str
        } else {
            pretty = source
        }
        let escaped = HTML.escape(pretty)
        return """
        <style>
        main {
            max-width: none !important;
            margin: 0 !important;
            padding: 24px 32px !important;
        }
        pre.glance-json {
            margin: 0;
            padding: 0;
            background: transparent;
            border-radius: 0;
            overflow-x: auto;
        }
        pre.glance-json code { font-size: 0.92em; }
        </style>
        <pre class="glance-json"><code class="language-json">\(escaped)</code></pre>
        """
    }
}

// MARK: - CSV

enum CsvRenderer {
    static func isCsvFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "csv" || ext == "tsv"
    }

    static func render(_ source: String, url: URL) -> String {
        let separator: Unicode.Scalar = url.pathExtension.lowercased() == "tsv" ? "\t" : ","
        let rows = parse(source, separator: separator)
        guard let header = rows.first else { return "<p>Empty file.</p>" }
        let columns = rows.map(\.count).max() ?? 0
        let body = rows.dropFirst()

        var html = """
        <style>
        main {
            max-width: none !important;
            margin: 0 !important;
            padding: 24px 32px !important;
        }
        table.csv { width: 100%; }
        table.csv th, table.csv td {
            white-space: pre;
            max-width: 400px;
            overflow: hidden;
            text-overflow: ellipsis;
        }
        </style>
        <table class="csv"><thead><tr>
        """
        func cells(_ row: [String], _ tag: String) -> String {
            // Pad short rows, header included, to a rectangle.
            (row + Array(repeating: "", count: columns - row.count))
                .map { "<\(tag)>\(HTML.escape($0))</\(tag)>" }.joined()
        }
        html += cells(header, "th") + "</tr></thead><tbody>"
        for row in body { html += "<tr>\(cells(row, "td"))</tr>" }
        html += "</tbody></table>"
        return html
    }

    /// Minimal RFC-4180 parser. Works on scalars because Swift treats CRLF as
    /// a single Character, equal to neither CR nor LF.
    ///
    /// Records end at CRLF, LF or CR outside quotes. A completely blank line
    /// is skipped; a line of empty fields (`,,` or `""`) is a record. A quote
    /// only opens a quoted field at the field's start.
    static func parse(_ source: String, separator: Unicode.Scalar) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var wasQuoted = false
        let s = source.unicodeScalars
        var i = s.startIndex

        func endRecord() {
            if !row.isEmpty || !field.isEmpty || wasQuoted {
                row.append(String(field))
                rows.append(row)
            }
            row = []
            field = .init()
            wasQuoted = false
        }

        while i < s.endIndex {
            let c = s[i]
            let next = s.index(after: i)
            i = next
            if inQuotes {
                if c != "\"" {
                    field.append(c)
                } else if next < s.endIndex, s[next] == "\"" {
                    field.append(c)
                    i = s.index(after: next)
                } else {
                    inQuotes = false
                }
            } else if c == "\"", field.isEmpty, !wasQuoted {
                inQuotes = true
                wasQuoted = true
            } else if c == separator {
                row.append(String(field))
                field = .init()
                wasQuoted = false
            } else if c == "\r" || c == "\n" {
                if c == "\r", next < s.endIndex, s[next] == "\n" { i = s.index(after: next) }
                endRecord()
            } else {
                field.append(c)
            }
        }
        endRecord()
        return rows
    }
}

// MARK: - Source code

enum CodeRenderer {
    /// Files larger than this skip highlighting entirely — hljs is fast but
    /// rendering a multi-MB highlighted block in WKWebView gets sluggish.
    private static let highlightSizeLimit = 2 * 1024 * 1024

    static func isCodeFile(_ url: URL) -> Bool {
        language(for: url) != nil
    }

    static func language(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, let lang = extensionMap[ext] { return lang }
        let name = url.lastPathComponent.lowercased()
        return filenameMap[name]
    }

    static func render(_ source: String, language: String?) -> String {
        let cls: String
        if source.utf8.count > highlightSizeLimit {
            // hljs respects `no-highlight` and skips the element. The text
            // still renders in the monospace `pre` block, just without colors.
            cls = "no-highlight"
        } else if let language = language {
            cls = "language-\(language)"
        } else {
            cls = "no-highlight"
        }
        let escaped = HTML.escape(source)
        // The page's `main` element is a 720px column tuned for prose. Code
        // files want the full width, so override it with a tiny inline style
        // scoped to this page only.
        return """
        <style>
        main {
            max-width: none !important;
            margin: 0 !important;
            padding: 24px 32px !important;
        }
        pre.glance-codefile {
            margin: 0;
            padding: 0;
            background: transparent;
            border-radius: 0;
            overflow-x: auto;
        }
        pre.glance-codefile code {
            font-size: 0.92em;
        }
        </style>
        <pre class="glance-codefile"><code class="\(cls)">\(escaped)</code></pre>
        """
    }

    /// Extension → hljs language identifier. Covers the languages most likely
    /// to be opened as a viewer; hljs supports many more, but listing them
    /// all has diminishing returns.
    private static let extensionMap: [String: String] = [
        // Web
        "html": "xml", "htm": "xml", "xml": "xml", "svg": "xml",
        "css": "css", "scss": "scss", "sass": "scss", "less": "less",
        "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascript",
        "ts": "typescript", "tsx": "typescript",
        // Systems
        "c": "c", "h": "c",
        "cpp": "cpp", "cxx": "cpp", "cc": "cpp", "hpp": "cpp", "hxx": "cpp",
        "m": "objectivec", "mm": "objectivec",
        "swift": "swift",
        "rs": "rust",
        "go": "go",
        "zig": "zig",
        // JVM
        "java": "java",
        "kt": "kotlin", "kts": "kotlin",
        "scala": "scala",
        "groovy": "groovy", "gradle": "groovy",
        // Scripting
        "py": "python", "pyw": "python",
        "rb": "ruby",
        "pl": "perl",
        "lua": "lua",
        "r": "r",
        "php": "php",
        "dart": "dart",
        "jl": "julia",
        // Functional
        "hs": "haskell",
        "ml": "ocaml", "mli": "ocaml",
        "ex": "elixir", "exs": "elixir",
        "erl": "erlang",
        "clj": "clojure", "cljs": "clojure",
        "elm": "elm",
        // Shell
        "sh": "bash", "bash": "bash", "zsh": "bash", "fish": "bash",
        "ps1": "powershell",
        // Data / config
        "json": "json",
        "yaml": "yaml", "yml": "yaml",
        "toml": "toml",
        "ini": "ini", "conf": "ini", "env": "ini",
        "sql": "sql",
        // Build / tools
        "cmake": "cmake",
        "dockerfile": "dockerfile",
        "makefile": "makefile", "mk": "makefile",
        // Markup / other
        "tex": "latex",
        "diff": "diff", "patch": "diff",
        "vim": "vim",
        "proto": "protobuf",
        "graphql": "graphql", "gql": "graphql",
        "nim": "nim",
        "lisp": "lisp",
    ]

    /// Match by full filename for files that don't carry an extension.
    private static let filenameMap: [String: String] = [
        "dockerfile":     "dockerfile",
        "makefile":       "makefile",
        "rakefile":       "ruby",
        "gemfile":        "ruby",
        "podfile":        "ruby",
        "cmakelists.txt": "cmake",
    ]
}

private struct HTMLVisitor: MarkupVisitor {
    typealias Result = String

    let images: ImageResolver
    private var usedAnchors = Set<String>()

    init(images: ImageResolver) { self.images = images }

    /// GitHub-style heading anchor: lowercase, letters and digits of any
    /// script, spaces to hyphens, repeats numbered in order.
    private mutating func anchor(for title: String) -> String {
        var slug = ""
        for c in title.lowercased() {
            if c.isLetter || c.isNumber || c == "-" || c == "_" { slug.append(c) }
            else if c == " " { slug.append("-") }
        }
        if slug.isEmpty { slug = "section" }
        var candidate = slug
        var n = 0
        while !usedAnchors.insert(candidate).inserted {
            n += 1
            candidate = "\(slug)-\(n)"
        }
        return candidate
    }

    mutating func defaultVisit(_ markup: Markup) -> String {
        markup.children.map { visit($0) }.joined()
    }

    mutating func visitDocument(_ document: Document) -> String {
        document.children.map { visit($0) }.joined()
    }

    mutating func visitHeading(_ heading: Heading) -> String {
        let inner = heading.children.map { visit($0) }.joined()
        return "<h\(heading.level) id=\"\(HTML.escape(anchor(for: heading.plainText)))\">\(inner)</h\(heading.level)>\n"
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> String {
        "<p>\(paragraph.children.map { visit($0) }.joined())</p>\n"
    }

    mutating func visitText(_ text: Text) -> String {
        HTML.escape(text.string)
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> String {
        "<em>\(emphasis.children.map { visit($0) }.joined())</em>"
    }

    mutating func visitStrong(_ strong: Strong) -> String {
        "<strong>\(strong.children.map { visit($0) }.joined())</strong>"
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> String {
        "<del>\(strikethrough.children.map { visit($0) }.joined())</del>"
    }

    mutating func visitLink(_ link: Link) -> String {
        let inner = link.children.map { visit($0) }.joined()
        guard let open = HTML.link(link.destination ?? "#", title: link.title) else {
            return "<span class=\"glance-badlink\" title=\"Link not allowed\">\(inner)</span>"
        }
        return open + inner + "</a>"
    }

    mutating func visitImage(_ image: Image) -> String {
        HTML.image(source: image.source ?? "", alt: image.plainText, title: image.title, images: images)
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> String {
        "<code>\(HTML.escape(inlineCode.code))</code>"
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> String {
        let lang = codeBlock.language.map { " class=\"language-\(HTML.escape($0))\"" } ?? ""
        return "<pre><code\(lang)>\(HTML.escape(codeBlock.code))</code></pre>\n"
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> String {
        "<blockquote>\(blockQuote.children.map { visit($0) }.joined())</blockquote>\n"
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> String {
        let start = orderedList.startIndex == 1 ? "" : " start=\"\(orderedList.startIndex)\""
        return "<ol\(start)>\n\(orderedList.children.map { visit($0) }.joined())</ol>\n"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) -> String {
        "<ul>\n\(unorderedList.children.map { visit($0) }.joined())</ul>\n"
    }

    mutating func visitListItem(_ listItem: ListItem) -> String {
        if let checkbox = listItem.checkbox {
            let checked = checkbox == .checked ? " checked" : ""
            let inner = listItem.children.map { visit($0) }.joined()
            return "<li class=\"task\"><input type=\"checkbox\" disabled\(checked)> \(inner)</li>\n"
        }
        return "<li>\(listItem.children.map { visit($0) }.joined())</li>\n"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String {
        "<hr>\n"
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) -> String {
        "<br>"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String {
        " "
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> String {
        HTMLSanitizer.sanitize(html.rawHTML, images: images)
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> String {
        HTMLSanitizer.sanitize(inlineHTML.rawHTML, images: images)
    }

    mutating func visitTable(_ table: Table) -> String {
        var out = "<table>\n"
        out += "<thead>" + visit(table.head) + "</thead>\n"
        out += "<tbody>" + visit(table.body) + "</tbody>\n"
        out += "</table>\n"
        return out
    }

    mutating func visitTableHead(_ tableHead: Table.Head) -> String {
        "<tr>" + tableHead.children.map { visit($0) }.joined() + "</tr>"
    }

    mutating func visitTableBody(_ tableBody: Table.Body) -> String {
        tableBody.children.map { visit($0) }.joined()
    }

    mutating func visitTableRow(_ tableRow: Table.Row) -> String {
        "<tr>" + tableRow.children.map { visit($0) }.joined() + "</tr>\n"
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) -> String {
        let tag = (tableCell.parent is Table.Head) ? "th" : "td"
        let inner = tableCell.children.map { visit($0) }.joined()
        return "<\(tag)>\(inner)</\(tag)>"
    }
}

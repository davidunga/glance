import Foundation

// MARK: - Images

enum ImageBlock: String {
    case remote          = "Remote image not loaded"
    case needsPermission = "Image needs folder access"
    case missing         = "Image not found"
    case unsupported     = "Image not supported"
}

enum ImageOutcome: Equatable {
    case show(String)
    case blocked(ImageBlock)
}

/// Decides what an image reference in a document turns into. The document
/// only ever names a source; it never decides what gets loaded.
protocol ImageResolver {
    func resolve(_ source: String) -> ImageOutcome
}

/// For `--render`: there is no window to load images into, so ordinary
/// references stay as written and anything with an unexpected scheme goes.
struct PassthroughImages: ImageResolver {
    func resolve(_ source: String) -> ImageOutcome {
        if URLScheme.isInlineImage(source) { return .show(source) }
        switch URLScheme.of(source) {
        case nil, "http", "https", "file": return .show(source)
        default: return .blocked(.unsupported)
        }
    }
}

enum URLScheme {
    /// Lowercased scheme, or nil for a relative reference. Browsers ignore
    /// whitespace and control characters inside a scheme, so those are
    /// removed first and `java\nscript:` can't pass for relative.
    static func of(_ reference: String) -> String? {
        let cleaned = reference.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }
        guard let colon = cleaned.firstIndex(of: ":") else { return nil }
        let head = String(String.UnicodeScalarView(cleaned[..<colon]))
        guard head.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*$"#, options: .regularExpression) != nil
        else { return nil }
        return head.lowercased()
    }

    static func isInlineImage(_ s: String) -> Bool {
        s.range(of: #"^data:image/(png|jpeg|jpg|gif|webp);base64,[A-Za-z0-9+/=\s]*$"#,
                options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Link targets that may appear in an `href` at all. What a click then
    /// does is decided separately, by `LinkPolicy`.
    static func isSafeLink(_ s: String) -> Bool {
        switch of(s) {
        case nil, "http", "https", "mailto", "file": return true
        default: return false
        }
    }
}

// MARK: - Escaping

enum HTML {
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        // Scalars, not Characters: "<" followed by a combining mark is one
        // Character that would otherwise slip through unescaped.
        for c in s.unicodeScalars {
            switch c {
            case "&":  out += "&amp;"
            case "<":  out += "&lt;"
            case ">":  out += "&gt;"
            case "\"": out += "&quot;"
            default:   out.unicodeScalars.append(c)
            }
        }
        return out
    }

    static func image(source: String, alt: String, title: String? = nil,
                      extra: String = "", images: ImageResolver) -> String {
        let titleAttr = title.map { " title=\"\(escape($0))\"" } ?? ""
        switch images.resolve(source) {
        case .show(let url):
            return "<img src=\"\(escape(url))\" alt=\"\(escape(alt))\"\(titleAttr)\(extra)>"
        case .blocked(let why):
            let label = alt.isEmpty ? why.rawValue : "\(alt) — \(why.rawValue)"
            let button = why == .needsPermission
                ? " <button type=\"button\" class=\"glance-allow\">Allow Folder…</button>" : ""
            return "<span class=\"glance-blocked\" title=\"\(escape(source))\">\(escape(label))\(button)</span>"
        }
    }

    static func link(_ destination: String, title: String? = nil) -> String? {
        guard URLScheme.isSafeLink(destination) else { return nil }
        let titleAttr = title.map { " title=\"\(escape($0))\"" } ?? ""
        return "<a href=\"\(escape(destination))\"\(titleAttr)>"
    }
}

// MARK: - Embedded HTML

/// Turns HTML embedded in Markdown into something inert.
///
/// Nothing from the source is copied through as markup. A tag that parses
/// strictly and is on the list is written out afresh with only known
/// attributes, freshly escaped; everything else becomes visible text.
enum HTMLSanitizer {
    private static let tags: Set<String> = [
        "b", "strong", "i", "em", "u", "s", "del", "ins", "sub", "sup", "small", "mark",
        "kbd", "code", "pre", "samp", "var", "br", "hr", "p", "div", "span", "center",
        "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "details", "summary",
        "ul", "ol", "li", "dl", "dt", "dd",
        "table", "thead", "tbody", "tfoot", "tr", "th", "td", "caption", "a", "img",
    ]
    /// Wrappers whose tags add nothing here; the `<img>` inside still shows.
    private static let dropped: Set<String> = ["picture", "source"]

    static func sanitize(_ html: String, images: ImageResolver) -> String {
        let s = Array(html.unicodeScalars)
        var out = ""
        var i = 0
        while i < s.count {
            if s[i] == "<" {
                if matches(s, i, "<!--"), let end = find(s, i + 4, "-->") {
                    i = end + 3
                    continue
                }
                if let (tag, next) = parseTag(s, i), let rendered = emit(tag, images: images) {
                    out += rendered
                    i = next
                    continue
                }
                out += "&lt;"
            } else if s[i] == ">" {
                out += "&gt;"
            } else if s[i] == "&" {
                out += entityLength(s, i) == nil ? "&amp;" : "&"
            } else {
                out.unicodeScalars.append(s[i])
            }
            i += 1
        }
        return out
    }

    // MARK: Tags

    private struct Tag {
        var name: String
        var closing: Bool
        var attributes: [String: String]
    }

    private static func emit(_ tag: Tag, images: ImageResolver) -> String? {
        if dropped.contains(tag.name) { return "" }
        guard tags.contains(tag.name) else { return nil }
        if tag.closing {
            return ["br", "hr", "img"].contains(tag.name) ? "" : "</\(tag.name)>"
        }
        let a = tag.attributes
        var extra = ""
        if let v = a["align"]?.lowercased(), ["left", "right", "center", "justify"].contains(v) {
            extra += " align=\"\(v)\""
        }
        if let v = a["dir"]?.lowercased(), ["ltr", "rtl", "auto"].contains(v) { extra += " dir=\"\(v)\"" }
        if let v = a["id"] ?? (tag.name == "a" ? a["name"] : nil), !v.isEmpty, v.count <= 200 {
            extra += " id=\"\(HTML.escape(v))\""
        }
        let numeric: [String]
        switch tag.name {
        case "img":      numeric = ["width", "height"]
        case "td", "th": numeric = ["colspan", "rowspan"]
        case "ol":       numeric = ["start"]
        default:         numeric = []
        }
        for key in numeric {
            if let v = a[key], v.range(of: #"^[0-9]{1,4}%?$"#, options: .regularExpression) != nil {
                extra += " \(key)=\"\(v)\""
            }
        }
        if tag.name == "details", a["open"] != nil { extra += " open" }

        if tag.name == "img" {
            return HTML.image(source: a["src"] ?? "", alt: a["alt"] ?? "",
                              title: a["title"], extra: extra, images: images)
        }
        if let v = a["title"] { extra += " title=\"\(HTML.escape(v))\"" }
        if tag.name == "a", let href = a["href"], URLScheme.isSafeLink(href) {
            extra += " href=\"\(HTML.escape(href))\""
        }
        return "<\(tag.name)\(extra)>"
    }

    private static func parseTag(_ s: [Unicode.Scalar], _ start: Int) -> (Tag, Int)? {
        var i = start + 1
        var closing = false
        if i < s.count, s[i] == "/" { closing = true; i += 1 }
        guard i < s.count, isLetter(s[i]) else { return nil }
        let name = take(s, &i) { isLetter($0) || isDigit($0) || $0 == "-" }.lowercased()
        var attributes: [String: String] = [:]
        while true {
            let hadSpace = i < s.count && isSpace(s[i])
            while i < s.count, isSpace(s[i]) { i += 1 }
            guard i < s.count else { return nil }
            if s[i] == ">" { return (Tag(name: name, closing: closing, attributes: attributes), i + 1) }
            if s[i] == "/", i + 1 < s.count, s[i + 1] == ">" {
                return (Tag(name: name, closing: closing, attributes: attributes), i + 2)
            }
            guard hadSpace, isLetter(s[i]) else { return nil }
            let key = take(s, &i) { isLetter($0) || isDigit($0) || "-_:.".unicodeScalars.contains($0) }.lowercased()
            var j = i
            while j < s.count, isSpace(s[j]) { j += 1 }
            var value = ""
            if j < s.count, s[j] == "=" {
                i = j + 1
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count else { return nil }
                if s[i] == "\"" || s[i] == "'" {
                    let quote = s[i]
                    i += 1
                    value = take(s, &i) { $0 != quote }
                    guard i < s.count else { return nil }
                    i += 1
                } else {
                    value = take(s, &i) { !isSpace($0) && !"\"'=<>`".unicodeScalars.contains($0) }
                    guard !value.isEmpty else { return nil }
                }
            }
            if attributes[key] == nil { attributes[key] = decodeEntities(value) }
        }
    }

    // MARK: Scanning

    private static func isLetter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
    private static func isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }
    private static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }

    private static func take(_ s: [Unicode.Scalar], _ i: inout Int, while ok: (Unicode.Scalar) -> Bool) -> String {
        var out = String.UnicodeScalarView()
        while i < s.count, ok(s[i]) { out.append(s[i]); i += 1 }
        return String(out)
    }

    private static func matches(_ s: [Unicode.Scalar], _ i: Int, _ text: String) -> Bool {
        let t = Array(text.unicodeScalars)
        return i + t.count <= s.count && (0..<t.count).allSatisfy { s[i + $0] == t[$0] }
    }

    private static func find(_ s: [Unicode.Scalar], _ from: Int, _ text: String) -> Int? {
        var i = from
        while i < s.count { if matches(s, i, text) { return i }; i += 1 }
        return nil
    }

    /// Length of a well-formed character reference at `i`, if there is one.
    private static func entityLength(_ s: [Unicode.Scalar], _ i: Int) -> Int? {
        var j = i + 1
        if j < s.count, s[j] == "#" { j += 1 }
        let bodyStart = j
        while j < s.count, j - bodyStart < 32, isLetter(s[j]) || isDigit(s[j]) { j += 1 }
        guard j > bodyStart, j < s.count, s[j] == ";" else { return nil }
        return j - i + 1
    }

    /// Only the references that matter in attribute values. Anything left
    /// undecoded is escaped again on output, so it can't change meaning.
    private static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        let s = Array(value.unicodeScalars)
        let named: [String: Unicode.Scalar] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]
        var out = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            if s[i] == "&", let length = entityLength(s, i) {
                let body = String(String.UnicodeScalarView(s[(i + 1)..<(i + length - 1)]))
                var decoded = named[body]
                if body.hasPrefix("#x") || body.hasPrefix("#X") {
                    decoded = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
                } else if body.hasPrefix("#") {
                    decoded = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init)
                }
                if let decoded { out.append(decoded); i += length; continue }
            }
            out.append(s[i])
            i += 1
        }
        return String(out)
    }
}

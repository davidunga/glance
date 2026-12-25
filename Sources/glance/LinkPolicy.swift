import Foundation

/// What a click on a link in a document is allowed to do. The one place this
/// is decided; anything not recognised is refused.
enum LinkDecision: Equatable {
    /// An ordinary web or mail link, for the user's default app.
    case web(URL)
    /// A local file this viewer can show. Opened here, never launched.
    case document(URL)
    /// Some other local file: offered in Finder, never opened.
    case otherFile(URL)
    case reject
}

enum LinkPolicy {
    static let maxLength = 8192

    static func decide(_ raw: String, directory: URL?) -> LinkDecision {
        let href = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty, href.utf8.count <= maxLength,
              !href.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return .reject }

        switch URLScheme.of(href) {
        case "http", "https":
            guard let url = parse(href), url.host?.isEmpty == false else { return .reject }
            return .web(url)
        case "mailto":
            return parse(href).map(LinkDecision.web) ?? .reject
        case "file":
            guard let url = parse(href), url.host == nil || url.host == "" || url.host == "localhost"
            else { return .reject }
            return local(url.path)
        case nil:
            guard !href.hasPrefix("//"), let path = LocalReference.path(href, relativeTo: directory)
            else { return .reject }
            return local(path)
        default:
            return .reject
        }
    }

    private static func local(_ path: String) -> LinkDecision {
        guard path.hasPrefix("/"), !path.contains("\0") else { return .reject }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return .otherFile(url)
        }
        return FileKind.isViewable(url) ? .document(url) : .otherFile(url)
    }

    private static func parse(_ s: String) -> URL? {
        if let url = URL(string: s) { return url }
        // macOS 13 refuses non-ASCII URLs instead of encoding them.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "#%[]")
        return s.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:))
    }
}

/// A path as written in a document → an absolute path.
enum LocalReference {
    static func path(_ reference: String, relativeTo directory: URL?) -> String? {
        func absolute(_ p: String) -> String? {
            if p.hasPrefix("/") { return URL(fileURLWithPath: p).standardizedFileURL.path }
            return directory.map { $0.appendingPathComponent(p).standardizedFileURL.path }
        }
        guard !reference.isEmpty, !reference.contains("\0") else { return nil }
        // A file whose real name contains "#", "?" or "%20" wins over reading
        // those as URL syntax.
        if let literal = absolute(reference), FileManager.default.fileExists(atPath: literal) { return literal }
        let bare = String(reference.prefix { $0 != "#" && $0 != "?" })
        let decoded = bare.removingPercentEncoding ?? bare
        guard !decoded.isEmpty, !decoded.contains("\0") else { return nil }
        return absolute(decoded)
    }
}

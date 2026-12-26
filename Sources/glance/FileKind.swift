import Foundation
import UniformTypeIdentifiers

/// How a file is presented. Decided from the name alone, so the GUI and
/// `--render` always agree.
enum FileKind: Equatable {
    case markdown, plainText, json, table
    case code(language: String)

    static func of(_ url: URL) -> FileKind {
        // Recognised names win over extensions, so CMakeLists.txt is code.
        if let language = CodeRenderer.language(for: url), url.pathExtension.lowercased() != "json" {
            return .code(language: language)
        }
        if JsonRenderer.isJsonFile(url) { return .json }
        if CsvRenderer.isCsvFile(url) { return .table }
        if ["txt", "text", "log"].contains(url.pathExtension.lowercased()) { return .plainText }
        return .markdown
    }

    /// Whether a linked file is something this viewer can show as text.
    static func isViewable(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty { return true }
        if of(url) != .markdown { return true }
        if ["md", "markdown", "mdown", "mkd", "mkdn"].contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .text)
    }
}

enum DocumentRenderer {
    static func render(_ text: String, url: URL, raw: Bool = false,
                       images: ImageResolver = PassthroughImages()) -> String {
        if raw { return RawRenderer.render(text) }
        switch FileKind.of(url) {
        case .json:               return JsonRenderer.render(text)
        case .table:              return CsvRenderer.render(text, url: url)
        case .code(let language): return CodeRenderer.render(text, language: language)
        case .plainText:          return PlainTextRenderer.render(text)
        case .markdown:           return MarkdownRenderer.render(text, images: images)
        }
    }
}

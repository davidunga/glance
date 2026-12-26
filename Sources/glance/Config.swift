import AppKit
import Foundation
import SwiftUI

// MARK: - Config schema

/// User-editable JSON config. Lives at
/// `~/Library/Containers/local.glance/Data/Library/Application Support/Glance/config.json`.
/// Recents and per-file scroll positions are intentionally NOT here — those are
/// app state, not user preferences, and stay in UserDefaults.
struct EditorRule: Equatable {
    /// Absolute path to the editor's `.app` bundle.
    var app: String
    /// File extensions this rule applies to (lowercase, no dot). Use `"*"` as
    /// a catch-all fallback.
    var extensions: [String]
}

/// Why the config file can't currently be trusted or written.
enum ConfigProblem: Equatable {
    case unreadable(String)
    case invalidJSON
    case invalidValues([String])
    case saveFailed(String)

    var message: String {
        switch self {
        case .unreadable(let why):     return "Settings couldn’t be read, so changes aren’t being saved. \(why)"
        case .invalidJSON:             return "The settings file isn’t valid JSON. It has been left as it is, and changes aren’t being saved."
        case .invalidValues(let keys): return "The settings file has values that can’t be used (\(keys.joined(separator: ", "))). It has been left as it is, and changes aren’t being saved."
        case .saveFailed(let why):     return "Settings couldn’t be saved. \(why)"
        }
    }

    /// True when the file on disk must not be touched until it is repaired.
    var blocksSaving: Bool {
        if case .saveFailed = self { return false }
        return true
    }
}

// MARK: - Store

/// Singleton config store. `@Published` properties mirror the JSON file and
/// auto-save on every change. Reloads from disk whenever the app becomes
/// active, so external edits take effect on the next window focus.
///
/// The file belongs to the user. It is created only when there is none; a
/// save rewrites only the settings that changed, on top of what is on disk at
/// that moment; and a file that can't be understood is never written to.
final class ConfigStore: ObservableObject {

    static let shared = ConfigStore(configURL: makeConfigURL(), defaults: .standard)

    private enum Key: String, CaseIterable { case theme, fontSize, fontFamily, pageWidth, editor }

    @Published var theme: Theme = .system              { didSet { changed(.theme) } }
    @Published var fontSize: Double = FontSize.default { didSet { changed(.fontSize) } }
    @Published var fontFamily: FontFamily = .sans      { didSet { changed(.fontFamily) } }
    @Published var pageWidth: PageWidth = .narrow      { didSet { changed(.pageWidth) } }
    @Published var editor: [EditorRule] = []           { didSet { changed(.editor) } }
    @Published private(set) var problem: ConfigProblem?

    let configURL: URL
    private let defaults: UserDefaults

    /// Set while applying values from disk, so they aren't written back.
    private var applying = false
    private var unsaved = Set<Key>()

    init(configURL: URL, defaults: UserDefaults) {
        self.configURL = configURL
        self.defaults = defaults
        if !load() { seed() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    // MARK: Public API

    /// Return the editor .app URL that should open `fileURL`, or nil if no
    /// rule matches (caller should fall back to the system default).
    func editorApp(for fileURL: URL) -> URL? {
        let ext = fileURL.pathExtension.lowercased()
        // Exact-extension rules first, then the `"*"` catch-all.
        if let rule = editor.first(where: { $0.extensions.contains { $0.lowercased() == ext } }) {
            return URL(fileURLWithPath: rule.app)
        }
        if let rule = editor.first(where: { $0.extensions.contains("*") }) {
            return URL(fileURLWithPath: rule.app)
        }
        return nil
    }

    /// Record `appPath` as the editor for files with `ext`. If the extension
    /// was previously mapped to a different editor, it's moved to this one.
    /// Rules whose extension lists become empty are pruned.
    func setEditor(appPath: String, forExtension ext: String) {
        let ext = ext.lowercased()
        guard !ext.isEmpty else { return }
        var rules = editor
        for i in rules.indices {
            rules[i].extensions.removeAll { $0.lowercased() == ext }
        }
        if let i = rules.firstIndex(where: { $0.app == appPath }) {
            rules[i].extensions.append(ext)
        } else {
            rules.append(EditorRule(app: appPath, extensions: [ext]))
        }
        rules.removeAll { $0.extensions.isEmpty }
        editor = rules
    }

    /// Show the config file in Finder. Creates it first if missing.
    func revealInFinder() {
        if case .missing = readFile() { unsaved = Set(Key.allCases); save() }
        NSWorkspace.shared.activateFileViewerSelecting([configURL])
    }

    /// Try again after the user has dealt with `problem`.
    func retry() {
        if problem?.blocksSaving == false { save() } else { load() }
    }

    // MARK: Reading

    private static func makeConfigURL() -> URL {
        let fm = FileManager.default
        let support = (try? fm.url(for: .applicationSupportDirectory,
                                   in: .userDomainMask,
                                   appropriateFor: nil,
                                   create: true))
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Glance", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    private enum FileState {
        case missing
        case bad(ConfigProblem)
        case object([String: Any])
    }

    private func readFile() -> FileState {
        // lstat, so that only a file that truly isn't there counts as missing
        // — not one that can't be reached, nor a symlink to somewhere absent.
        var info = stat()
        if lstat(configURL.path, &info) != 0 {
            return errno == ENOENT ? .missing : .bad(.unreadable(String(cString: strerror(errno))))
        }
        let data: Data
        do { data = try Data(contentsOf: configURL) }
        catch { return .bad(.unreadable(error.localizedDescription)) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .bad(.invalidJSON) }
        return .object(object)
    }

    /// Apply what's on disk. Returns false only if there is no file.
    @discardableResult
    private func load() -> Bool {
        switch readFile() {
        case .missing:
            return false
        case .bad(let why):
            problem = why
        case .object(let object):
            let bad = apply(object)
            problem = bad.isEmpty ? nil : .invalidValues(bad)
            unsaved = []
        }
        return true
    }

    /// Take every usable value; report the keys that weren't. Missing keys
    /// keep their current value.
    private func apply(_ object: [String: Any]) -> [String] {
        applying = true
        defer { applying = false }
        if let v = object["theme"].flatMap(Self.parseTheme)           { theme = v }
        if let v = object["fontSize"].flatMap(Self.parseFontSize)     { fontSize = v }
        if let v = object["fontFamily"].flatMap(Self.parseFontFamily) { fontFamily = v }
        if let v = object["pageWidth"].flatMap(Self.parsePageWidth)   { pageWidth = v }
        if let v = object["editor"].flatMap(Self.parseRules)          { editor = v }
        return invalidKeys(in: object)
    }

    private static func parseTheme(_ raw: Any) -> Theme? { (raw as? String).flatMap(Theme.init(rawValue:)) }
    private static func parseFontSize(_ raw: Any) -> Double? { (raw as? NSNumber).flatMap { FontSize.valid($0.doubleValue) } }
    private static func parseFontFamily(_ raw: Any) -> FontFamily? { (raw as? String).flatMap(FontFamily.init(rawValue:)) }
    private static func parsePageWidth(_ raw: Any) -> PageWidth? { (raw as? String).flatMap(PageWidth.init(stored:)) }

    private static func parseRules(_ raw: Any) -> [EditorRule]? {
        guard let items = raw as? [[String: Any]] else { return nil }
        var rules: [EditorRule] = []
        for item in items {
            guard let app = item["app"] as? String, let exts = item["extensions"] as? [String] else { return nil }
            rules.append(EditorRule(app: app, extensions: exts))
        }
        return rules
    }

    /// First run: carry over pre-config.json `@AppStorage` values, then write
    /// the file.
    private func seed() {
        applying = true
        if let raw = defaults.string(forKey: "theme"), let t = Theme(rawValue: raw) { theme = t }
        if let size = FontSize.valid(defaults.double(forKey: "fontSize")) { fontSize = size }
        if let raw = defaults.string(forKey: "fontFamily"), let f = FontFamily(rawValue: raw) { fontFamily = f }
        applying = false
        unsaved = Set(Key.allCases)
        save()
    }

    // MARK: Writing

    private func changed(_ key: Key) {
        guard !applying else { return }
        unsaved.insert(key)
        save()
    }

    private func save() {
        guard !unsaved.isEmpty, problem?.blocksSaving != true else { return }
        var object: [String: Any] = [:]
        var keys = unsaved
        switch readFile() {
        case .missing:
            keys = Set(Key.allCases)
        case .bad(let why):
            problem = why
            return
        case .object(let current):
            // The file may have been edited since it was last read.
            let bad = invalidKeys(in: current)
            guard bad.isEmpty else { problem = .invalidValues(bad); return }
            object = current
        }
        for key in keys { object[key.rawValue] = value(for: key, onDisk: object) }
        do {
            let data = try JSONSerialization.data(withJSONObject: object,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            // An atomic write replaces the item at this path; follow a
            // symlink so that the link itself survives.
            try data.write(to: configURL.resolvingSymlinksInPath(), options: .atomic)
            unsaved = []
            problem = nil
        } catch {
            problem = .saveFailed(error.localizedDescription)
        }
    }

    private func invalidKeys(in object: [String: Any]) -> [String] {
        Key.allCases.compactMap { key in
            guard let raw = object[key.rawValue], !(raw is NSNull) else { return nil }
            let ok: Bool
            switch key {
            case .theme:      ok = Self.parseTheme(raw) != nil
            case .fontSize:   ok = Self.parseFontSize(raw) != nil
            case .fontFamily: ok = Self.parseFontFamily(raw) != nil
            case .pageWidth:  ok = Self.parsePageWidth(raw) != nil
            case .editor:     ok = Self.parseRules(raw) != nil
            }
            return ok ? nil : key.rawValue
        }
    }

    private func value(for key: Key, onDisk object: [String: Any]) -> Any {
        switch key {
        case .theme:      return theme.rawValue
        case .fontSize:   return fontSize
        case .fontFamily: return fontFamily.rawValue
        case .pageWidth:  return pageWidth.rawValue
        case .editor:
            // Keep any fields of a rule we don't know about.
            let old = object[key.rawValue] as? [[String: Any]] ?? []
            return editor.map { rule -> [String: Any] in
                var item = old.first { $0["app"] as? String == rule.app } ?? [:]
                item["app"] = rule.app
                item["extensions"] = rule.extensions
                return item
            }
        }
    }

    @objc private func appDidBecomeActive() {
        // Never seeds: a file that vanished while we run comes back only when
        // a setting changes.
        if unsaved.isEmpty || problem?.blocksSaving == true { load() } else { save() }
    }
}

import AppKit

enum Theme: String, CaseIterable, Identifiable, Codable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        }
    }
    /// Nil follows the system.
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light:  return .aqua
        case .dark:   return .darkAqua
        }
    }
}

/// Content column width for the rendered page.
enum PageWidth: String, CaseIterable, Identifiable, Codable {
    case narrow, wide
    var id: String { rawValue }
    var label: String {
        switch self {
        case .narrow: return "Narrow"
        case .wide:   return "Wide"
        }
    }
    /// Value for the `--glance-page-width` CSS custom property, which the
    /// page stylesheet feeds to `main { max-width: … }`. Wide is a percentage
    /// rather than `none` so the text keeps a margin off the window edge at
    /// any window size.
    var cssMaxWidth: String {
        switch self {
        case .narrow: return "720px"
        case .wide:   return "92%"
        }
    }

    /// Accepts the pre-1.0.20 spellings so an existing config.json keeps
    /// working.
    init?(stored: String) {
        switch stored {
        case "wide", "full":       self = .wide
        case "narrow", "centered": self = .narrow
        default:                   return nil
        }
    }
}

enum FontSize {
    static let `default`: Double = 16
    static let min: Double = 10
    static let max: Double = 32
    static let step: Double = 1

    static func valid(_ size: Double) -> Double? {
        size.isFinite && size >= min && size <= max ? size : nil
    }

    static func clamped(_ size: Double) -> Double {
        size.isFinite ? Swift.min(Swift.max(size, min), max) : `default`
    }
}

enum FontFamily: String, CaseIterable, Identifiable, Codable {
    case sans, serif, mono
    var id: String { rawValue }
    var label: String {
        switch self {
        case .sans:  return "Sans Serif"
        case .serif: return "Serif"
        case .mono:  return "Monospace"
        }
    }
    /// CSS font-family stack. Stays inside single-quoted JS / double-quoted
    /// HTML attributes — keep the inner quotes as plain double quotes only.
    var cssStack: String {
        switch self {
        case .sans:
            return #"-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif"#
        case .serif:
            return #""New York", "Charter", Georgia, "Times New Roman", serif"#
        case .mono:
            return #""SF Mono", ui-monospace, Menlo, "JetBrains Mono", monospace"#
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let menu = MainMenu()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Sessions are ours to restore, not AppKit's.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        UserDefaults.standard.set(true,  forKey: "ApplePersistenceIgnoreState")
        NSWindow.allowsAutomaticWindowTabbing = false
        menu.install()
        // Before any file this launch was asked to open, which arrives next
        // and so ends up in front.
        Documents.shared.restoreSession()
    }

    /// Files from Finder, the Dock icon, `open` or the command line, at
    /// launch or later.
    func application(_ application: NSApplication, open urls: [URL]) {
        Documents.shared.open(urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A file to open can arrive just after launch; give it a moment
        // before asking for one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Documents.shared.showDialogIfNothingIsOpen()
        }
    }

    /// There is no such thing as an untitled document here.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Documents.shared.prepareToQuit()
        return .terminateNow
    }
}

@main
enum Main {
    static func main() {
        if let result = CLI.handle(CommandLine.arguments,
                                   stdin: { FileHandle.standardInput.readDataToEndOfFile() }) {
            FileHandle.standardOutput.write(Data(result.out.utf8))
            FileHandle.standardError.write(Data(result.err.utf8))
            exit(result.status)
        }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApp.run() }
    }
}

import AppKit
import Combine
import SwiftUI

/// Every open document and its window. A window is created for one file, once
/// that file has been read, and shows nothing else until it closes; so there
/// are no empty windows, and no file is ever open twice.
///
/// A file is on the list from the moment it is asked for. Asking again finds
/// it there, loaded or not, and brings it to the front.
final class Documents: NSObject, NSWindowDelegate {
    static let shared = Documents()

    final class Entry {
        let document: MarkdownDocument
        let identity: String
        let find = FindController()
        /// Stacking order for windows that appear at their own pace: a window
        /// goes beneath those of higher rank.
        fileprivate(set) var rank: Int
        fileprivate(set) var window: NSWindow?
        fileprivate var isShown = false
        fileprivate var frame: String?
        fileprivate var isRestored: Bool
        fileprivate var bookmark: Data?
        fileprivate var scoped: URL?
        fileprivate var subscriptions = Set<AnyCancellable>()

        fileprivate init(document: MarkdownDocument, rank: Int, frame: String?, isRestored: Bool) {
            self.document = document
            self.identity = Documents.identity(document.url)
            self.rank = rank
            self.frame = frame
            self.isRestored = isRestored
        }
    }

    private(set) var entries: [Entry] = []
    private var nextRank = 0
    private var isQuitting = false
    private var panel: NSOpenPanel?
    private let session: SessionStore
    private let reader: DocumentReader
    private let config: ConfigStore
    private let noteRecent: (URL) -> Void
    private let quit: () -> Void

    init(session: SessionStore = SessionStore(defaults: .standard), reader: DocumentReader = .disk,
         config: ConfigStore = .shared,
         noteRecent: @escaping (URL) -> Void = { NSDocumentController.shared.noteNewRecentDocumentURL($0) },
         quit: @escaping () -> Void = { NSApp.terminate(nil) }) {
        self.session = session
        self.reader = reader
        self.config = config
        self.noteRecent = noteRecent
        self.quit = quit
    }

    /// Two spellings of one file count as the same file.
    static func identity(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: Opening

    func open(_ urls: [URL]) {
        for url in urls { open(url, restoring: nil) }
        // The dialog was only there for want of a document.
        if !entries.isEmpty { panel?.cancel(nil) }
    }

    private func open(_ url: URL, restoring item: SessionItem?, scoped: URL? = nil) {
        nextRank += 1
        let identity = Self.identity(url)
        if let entry = entries.first(where: { $0.identity == identity }) {
            scoped?.stopAccessingSecurityScopedResource()
            if item == nil {
                entry.rank = nextRank
                entry.isRestored = false
                if entry.window != nil { noteRecent(entry.document.url) }
                focus(entry)
            }
            return
        }
        let entry = Entry(document: MarkdownDocument(url: url.standardizedFileURL, reader: reader),
                          rank: nextRank, frame: item?.frame, isRestored: item != nil)
        entry.scoped = scoped
        entries.append(entry)
        entry.document.open { [weak self, weak entry] error in
            guard let self, let entry, self.entries.contains(where: { $0 === entry }) else { return }
            if let error { self.failed(entry, error); return }
            if !entry.isRestored { self.noteRecent(entry.document.url) }
            self.makeWindow(for: entry)
        }
    }

    private func failed(_ entry: Entry, _ error: DocumentError) {
        remove(entry)
        // A file from last time that has since gone isn't news.
        if !entry.isRestored {
            let alert = NSAlert()
            alert.messageText = "“\(entry.document.url.lastPathComponent)” couldn’t be opened."
            alert.informativeText = error.message
            alert.runModal()
        }
        showDialogIfNothingIsOpen()
    }

    private func focus(_ entry: Entry) {
        guard entry.isShown, let window = entry.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Session and dialog

    /// Reopen what was open when the app last quit.
    func restoreSession() {
        for item in session.load() {
            guard let (url, scoped) = item.resolve() else { continue }
            open(url, restoring: item, scoped: scoped)
        }
    }

    /// With no document there is no window, so ask for one.
    func showDialogIfNothingIsOpen() {
        if entries.isEmpty { showDialog() }
    }

    /// Ask for files to open, each in its own window. Cancelling with nothing
    /// open leaves nothing to do, so the app quits as it does after its last
    /// window.
    func showDialog() {
        guard !isQuitting else { return }
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let panel = MarkdownDocument.makeOpenPanel()
        panel.allowsMultipleSelection = true
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard let self else { return }
            self.panel = nil
            if response == .OK { self.open(panel.urls) }
            if self.entries.isEmpty { quit() }
        }
    }

    /// Record the session before windows start closing one by one.
    func prepareToQuit() {
        saveSession()
        isQuitting = true
    }

    private func saveSession() {
        // Files still on their way in are part of the session already saved.
        guard !isQuitting, !entries.contains(where: { $0.window == nil }) else { return }
        let front = NSApp.orderedWindows
        let backToFront = entries.sorted {
            (front.firstIndex(of: $0.window!) ?? .max) > (front.firstIndex(of: $1.window!) ?? .max)
        }
        session.save(backToFront.map {
            SessionItem(path: $0.document.url.path, bookmark: $0.bookmark, frame: $0.window?.frameDescriptor)
        })
    }

    // MARK: Windows

    /// The document menu commands act on.
    var front: Entry? { entry(for: NSApp.keyWindow ?? NSApp.mainWindow) }

    func entry(for window: NSWindow?) -> Entry? {
        guard let window else { return nil }
        return entries.first { $0.window === window }
    }

    private func makeWindow(for entry: Entry) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        // Same colour as the page, so the window never flashes another.
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0x1e / 255, green: 0x1e / 255, blue: 0x1e / 255, alpha: 1) : .white
        }
        let host = NSHostingView(rootView: ContentView(
            document: entry.document, find: entry.find, config: config,
            onReady: { [weak self, weak entry] in
                if let self, let entry { self.show(entry) }
            }))
        host.sizingOptions = [.minSize]
        window.contentView = host
        entry.window = window
        entry.bookmark = SessionItem.bookmark(for: entry.document.url)
        place(window, for: entry)

        entry.document.$title.sink { [weak window] in window?.title = $0 }.store(in: &entry.subscriptions)
        config.$theme.sink { [weak window] in
            window?.appearance = $0.appearanceName.flatMap(NSAppearance.init(named:))
        }.store(in: &entry.subscriptions)

        // Shown once the page has rendered, but not kept waiting for a big one.
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak entry] in
            if let self, let entry { self.show(entry) }
        }
    }

    private func place(_ window: NSWindow, for entry: Entry) {
        if let frame = entry.frame {
            window.setFrame(from: frame)
        } else if let other = entries.filter({ $0.isShown && $0 !== entry }).max(by: { $0.rank < $1.rank })?.window {
            window.setFrame(other.frame, display: false)
            window.cascadeTopLeft(from: window.cascadeTopLeft(from: .zero))
        } else if let last = session.lastFrame {
            window.setFrame(from: last)
        } else {
            window.center()
        }
    }

    private func show(_ entry: Entry) {
        guard let window = entry.window, !entry.isShown, !isQuitting,
              entries.contains(where: { $0 === entry }) else { return }
        entry.isShown = true
        let above = entries.filter { $0.isShown && $0.rank > entry.rank }.min { $0.rank < $1.rank }
        if let above = above?.window, above.isVisible {
            window.order(.below, relativeTo: above.windowNumber)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        // The represented file is what makes AppKit draw a title-bar icon at
        // all; the image is then swapped for our own.
        window.representedURL = entry.document.url
        window.standardWindowButton(.documentIconButton)?.image = NSApp.applicationIconImage
        saveSession()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let entry = entry(for: window) else { return }
        session.lastFrame = window.frameDescriptor
        remove(entry)
        saveSession()
        // Not from inside the close itself.
        DispatchQueue.main.async { [self] in
            if entries.isEmpty, !isQuitting { quit() }
        }
    }

    private func remove(_ entry: Entry) {
        entry.document.close()
        entry.scoped?.stopAccessingSecurityScopedResource()
        entry.subscriptions.removeAll()
        entries.removeAll { $0 === entry }
    }
}

// MARK: - Session

/// A document as remembered between launches. The bookmark is what lets the
/// sandboxed app read the file again, and follows it if it is moved.
struct SessionItem: Equatable {
    var path: String
    var bookmark: Data?
    var frame: String?

    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                              includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// The file to open, and the URL whose access must be given up later.
    func resolve() -> (url: URL, scoped: URL?)? {
        var stale = false
        if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                            relativeTo: nil, bookmarkDataIsStale: &stale) {
            // Bookmarks follow a file into the Trash; the user meant it gone.
            guard !url.pathComponents.contains(".Trash") else { return nil }
            return (url, url.startAccessingSecurityScopedResource() ? url : nil)
        }
        return (URL(fileURLWithPath: path), nil)
    }
}

final class SessionStore {
    private let defaults: UserDefaults
    private let key = "session"
    private let frameKey = "lastWindowFrame"

    init(defaults: UserDefaults) { self.defaults = defaults }

    func load() -> [SessionItem] {
        (defaults.array(forKey: key) as? [[String: Any]] ?? []).compactMap {
            guard let path = $0["path"] as? String else { return nil }
            return SessionItem(path: path, bookmark: $0["bookmark"] as? Data, frame: $0["frame"] as? String)
        }
    }

    func save(_ items: [SessionItem]) {
        defaults.set(items.map { item -> [String: Any] in
            var out: [String: Any] = ["path": item.path]
            out["bookmark"] = item.bookmark
            out["frame"] = item.frame
            return out
        }, forKey: key)
    }

    var lastFrame: String? {
        get { defaults.string(forKey: frameKey) }
        set { defaults.set(newValue, forKey: frameKey) }
    }
}

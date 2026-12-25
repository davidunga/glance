import SwiftUI
import UniformTypeIdentifiers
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
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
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

extension Notification.Name {
    /// Posted by `AppDelegate.application(_:open:)` when one or more file
    /// URLs arrive while the app is already running. Listening views drain
    /// `AppDelegate.queue` and spawn new document windows accordingly.
    static let glanceURLsQueued = Notification.Name("glance.urlsQueued")
}

/// Bridge to SwiftUI's window-opening action.
///
/// `openWindow` is only reachable from inside a scene or view body, but the
/// code that knows a document needs a window is the app delegate, reacting to
/// AppKit callbacks. `GlanceApp.body` installs the action here on the way past;
/// requests that arrive before that are held and flushed on install.
enum WindowOpener {
    private static var action: ((UUID) -> Void)?
    private static var pending = 0

    static func install(_ open: OpenWindowAction) {
        action = { open(value: $0) }
        let held = pending
        pending = 0
        openWindows(held)
    }

    static func openWindows(_ count: Int) {
        guard count > 0 else { return }
        guard let action else {
            pending += count
            return
        }
        for _ in 0..<count { action(UUID()) }
    }
}

// MARK: - App delegate

/// Every window Vu shows is created here, deliberately.
///
/// AppKit will otherwise conjure an "untitled" window of its own whenever the
/// app is launched or activated without a document (`kAEOpenApplication`) —
/// which happens *alongside* a document open often enough to be the classic
/// blank-window-next-to-the-file bug, especially when several copies of the
/// bundle are registered with LaunchServices. `applicationShouldOpenUntitledFile`
/// refuses those, and this class opens windows itself instead:
///
///   - one window per queued URL, and
///   - exactly one empty window when Vu is launched with nothing to show.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// File URLs waiting to be absorbed by a document window.
    /// Populated by `applicationWillFinishLaunching` (CLI args) and
    /// `application(_:open:)` (Finder / Apple Events). Drained by
    /// `ContentView.onAppear` and the `.glanceURLsQueued` notification
    /// handler. Main-queue-only — no locking needed.
    static var queue = OpenQueue()

    /// How many windows we've asked for so far this launch. Lets
    /// `applicationDidFinishLaunching` tell "nothing to show, put up an empty
    /// window" apart from "windows are already on their way".
    private var windowsRequested = 0

    /// Windows SwiftUI has brought up on its own, counted from
    /// `ContentView.onAppear`. Deliberately monotonic: SwiftUI tears its
    /// launch window down and rebuilds it mid-launch, so anything derived from
    /// the live window list reads zero at exactly the wrong moment and earns
    /// the app a spurious blank window.
    static var windowsAppeared = 0

    /// Route incoming file URLs to windows. Files already on screen just get
    /// focus; the rest are offered to any window that is currently empty; and
    /// whatever is still unclaimed gets a window of its own.
    func open(urls: [URL]) {
        let added = AppDelegate.queue.enqueue(urls) { WindowManager.shared.focusExistingWindow(for: $0) }
        guard added > 0 else { return }

        // Still launching? Give every file its own new window and don't offer
        // it to what's already on screen. The window AppKit puts up at launch
        // is discarded the moment it learns a document is coming, and handing
        // a file to it resurrects a window SwiftUI has already stopped
        // updating. Whatever ends up surplus is closed once launch settles.
        guard AppDelegate.hasFinishedLaunching else {
            launchedWithFiles = true
            openWindowsForUnclaimedFiles()
            return
        }

        // Empty windows absorb what they can, synchronously.
        NotificationCenter.default.post(name: .glanceURLsQueued, object: nil)
        scheduleAssignment()
    }

    private var assignmentScheduled = false
    /// True when this launch was given files to show, so an empty window left
    /// over once things settle is surplus rather than the intended state.
    private var launchedWithFiles = false
    private static var hasFinishedLaunching = false
    /// True from process start until the launch has settled. While set, a
    /// document appearing on screen triggers a sweep of surplus empty windows.
    static var isLaunching = true

    /// Settle the queue on the next run-loop turn: offer the files once more
    /// to windows that were mid-creation a moment ago, then give whatever is
    /// still unclaimed a window of its own.
    ///
    /// The delay is the whole point. Cold-launch files arrive while SwiftUI is
    /// swapping the launch window out from under its own view — during that
    /// gap nothing is listening for the queue notification, so the file finds
    /// no home and the launch window stays blank beside a second window opened
    /// for the file. That second window is worse than redundant: opened from
    /// inside an AppKit launch callback, it attaches to a scene that isn't
    /// live yet and never sees another theme, font or page-width change for as
    /// long as it stays open.
    private func scheduleAssignment() {
        guard !assignmentScheduled else { return }
        assignmentScheduled = true
        DispatchQueue.main.async { [self] in
            assignmentScheduled = false
            NotificationCenter.default.post(name: .glanceURLsQueued, object: nil)
            openWindowsForUnclaimedFiles()
        }
    }

    /// Give every still-unclaimed file a window of its own.
    func openWindowsForUnclaimedFiles() {
        requestWindows(AppDelegate.queue.assignPending())
    }

    func requestWindows(_ count: Int) {
        guard count > 0 else { return }
        windowsRequested += count
        // Never open a window from inside the AppKit callback we're standing
        // in: SwiftUI's scene has to be live, or the window it builds is a
        // dead end that ignores every later state change.
        DispatchQueue.main.async { WindowOpener.openWindows(count) }
    }

    /// Refuse AppKit's untitled-document window — see the class comment.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        return false
    }

    /// Dock-icon click with nothing on screen: since we just turned off
    /// AppKit's untitled window, put up an empty one ourselves. Guarded so a
    /// reopen that races a document open can't add a stray blank window.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag, WindowManager.shared.windowCount == 0, AppDelegate.queue.pending.isEmpty {
            requestWindows(1)
        }
        return false
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        UserDefaults.standard.set(true,  forKey: "ApplePersistenceIgnoreState")

        for arg in CommandLine.arguments.dropFirst() {
            guard !arg.hasPrefix("-") else { continue }
            let url = URL(fileURLWithPath: arg)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            AppDelegate.queue.enqueue([url]) { _ in false }
            launchedWithFiles = true
        }
    }

    /// Cold-launch file open. Fires (via AppKit's default kAEOpenDocuments
    /// handler) BEFORE `applicationDidFinishLaunching`. The URL lands in
    /// `queue`, where the first window's `onAppear` picks it up; a
    /// window that finds nothing there simply stays empty.
    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls: urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {

        // Register warm-app kAEOpenDocuments handler. Cold-launch file opens
        // already went through AppKit's default handler (above), so we only
        // take over from here for subsequent opens.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleOpenDocumentsEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )

        AppDelegate.hasFinishedLaunching = true
        // Hand any file that arrived during launch its window.
        scheduleAssignment()

        // Cold-launch Apple Events land around now — sometimes just after this
        // callback returns. Wait a beat before concluding there is nothing to
        // show, or a file that arrives late gets an empty window as a
        // neighbour. Still nothing after that: one empty window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            scheduleAssignment()
            if launchedWithFiles {
                WindowManager.shared.closeEmptyWindowsAfterLaunch()
            }
            AppDelegate.isLaunching = false
            guard windowsRequested == 0, AppDelegate.windowsAppeared == 0 else { return }
            requestWindows(1)
        }
    }

    /// Warm-app kAEOpenDocuments handler (installed after first launch).
    @objc func handleOpenDocumentsEvent(_ event: NSAppleEventDescriptor,
                                        withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let listDesc = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            return
        }
        var urls: [URL] = []
        let count = listDesc.numberOfItems
        guard count > 0 else { return }
        for i in 1...count {
            guard let itemDesc = listDesc.atIndex(i) else { continue }
            guard let urlDesc = itemDesc.coerce(toDescriptorType: DescType(typeFileURL)) else {
                continue
            }
            let data = urlDesc.data
            guard let urlStr = String(data: data, encoding: .utf8),
                  let url = URL(string: urlStr) else { continue }
            urls.append(url.standardizedFileURL)
        }
        guard !urls.isEmpty else { return }
        open(urls: urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    /// For a window that was just created: takes the file it was opened for,
    /// or failing that any file still waiting (cold-launch CLI arguments land
    /// there, with no window opened specifically for them).
    static func popURLForNewWindow() -> URL? { queue.popForNewWindow() }

    /// For a window that already exists and is sitting empty. Deliberately
    /// blind to files that have a window of their own on the way: stealing
    /// one would leave that window blank.
    static func popUnassignedURL() -> URL? { queue.popPending() }
}

@main
struct GlanceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    init() {
        if let result = CLI.handle(CommandLine.arguments,
                                   stdin: { FileHandle.standardInput.readDataToEndOfFile() }) {
            FileHandle.standardOutput.write(Data(result.out.utf8))
            FileHandle.standardError.write(Data(result.err.utf8))
            exit(result.status)
        }

        // Each document gets its own standalone window — no tab merging.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    @StateObject private var config = ConfigStore.shared

    var body: some Scene {
        // Hand SwiftUI's window opener to the delegate (see `WindowOpener`).
        let _ = WindowOpener.install(openWindow)
        // `for: UUID.self` lets `openWindow(value:)` spin up fresh,
        // fully-independent window instances — one document per window.
        WindowGroup(for: UUID.self) { _ in
            ContentView(style: PageStyle(fontSize: config.fontSize,
                                         fontFamily: config.fontFamily,
                                         pageWidth: config.pageWidth),
                        config: config,
                        themeOverride: config.theme.colorScheme)
                .preferredColorScheme(config.theme.colorScheme)
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            GlanceCommands(config: config)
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

// MARK: - Commands

struct GlanceCommands: Commands {
    @ObservedObject var config: ConfigStore
    @FocusedValue(\.document) private var document
    @FocusedValue(\.findController) private var findController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Vu") {
                let centered = NSMutableParagraphStyle()
                centered.alignment = .center
                NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(
                    string: "Document viewer\nunga",
                    attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                 .foregroundColor: NSColor.secondaryLabelColor,
                                 .paragraphStyle: centered])])
            }
            Button("View Releases…") {
                NSWorkspace.shared.open(URL(string: "https://github.com/davidunga/glance/releases")!)
            }
            Button("Reveal Config…") { config.revealInFinder() }
            Button("Forget Allowed Folders") { FolderAccess.shared.revokeAll() }
        }
        CommandGroup(replacing: .newItem) {
            // CMD+N opens an empty window; CMD+O picks a file and shows it in
            // the current window (focusing an existing window instead when
            // that file is already open somewhere).
            Button("New Window") {
                openWindow(value: UUID())
            }
                .keyboardShortcut("n", modifiers: .command)

            Button("Open…") {
                guard let url = MarkdownDocument.showOpenPanel() else { return }
                let canonical = url.standardizedFileURL
                // Uniqueness: if this file is already open somewhere, focus it.
                guard !WindowManager.shared.focusExistingWindow(for: canonical) else { return }
                if let doc = document {
                    doc.load(canonical)
                } else {
                    // No window at all — let the delegate open one for it.
                    (NSApp.delegate as? AppDelegate)?.open(urls: [canonical])
                }
            }
            .keyboardShortcut("o", modifiers: .command)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") { findController?.show() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(findController == nil)
            Button("Find Next") { findController?.findNext() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(findController == nil)
            Button("Find Previous") { findController?.findPrevious() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(findController == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") {
                NotificationCenter.default.post(name: .glancePrint, object: nil)
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(document == nil)

            Button("Export as PDF…") {
                NotificationCenter.default.post(name: .glanceExportPDF, object: nil)
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(document == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Actual Size") { config.fontSize = FontSize.default }
                .keyboardShortcut("0", modifiers: .command)
            Button("Zoom In") {
                config.fontSize = Swift.min(config.fontSize + FontSize.step, FontSize.max)
            }
            .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") {
                config.fontSize = Swift.max(config.fontSize - FontSize.step, FontSize.min)
            }
            .keyboardShortcut("-", modifiers: .command)

            Divider()

            Button("Reload") { document?.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(document == nil)

            Divider()

            Picker("Theme", selection: $config.theme) {
                ForEach(Theme.allCases) { t in
                    Text(t.label).tag(t)
                }
            }

            Picker("Font", selection: $config.fontFamily) {
                ForEach(FontFamily.allCases) { f in
                    Text(f.label).tag(f)
                }
            }

            Picker("Page Width", selection: $config.pageWidth) {
                ForEach(PageWidth.allCases) { w in
                    Text(w.label).tag(w)
                }
            }
        }
    }
}

// MARK: - WindowManager

/// Enforces one invariant: each open document appears in at most one window.
/// Opening a file that's already displayed focuses the existing window
/// instead of spawning a duplicate.
///
/// `windowToDoc` records which document lives in which window (populated by
/// `ContentView.WindowAccessor` via `register`, cleaned up on
/// `willCloseNotification`). Which file a document shows is always asked of
/// the document itself, so the two can't disagree.
final class WindowManager: ObservableObject {

    static let shared = WindowManager()

    private var registered  = Set<ObjectIdentifier>()
    /// Every document that has taken a file, in a window yet or not.
    private let documents   = NSHashTable<MarkdownDocument>.weakObjects()
    // Window identity → document living in that window.
    private var windowToDoc = [ObjectIdentifier: MarkdownDocument]()

    private var observers: [Any] = []
    private var isClosingPlaceholders = false

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let w = note.object as? NSWindow else { return }
            self.windowWillClose(w)
        })
    }

    /// Wire a window and its document into the manager. Safe to call multiple
    /// times for the same window — only the first call does real work.
    func register(window: NSWindow, document: MarkdownDocument) {
        let id = ObjectIdentifier(window)
        windowToDoc[id] = document
        if window.isVisible { document.resumeIfNeeded() }
        // Outside the one-time block: this runs on every SwiftUI update, which
        // is what keeps the icon right when a window's file changes.
        applyTitleIcon(to: window, url: document.currentURL)

        guard !registered.contains(id) else { return }
        registered.insert(id)

        // We never want these windows tabbed together.
        window.tabbingMode = .disallowed
        // Don't persist window state across launches — a fresh launch either
        // opens the files it was given or asks for one.
        window.isRestorable = false
    }

    /// A document has taken a file, though it may not have loaded yet.
    func track(_ document: MarkdownDocument) { documents.add(document) }

    /// Call after a document has finished switching to a file.
    func documentChanged(_ document: MarkdownDocument) {
        // Keep the title-bar proxy icon in step with the file on show.
        if let window = window(for: document) {
            applyTitleIcon(to: window, url: document.currentURL)
        }
        // A document just landed. If we're still launching, any window still
        // empty is surplus — close it now rather than letting it sit on screen
        // as a blank flash until the launch settles.
        guard AppDelegate.isLaunching else { return }
        scheduleLaunchSweep()
    }

    private var launchSweepScheduled = false

    private func scheduleLaunchSweep() {
        guard !launchSweepScheduled else { return }
        launchSweepScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            launchSweepScheduled = false
            closeEmptyWindowsAfterLaunch()
        }
    }

    /// Number of live document windows the manager knows about.
    var windowCount: Int { registered.count }

    /// Close windows still sitting empty once a launch that carried files has
    /// settled. A launch with a file has no business leaving an empty window
    /// on screen; anything empty at that point is a leftover of AppKit and
    /// SwiftUI disagreeing about which window the document belongs in.
    func closeEmptyWindowsAfterLaunch() {
        guard windowToDoc.values.contains(where: { !$0.isSurplus }) else { return }
        // Walk every window on screen, not just the registry: AppKit's
        // discarded launch window drops out of the registry when it closes and
        // then comes back visible, so the registry alone can't see it.
        for window in NSApp.windows where window.isVisible {
            guard Self.isDocumentWindow(window) else { continue }
            let doc = windowToDoc[ObjectIdentifier(window)]
            guard doc?.isSurplus ?? true else { continue }
            window.close()
        }
    }

    /// A window of ours, as opposed to a menu, tooltip or text-input panel:
    /// ours are the ones hosting a `GlanceWebView`.
    private static func isDocumentWindow(_ window: NSWindow) -> Bool {
        guard let root = window.contentView else { return false }
        var stack = [root]
        while let view = stack.popLast() {
            if view is GlanceWebView { return true }
            stack.append(contentsOf: view.subviews)
        }
        return false
    }

    /// If a window already shows `url`, or is about to, bring it to front and
    /// return `true`. Returns `false` when there is none.
    @discardableResult
    func focusExistingWindow(for url: URL) -> Bool {
        let wanted = OpenQueue.identity(url)
        guard let doc = documents.allObjects.first(where: {
            !$0.isDetached && $0.claimedURL.map(OpenQueue.identity) == wanted
        }) else { return false }
        window(for: doc)?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Put a small Vu icon left of the title, the way a document window
    /// shows its file's proxy icon. `representedURL` is what creates the icon
    /// button at all — without it AppKit draws no icon and there is nothing to
    /// set an image on — and the image is then swapped for Vu's own, so a
    /// window reads as a Vu document rather than as whatever icon the file
    /// type happens to carry. A window with no file gets no icon.
    private func applyTitleIcon(to window: NSWindow, url: URL?) {
        guard window.representedURL != url else { return }
        window.representedURL = url
        guard url != nil else { return }
        window.standardWindowButton(.documentIconButton)?.image = NSApp.applicationIconImage
    }

    /// The document shown in `window`, if it is one of ours.
    func document(for window: NSWindow) -> MarkdownDocument? {
        windowToDoc[ObjectIdentifier(window)]
    }

    /// Returns the NSWindow currently hosting `document`, if we know about it.
    func window(for document: MarkdownDocument) -> NSWindow? {
        guard let wid = windowToDoc.first(where: { $0.value === document })?.key
        else { return nil }
        return NSApp.windows.first(where: { ObjectIdentifier($0) == wid })
    }

    // MARK: – Private

    private func windowWillClose(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if let doc = windowToDoc.removeValue(forKey: id) {
            doc.detach()
        }
        registered.remove(id)

        // When the last visible window closes, also close any hidden placeholder
        // windows so applicationShouldTerminateAfterLastWindowClosed fires.
        guard !isClosingPlaceholders else { return }
        let hasVisible = NSApp.windows.contains { $0.isVisible }
        guard !hasVisible else { return }
        let placeholders = windowToDoc.compactMap { (wid, doc) -> NSWindow? in
            guard doc.isSurplus else { return nil }
            return NSApp.windows.first { ObjectIdentifier($0) == wid }
        }
        guard !placeholders.isEmpty else { return }
        isClosingPlaceholders = true
        placeholders.forEach { $0.close() }
        isClosingPlaceholders = false
    }
}

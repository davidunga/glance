import AppKit
import UniformTypeIdentifiers

/// One rendering of one file: everything the web view needs, published as a
/// unit. `id` changes with every rendering, so two files with identical text
/// are still two pages.
struct RenderedPage {
    let html: String
    let fileURL: URL?
    let resources: DocumentResources
    var id: String { resources.token }

    static func empty() -> RenderedPage {
        RenderedPage(html: "", fileURL: nil, resources: DocumentResources(directory: nil))
    }
}

/// A problem to show above the document, with a way out of it.
struct DocumentNotice: Equatable {
    var text: String
    var retryURL: URL
}

/// The file shown in one window.
///
/// Reading and rendering happen off the main thread. A result is applied in
/// one step — text, path, title, page and watch state together — or not at
/// all, so the window never shows one file's text under another's name.
final class MarkdownDocument: ObservableObject {
    private static let appTitle = "Glance"

    @Published private(set) var page = RenderedPage.empty()
    /// What the title bar shows: the path, plus a marker when this window is
    /// showing raw source or a version that could not be refreshed.
    @Published private(set) var title = MarkdownDocument.appTitle
    @Published private(set) var notice: DocumentNotice?
    /// When true the file's unrendered source text is shown instead of the
    /// rendered document. Per-window view mode, reset whenever a different
    /// file is loaded into this window.
    @Published private(set) var showRaw = false
    /// True when the file has changed or gone but couldn't be read again, so
    /// what's on screen is the last good version.
    @Published private(set) var isStale = false

    private(set) var currentURL: URL?

    /// The file this window has committed to showing. Set the moment a file is
    /// claimed — loading finishes later, and without this marker a second file
    /// arriving in that gap would find the document still "empty" and land in
    /// the same window, leaving another window blank.
    private(set) var claimedURL: URL?

    /// Set when this document's window closes. AppKit discards its launch
    /// window the moment it learns a document is on the way, so a file
    /// arriving right then would otherwise be handed to a window that is on
    /// its way out — which resurrects it as a window SwiftUI has already
    /// stopped updating, while SwiftUI's replacement window sits empty. A
    /// detached document takes no more files.
    private(set) var isDetached = false
    private var isClosed = false

    /// True when this window has no file and none on the way.
    var isEmpty: Bool { currentURL == nil && claimedURL == nil }

    /// True when this window can still be given a file to show.
    var canClaimFile: Bool { isEmpty && !isDetached }

    /// Empty with nothing to say: safe to close as a launch leftover.
    var isSurplus: Bool { isEmpty && notice == nil }

    private let reader: DocumentReader
    private let access: FolderAccess
    private let queue = DispatchQueue(label: "document", qos: .userInitiated)

    private var contents: FileContents?
    private var wantsRaw = false
    /// Bumped whenever a different file is requested; results from before the
    /// bump are discarded.
    private var generation = 0
    private var pollTimer: Timer?
    private var pollInFlight = false
    private var failures = 0
    private var nextPoll = Date.distantPast
    private var accessObserver: NSObjectProtocol?

    static let pollInterval = 0.4

    init(reader: DocumentReader = .disk, access: FolderAccess = .shared) {
        self.reader = reader
        self.access = access
        accessObserver = NotificationCenter.default.addObserver(
            forName: FolderAccess.didChange, object: access, queue: .main
        ) { [weak self] _ in self?.rerender() }
    }

    deinit {
        pollTimer?.invalidate()
        accessObserver.map(NotificationCenter.default.removeObserver)
    }

    // MARK: Opening

    /// Reserve this window for `url` ahead of the actual load.
    func claim(_ url: URL) {
        claimedURL = url
        WindowManager.shared.track(self)
    }

    /// Show `url`. Until it has been read, and if it can't be, whatever is
    /// on screen stays exactly as it was.
    func load(_ url: URL) {
        claim(url)
        generation += 1
        let raw = url == currentURL ? wantsRaw : false
        read(url, raw: raw, force: true) { [self] error in
            claimedURL = currentURL
            notice = DocumentNotice(text: "Couldn’t open “\(url.lastPathComponent)”. \(error.message)", retryURL: url)
        }
    }

    /// Read the current file again, whether or not it seems to have changed.
    func reload() {
        guard let url = currentURL, claimedURL == url else { return }
        refresh(url, force: true)
    }

    func retry() {
        guard let notice else { return }
        if notice.retryURL == currentURL { reload() } else { load(notice.retryURL) }
    }

    func dismissNotice() { notice = nil }

    /// Flip between the rendered document and its raw source text.
    func toggleRaw() {
        guard currentURL != nil else { return }
        wantsRaw.toggle()
        rerender()
    }

    // MARK: Reading and committing

    private func refresh(_ url: URL, force: Bool) {
        read(url, raw: wantsRaw, force: force) { [self] error in
            failures += 1
            nextPoll = Date().addingTimeInterval(min(Self.pollInterval * pow(2, Double(failures - 1)), 10))
            // An editor replacing the file leaves a moment with no file, or
            // half of one; only a repeat failure is worth reporting.
            guard force || failures > 1 else { return }
            isStale = true
            notice = DocumentNotice(text: "Showing the last version that could be read. \(error.message)", retryURL: url)
            refreshTitle()
        }
    }

    private func read(_ url: URL, raw: Bool, force: Bool, onFailure: @escaping (DocumentError) -> Void) {
        let generation = generation, previous = contents
        queue.async { [weak self, reader, access] in
            let result = Result { () throws -> (FileContents, RenderedPage?) in
                let new = try reader.read(url)
                if !force, new.text == previous?.text { return (new, nil) }
                return (new, Self.render(new.text, url: url, raw: raw, access: access))
            }
            DispatchQueue.main.async {
                guard let self, generation == self.generation, !self.isClosed else { return }
                switch result {
                case .success(let (new, page)):
                    self.commit(new, page: page, url: url, raw: raw)
                case .failure(let error):
                    onFailure(error as? DocumentError ?? .other(error.localizedDescription))
                }
            }
        }
    }

    private func commit(_ new: FileContents, page: RenderedPage?, url: URL, raw: Bool) {
        let isNewFile = url != currentURL
        contents = new
        currentURL = url
        claimedURL = url
        failures = 0
        nextPoll = .distantPast
        isStale = false
        notice = nil
        if isNewFile { wantsRaw = raw }
        if raw != wantsRaw {
            // Toggled while this was being read: render the new text that way.
            page?.resources.revoke()
            rerender()
        } else if let page {
            show(page, raw: raw)
        }
        refreshTitle()
        WindowManager.shared.documentChanged(self)
        startPolling()
    }

    private func show(_ new: RenderedPage, raw: Bool) {
        page.resources.revoke()
        showRaw = raw
        page = new
    }

    /// Render the text already in hand again: raw toggled, or folder access
    /// changed.
    private func rerender() {
        guard let url = currentURL, let contents, !isClosed else { return }
        let raw = wantsRaw
        queue.async { [weak self, access] in
            let page = Self.render(contents.text, url: url, raw: raw, access: access)
            DispatchQueue.main.async {
                guard let self, !self.isClosed, url == self.currentURL, raw == self.wantsRaw,
                      contents.text == self.contents?.text
                else { page.resources.revoke(); return }
                self.show(page, raw: raw)
                self.refreshTitle()
            }
        }
    }

    private static func render(_ text: String, url: URL, raw: Bool, access: FolderAccess) -> RenderedPage {
        let resources = DocumentResources(directory: url.deletingLastPathComponent(), access: access)
        return RenderedPage(html: DocumentRenderer.render(text, url: url, raw: raw, images: resources),
                            fileURL: url, resources: resources)
    }

    private func refreshTitle() {
        guard let url = currentURL else { title = Self.appTitle; return }
        title = Self.displayTitle(for: url) + (showRaw ? " [raw]" : "") + (isStale ? " [not current]" : "")
    }

    /// Window title format: `.../parent2/parent1/filename.ext`. Shows just
    /// enough path context to disambiguate files with the same name across
    /// different directories without consuming the entire title bar.
    private static func displayTitle(for url: URL) -> String {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3 else {
            return "/" + parts.joined(separator: "/")
        }
        return ".../" + parts.suffix(3).joined(separator: "/")
    }

    // MARK: Watching

    var isPolling: Bool { pollTimer != nil }

    private func startPolling() {
        guard pollTimer == nil, !isClosed else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    private func poll() {
        // While another file is on its way in, this one is on its way out.
        guard let url = currentURL, claimedURL == url, !pollInFlight, Date() >= nextPoll else { return }
        pollInFlight = true
        queue.async { [weak self, reader] in
            let seen = try? reader.revision(url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollInFlight = false
                guard self.currentURL == url, self.claimedURL == url, !self.isClosed else { return }
                if seen == nil || seen != self.contents?.revision || self.failures > 0 {
                    self.refresh(url, force: false)
                }
            }
        }
    }

    /// The window closed: stop watching, drop work in progress and withdraw
    /// the page's access to local files.
    func detach() {
        isDetached = true
        isClosed = true
        generation += 1
        claimedURL = currentURL
        pollTimer?.invalidate()
        pollTimer = nil
        page.resources.revoke()
    }

    /// AppKit's discarded launch window can come back on screen after closing.
    /// Carry on with the file it has; it still takes no others by itself.
    func resumeIfNeeded() {
        guard isClosed else { return }
        isClosed = false
        pollInFlight = false
        reload()
        if currentURL != nil { startPolling() }
    }

    // MARK: Actions

    /// Shows an NSOpenPanel and returns the selected URL, or nil if cancelled.
    static func showOpenPanel(near directory: URL? = nil, message: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let directory { panel.directoryURL = directory }
        if let message { panel.message = message }
        let exts = ["md", "markdown", "mdown", "mkd", "mkdn", "txt", "csv", "tsv", "json"]
        let types = exts.compactMap { UTType(filenameExtension: $0) }
        // `.sourceCode` is the umbrella UTType for every code/script file the
        // system knows about, so it surfaces .py / .swift / .rs / etc. without
        // having to enumerate them by extension.
        panel.allowedContentTypes = types + [.plainText, .text, .sourceCode]
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func openInEditor() {
        if let url = currentURL { EditorLauncher.open(url) }
    }

    /// Present an app picker and open the current file with the selected
    /// app. Triggered by the ⌥-alternate "Open with…" context-menu item.
    /// The picked app is persisted in the config as the editor for this
    /// file's extension, so subsequent "Open in Editor" uses it.
    func openInChooser() {
        if let url = currentURL { EditorLauncher.choose(for: url) }
    }

    func copyPath() {
        guard let url = currentURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    func revealInFinder() {
        guard let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func allowImages() {
        access.request(near: currentURL?.deletingLastPathComponent())
    }

    /// Act on a link the user clicked.
    func follow(_ href: String) {
        switch LinkPolicy.decide(href, directory: currentURL?.deletingLastPathComponent()) {
        case .web(let url):
            NSWorkspace.shared.open(url)
        case .document(let url):
            openLinked(url)
        case .otherFile(let url):
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” can’t be shown here."
            alert.informativeText = "The link points to \(url.path)."
            alert.addButton(withTitle: "Reveal in Finder")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .reject:
            NSSound.beep()
        }
    }

    /// Open a linked file in its own window. Outside what the sandbox lets us
    /// read, the user picks it in a panel, which is what grants access.
    private func openLinked(_ url: URL) {
        var target = url
        do { _ = try reader.revision(url) } catch DocumentError.missing {
            notice = DocumentNotice(text: "The linked file “\(url.lastPathComponent)” wasn’t found.", retryURL: url)
            return
        } catch {}
        if Darwin.access(url.path, R_OK) != 0 {
            guard let chosen = Self.showOpenPanel(near: url.deletingLastPathComponent(),
                                                  message: "Select “\(url.lastPathComponent)” to allow it to be opened.")
            else { return }
            target = chosen
        }
        (NSApp.delegate as? AppDelegate)?.open(urls: [target])
    }
}

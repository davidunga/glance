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

/// One file, for as long as its window is open.
///
/// Reading and rendering happen off the main thread. A result is applied in
/// one step — text, page, title and watch state together — or not at all.
final class MarkdownDocument: ObservableObject {
    let url: URL

    @Published private(set) var page = RenderedPage.empty()
    /// What the title bar shows: the path, plus a marker when this window is
    /// showing raw source or a version that could not be refreshed.
    @Published private(set) var title: String
    /// When true the file's unrendered source text is shown instead of the
    /// rendered document.
    @Published private(set) var showRaw = false
    /// Set when the file has changed or gone but couldn't be read again, so
    /// what's on screen is the last good version.
    @Published private(set) var staleReason: String?
    var isStale: Bool { staleReason != nil }

    private let reader: DocumentReader
    private let access: FolderAccess
    private let queue = DispatchQueue(label: "document", qos: .userInitiated)

    private var contents: FileContents?
    private var wantsRaw = false
    private var isClosed = false
    private var pollTimer: Timer?
    private var pollInFlight = false
    private var failures = 0
    private var nextPoll = Date.distantPast
    private var accessObserver: NSObjectProtocol?

    static let pollInterval = 0.4

    init(url: URL, reader: DocumentReader = .disk, access: FolderAccess = .shared) {
        self.url = url
        self.reader = reader
        self.access = access
        title = Self.displayTitle(for: url)
        accessObserver = NotificationCenter.default.addObserver(
            forName: FolderAccess.didChange, object: access, queue: .main
        ) { [weak self] _ in self?.rerender() }
    }

    deinit {
        pollTimer?.invalidate()
        accessObserver.map(NotificationCenter.default.removeObserver)
    }

    /// First read. Reports nil once there is a page to show.
    func open(_ completion: @escaping (DocumentError?) -> Void) {
        read(force: true, onSuccess: { completion(nil) }, onFailure: completion)
    }

    /// Read the file again, whether or not it seems to have changed.
    func reload() { refresh(force: true) }

    /// Flip between the rendered document and its raw source text.
    func toggleRaw() {
        wantsRaw.toggle()
        rerender()
    }

    // MARK: Reading and committing

    private func refresh(force: Bool) {
        read(force: force) { [self] error in
            failures += 1
            nextPoll = Date().addingTimeInterval(min(Self.pollInterval * pow(2, Double(failures - 1)), 10))
            // An editor replacing the file leaves a moment with no file, or
            // half of one; only a repeat failure is worth reporting.
            guard force || failures > 1 else { return }
            staleReason = error.message
            refreshTitle()
        }
    }

    private func read(force: Bool, onSuccess: @escaping () -> Void = {},
                      onFailure: @escaping (DocumentError) -> Void) {
        let previous = contents, raw = wantsRaw
        queue.async { [weak self, url, reader, access] in
            let result = Result { () throws -> (FileContents, RenderedPage?) in
                let new = try reader.read(url)
                if !force, new.text == previous?.text { return (new, nil) }
                return (new, Self.render(new.text, url: url, raw: raw, access: access))
            }
            DispatchQueue.main.async {
                guard let self, !self.isClosed else { return }
                switch result {
                case .success(let (new, page)):
                    self.commit(new, page: page, raw: raw)
                    onSuccess()
                case .failure(let error):
                    onFailure(error as? DocumentError ?? .other(error.localizedDescription))
                }
            }
        }
    }

    private func commit(_ new: FileContents, page: RenderedPage?, raw: Bool) {
        contents = new
        failures = 0
        nextPoll = .distantPast
        staleReason = nil
        if raw != wantsRaw {
            // Toggled while this was being read: render the new text that way.
            page?.resources.revoke()
            rerender()
        } else if let page {
            show(page, raw: raw)
        }
        refreshTitle()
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
        guard let contents, !isClosed else { return }
        let raw = wantsRaw
        queue.async { [weak self, url, access] in
            let page = Self.render(contents.text, url: url, raw: raw, access: access)
            DispatchQueue.main.async {
                guard let self, !self.isClosed, raw == self.wantsRaw,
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
        guard !pollInFlight, Date() >= nextPoll else { return }
        pollInFlight = true
        queue.async { [weak self, url, reader] in
            let seen = try? reader.revision(url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollInFlight = false
                guard !self.isClosed else { return }
                if seen == nil || seen != self.contents?.revision || self.failures > 0 {
                    self.refresh(force: false)
                }
            }
        }
    }

    /// The window closed: stop watching, drop work in progress and withdraw
    /// the page's access to local files.
    func close() {
        isClosed = true
        pollTimer?.invalidate()
        pollTimer = nil
        page.resources.revoke()
    }

    // MARK: Actions

    static func makeOpenPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let exts = ["md", "markdown", "mdown", "mkd", "mkdn", "txt", "csv", "tsv", "json"]
        let types = exts.compactMap { UTType(filenameExtension: $0) }
        // `.sourceCode` is the umbrella UTType for every code/script file the
        // system knows about, so it surfaces .py / .swift / .rs / etc. without
        // having to enumerate them by extension.
        panel.allowedContentTypes = types + [.plainText, .text, .sourceCode]
        return panel
    }

    func openInEditor() {
        EditorLauncher.open(url)
    }

    /// Present an app picker and open the current file with the selected
    /// app. Triggered by the ⌥-alternate "Open with…" context-menu item.
    /// The picked app is persisted in the config as the editor for this
    /// file's extension, so subsequent "Open in Editor" uses it.
    func openInChooser() {
        EditorLauncher.choose(for: url)
    }

    func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func allowImages() {
        access.request(near: url.deletingLastPathComponent())
    }

    /// Act on a link the user clicked.
    func follow(_ href: String) {
        switch LinkPolicy.decide(href, directory: url.deletingLastPathComponent()) {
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
    private func openLinked(_ target: URL) {
        let exists = (try? reader.revision(target)) != nil
        guard exists, Darwin.access(target.path, R_OK) != 0 else {
            Documents.shared.open([target])
            return
        }
        let panel = Self.makeOpenPanel()
        panel.directoryURL = target.deletingLastPathComponent()
        panel.message = "Select “\(target.lastPathComponent)” to allow it to be opened."
        if panel.runModal() == .OK { Documents.shared.open(panel.urls) }
    }
}

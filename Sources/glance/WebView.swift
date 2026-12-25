import SwiftUI
import WebKit
import AppKit
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted by the File menu. Every web view hears it, so each one checks
    /// whether it is in the key window before acting.
    static let glanceExportPDF = Notification.Name("glance.exportPDF")
    static let glancePrint     = Notification.Name("glance.print")
}

/// WKWebView subclass that mirrors its window's `effectiveAppearance` when
/// it has no explicit forced appearance. SwiftUI's wrapper NSView caches its
/// own appearance and won't reliably forward window-level changes, so simply
/// setting `webView.appearance = nil` and hoping inheritance works leaves the
/// content stale until something else triggers a relayout. Observing the
/// window directly fixes that.
final class GlanceWebView: WKWebView {
    /// `.aqua` / `.darkAqua` to pin the appearance, `nil` to follow the
    /// hosting window's `effectiveAppearance` automatically.
    var forcedAppearance: NSAppearance.Name? {
        didSet { applyAppearance() }
    }

    /// The document shown in this web view's window.
    ///
    /// Context-menu commands used to go out as app-wide notifications, which
    /// meant every open window acted on them at once — toggling raw view in
    /// one window toggled it everywhere, and "Copy Path" copied whichever
    /// window answered last. Reaching the document directly keeps each menu
    /// where it was opened.
    private var document: MarkdownDocument? {
        guard let window else { return nil }
        return WindowManager.shared.document(for: window)
    }

    private var windowAppearanceObservation: NSKeyValueObservation?
    private weak var observedWindow: NSWindow?

    /// WKWebView's internals call `registerForDraggedTypes` repeatedly (on
    /// init, after viewDidMoveToWindow, after page loads, …). A one-shot
    /// `unregisterDraggedTypes()` call gets clobbered the next time WebKit
    /// re-registers. Overriding the entry point to a no-op guarantees this
    /// view never accepts drags, so file drops fall through to SwiftUI's
    /// `.onDrop` handler on the host view.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
        // intentionally empty
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowAppearance()
        applyAppearance()
    }

    /// Point the appearance observation at the window this view is actually
    /// in. Called from `viewDidMoveToWindow` *and* from every `updateNSView`,
    /// because AppKit hands this view a different window than it started with
    /// — SwiftUI swaps windows during launch — and a view that happened to be
    /// window-less the last time this ran would otherwise never track
    /// appearance again, leaving the page stuck in the scheme it first
    /// rendered while every other window follows along.
    func observeWindowAppearance() {
        guard observedWindow !== window else { return }
        windowAppearanceObservation?.invalidate()
        observedWindow = window
        windowAppearanceObservation = window?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            self?.applyAppearance()
        }
    }

    // MARK: - Context menu

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()

        // Keep-on-top toggle. Reflects the current window level with a
        // checkmark; the action flips it.
        let keepOnTop = NSMenuItem(title: "Keep on Top",
                                   action: #selector(toggleKeepOnTop),
                                   keyEquivalent: "")
        keepOnTop.state = (window?.level == .floating) ? .on : .off
        menu.addItem(keepOnTop)

        menu.addItem(.separator())

        menu.addItem(withTitle: "Copy Path",
                     action: #selector(copyPath), keyEquivalent: "")

        menu.addItem(withTitle: "Reveal in Finder",
                     action: #selector(revealInFinder), keyEquivalent: "")

        menu.addItem(withTitle: "Open in Editor",
                     action: #selector(openInEditor), keyEquivalent: "")

        // Alternate: appears in place of "Open in Editor" while ⌥ is held,
        // letting the user pick a different app to open the file with.
        let openInOther = NSMenuItem(title: "Open with…",
                                      action: #selector(openInChooser),
                                      keyEquivalent: "")
        openInOther.keyEquivalentModifierMask = .option
        openInOther.isAlternate = true
        menu.addItem(openInOther)

        menu.addItem(.separator())

        // Toggles between the rendered document and its unmodified source
        // text; the checkmark reflects which one is on screen.
        let showRaw = NSMenuItem(title: "Show as Raw",
                                 action: #selector(toggleRaw),
                                 keyEquivalent: "")
        showRaw.state = (document?.showRaw ?? false) ? .on : .off
        menu.addItem(showRaw)
    }

    @objc private func toggleRaw()      { document?.toggleRaw() }
    @objc private func copyPath()       { document?.copyPath() }
    @objc private func revealInFinder() { document?.revealInFinder() }
    @objc private func openInEditor()   { document?.openInEditor() }
    @objc private func openInChooser()  { document?.openInChooser() }

    @objc private func toggleKeepOnTop() {
        guard let window else { return }
        // `.floating` pins the window above regular app windows; `.normal` is
        // the default. We flip between just these two — other levels
        // (statusBar, modalPanel, …) would change stacking behavior in ways
        // users wouldn't expect from a "keep on top" toggle.
        window.level = (window.level == .floating) ? .normal : .floating
    }

    // MARK: - Appearance

    private func applyAppearance() {
        let name: NSAppearance.Name
        if let forced = forcedAppearance {
            name = forced
        } else {
            // No window yet (mid-launch, or between window swaps): fall back
            // to the app's own appearance rather than assuming light, which
            // would render a dark-mode document on a white page.
            let source = window?.effectiveAppearance ?? NSApp.effectiveAppearance
            name = source.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        }
        if appearance?.name != name {
            appearance = NSAppearance(named: name)
        }
    }
}

/// Outside this module, `WebView` alone could also mean WebKit's old class.
typealias PageCoordinator = WebView.Coordinator

struct WebView: NSViewRepresentable {
    let page: RenderedPage
    let document: MarkdownDocument
    let style: PageStyle
    /// `nil` for the System theme. When non-nil we pin WKWebView's appearance
    /// so `prefers-color-scheme` resolves to the user's choice. When nil the
    /// view tracks its window's `effectiveAppearance` via KVO (see
    /// `GlanceWebView`), so OS / in-app theme changes propagate live.
    let themeOverride: ColorScheme?
    let findController: FindController

    func makeCoordinator() -> Coordinator { Coordinator(document: document) }

    func makeNSView(context: Context) -> GlanceWebView {
        let view = context.coordinator.makeWebView()
        context.coordinator.bind(findController: findController)
        context.coordinator.installNotificationHandlers()
        return view
    }

    func updateNSView(_ webView: GlanceWebView, context: Context) {
        // Re-bind in case SwiftUI handed us a different controller instance.
        context.coordinator.bind(findController: findController)
        webView.observeWindowAppearance()

        // Theme: Light/Dark pin the appearance, System (nil) lets GlanceWebView
        // mirror its window's effectiveAppearance via KVO.
        switch themeOverride {
        case .light: webView.forcedAppearance = .aqua
        case .dark:  webView.forcedAppearance = .darkAqua
        case .none:  webView.forcedAppearance = nil
        @unknown default: webView.forcedAppearance = nil
        }
        context.coordinator.show(page, style: style)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        private weak var document: MarkdownDocument?
        private let scroll: ScrollStore
        private let images = ResourceSchemeHandler()

        private var page: RenderedPage?
        private var style: PageStyle?
        /// The page that has finished loading and been scrolled into place.
        private(set) var settledPage: String?
        /// The page being replaced: its parting scroll offset arrives after
        /// its successor has started loading.
        private var previousPage: RenderedPage?
        private var startingLoad = false

        private weak var findController: FindController?
        private var observers: [NSObjectProtocol] = []

        init(document: MarkdownDocument, scroll: ScrollStore = .shared) {
            self.document = document
            self.scroll = scroll
        }

        func makeWebView() -> GlanceWebView {
            let view = GlanceWebView(frame: .zero, configuration:
                PageShell.makeConfiguration(handler: self, resources: images))
            view.navigationDelegate = self
            webView = view
            return view
        }

        func show(_ new: RenderedPage, style newStyle: PageStyle) {
            guard let webView else { return }
            if page?.id == new.id {
                if style != newStyle {
                    style = newStyle
                    PageShell.apply(newStyle, to: webView)
                }
                return
            }
            if settledPage == page?.id { previousPage = page }
            page = new
            style = newStyle
            load()
        }

        private func load() {
            guard let webView, let page, let style else { return }
            settledPage = nil
            images.resources = page.resources
            startingLoad = true
            // No base URL: the page has no location of its own, and every
            // link and image is resolved natively.
            webView.loadHTMLString(PageShell.html(for: page, style: style), baseURL: nil)
        }

        // MARK: - Page actions

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.webView === webView, message.world == PageShell.world, message.frameInfo.isMainFrame
            else { return }
            receive(message.body)
        }

        func receive(_ body: Any) {
            guard let (id, action) = PageAction.parse(body) else { return }
            if case .scrolled(let y) = action {
                // Offsets seen before the restored position is in place mean
                // nothing.
                let source = id == settledPage ? page : (id == previousPage?.id ? previousPage : nil)
                if let path = source?.fileURL?.path { scroll.save(y, for: path) }
                return
            }
            guard id == page?.id else { return }
            switch action {
            case .copy(let text):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            case .link(let href): document?.follow(href)
            case .allowImages:    document?.allowImages()
            case .scrolled:       break
            }
        }

        func bind(findController: FindController) {
            guard self.findController !== findController else { return }
            self.findController = findController
            findController.attach { [weak self] query, backwards in
                self?.runFind(query, backwards: backwards)
            }
        }

        private func runFind(_ query: String, backwards: Bool) {
            guard let webView = webView, !query.isEmpty else {
                findController?.matchFound = true
                return
            }
            let config = WKFindConfiguration()
            config.backwards = backwards
            config.caseSensitive = false
            config.wraps = true
            webView.find(query, configuration: config) { [weak self] result in
                self?.findController?.matchFound = result.matchFound
            }
        }

        func installNotificationHandlers() {
            guard observers.isEmpty else { return }
            let nc = NotificationCenter.default
            // Both notifications reach every window's coordinator; only the
            // focused one should put up a dialog.
            observers.append(nc.addObserver(forName: .glanceExportPDF, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.webView?.window?.isKeyWindow == true, self.canOutput() else { return }
                self.exportPDF()
            })
            observers.append(nc.addObserver(forName: .glancePrint, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.webView?.window?.isKeyWindow == true, self.canOutput() else { return }
                self.printDocument()
            })
        }

        /// Printing or exporting must produce the file as it is now.
        private func canOutput() -> Bool {
            guard let document, page?.id == document.page.id, settledPage == page?.id else {
                NSSound.beep()
                return false
            }
            guard document.isStale else { return true }
            let alert = NSAlert()
            alert.messageText = "This isn’t the current version of the file."
            alert.informativeText = "The file couldn’t be read again. Reload it before printing or exporting."
            alert.runModal()
            return false
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        // MARK: - Navigation

        /// The only navigation there is: the page we just asked for.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let ours = startingLoad
                && navigationAction.navigationType == .other
                && navigationAction.targetFrame?.isMainFrame == true
                && navigationAction.request.url?.absoluteString == "about:blank"
            if ours { startingLoad = false }
            decisionHandler(ours ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let page, let style else { return }
            // A setting may have changed while the page was loading.
            PageShell.apply(style, to: webView)
            let y = page.fileURL.map { scroll.offset(for: $0.path) } ?? 0
            webView.callAsyncJavaScript(
                "if (document.documentElement.getAttribute('data-page') !== page) return false;"
                + "if (y > 0) window.scrollTo(0, y); return true;",
                arguments: ["page": page.id, "y": y], in: nil, in: PageShell.world
            ) { [weak self] result in
                guard let self, case .success(let done) = result, done as? Bool == true,
                      self.page?.id == page.id else { return }
                self.settledPage = page.id
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }

        // MARK: PDF export

        private func exportPDF() {
            guard let webView = webView else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.canCreateDirectories = true
            let suggested = (webView.window?.title.isEmpty == false ? webView.window!.title : "Document")
            panel.nameFieldStringValue = "\(suggested).pdf"
            guard panel.runModal() == .OK, let url = panel.url else { return }

            let cfg = WKPDFConfiguration()
            webView.createPDF(configuration: cfg) { result in
                switch result {
                case .success(let data):
                    do { try data.write(to: url) }
                    catch { NSAlert(error: error).runModal() }
                case .failure(let error):
                    NSAlert(error: error).runModal()
                }
            }
        }

        // MARK: Print

        private func printDocument() {
            guard let webView = webView, let window = webView.window else { return }
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            info.topMargin = 36
            info.bottomMargin = 36
            info.leftMargin = 36
            info.rightMargin = 36
            let op = webView.printOperation(with: info)
            op.view?.frame = webView.bounds
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        }
    }
}

// MARK: - Image scheme handler

/// Serves the current document's images to its page. Holds no authority of
/// its own: every request is answered by `DocumentResources`.
final class ResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    var resources: DocumentResources?
    private var active = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let resources else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let id = ObjectIdentifier(task)
        active.insert(id)
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = resources.load(url)
            DispatchQueue.main.async { [weak self] in
                // A stopped task must not be touched again.
                guard let self, self.active.remove(id) != nil else { return }
                guard let loaded else {
                    task.didFailWithError(URLError(.noPermissionsToReadFile))
                    return
                }
                task.didReceive(URLResponse(url: url, mimeType: loaded.mime,
                                            expectedContentLength: loaded.data.count, textEncodingName: nil))
                task.didReceive(loaded.data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }
}

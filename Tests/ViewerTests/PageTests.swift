import AppKit
import Testing
import WebKit
@testable import vu

/// A real web view driven through the real coordinator.
@MainActor @Suite(.serialized) struct Pages {
    let box: Sandbox
    let access: FolderAccess
    let scroll: ScrollStore
    let doc: MarkdownDocument
    let coordinator: PageCoordinator
    let view: GlanceWebView
    let style = PageStyle(fontSize: 16, fontFamily: .sans, pageWidth: .narrow)

    init() throws {
        _ = NSApplication.shared
        PageShell.resourceDirectory = resources
        box = try Sandbox()
        access = FolderAccess(defaults: box.defaults)
        scroll = ScrollStore(defaults: box.defaults)
        doc = MarkdownDocument(access: access)
        coordinator = PageCoordinator(document: doc, scroll: scroll)
        view = coordinator.makeWebView()
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    }

    private func show(_ url: URL) async {
        doc.load(url)
        #expect(await eventually { doc.currentURL == url })
        await present()
    }

    private func present() async {
        coordinator.show(doc.page, style: style)
        #expect(await eventually { coordinator.settledPage == doc.page.id })
    }

    private func js(_ s: String) async throws -> Any? {
        try await view.callAsyncJavaScript("return (\(s));", contentWorld: PageShell.world)
    }

    @Test func safeFixtureIsHighlightedWithCopyButtons() async throws {
        await show(fixtures.appendingPathComponent("safe.md"))
        #expect(try await js("document.querySelectorAll('pre code .hljs-keyword').length") as? Int ?? 0 > 0)
        #expect(try await js("document.querySelectorAll('.glance-copy').length") as? Int ?? 0 > 0)
        #expect(try await js("!!document.getElementById('details')") as? Bool == true)
        #expect(try await js("document.body.innerText.includes('ש')") as? Bool == true)
        let found = try await view.find("strong", configuration: WKFindConfiguration())
        #expect(found.matchFound)
    }

    @Test func aHostilePageCanDoNothing() async throws {
        let before = NSPasteboard.general.changeCount
        // Bypass the renderer: even live markup must be harmless.
        let hostile = """
        <script>document.title='pwned'; try { webkit.messageHandlers.viewer.postMessage({}) } catch (e) {}</script>
        <img src="x" onerror="document.title='pwned'"><img id="remote" src="http://127.0.0.1:9/x.png">
        <meta http-equiv="refresh" content="0;url=https://example.com/"><iframe src="file:///etc/passwd"></iframe>
        <a id="l" href="https://example.com/">x</a><pre><code>copy me</code></pre>
        """
        let page = RenderedPage(html: hostile, fileURL: nil, resources: DocumentResources(directory: nil, access: access))
        coordinator.show(page, style: style)
        #expect(await eventually { coordinator.settledPage == page.id })
        _ = try await js("(document.getElementById('l').click(), document.querySelector('.glance-copy').click(), 1)")
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(view.title != "pwned")
        #expect(view.url?.absoluteString == "about:blank")
        #expect(NSPasteboard.general.changeCount == before)
        let seen = try await view.callAsyncJavaScript("return typeof (window.webkit||{}).messageHandlers?.viewer", contentWorld: .page)
        #expect(seen as? String == "undefined")
    }

    @Test func identicalTextInTwoFoldersIsTwoPages() async throws {
        access.grant(fixtures)
        let a = fixtures.appendingPathComponent("A/same.md"), b = fixtures.appendingPathComponent("B/same.md")
        func image() async throws -> String {
            try await js("document.querySelector('img').src") as? String ?? ""
        }
        func pixels() async throws -> Data {
            let url = try #require(URL(string: try await image()))
            return try #require(doc.page.resources.load(url)).data
        }
        await show(a)
        let first = try await pixels(), firstSource = try await image()
        #expect(try await js("document.querySelector('img').naturalWidth") as? Int ?? 0 > 0)
        await show(b)
        #expect(try await pixels() != first)
        #expect(try await js("document.querySelector('img').naturalWidth") as? Int ?? 0 > 0)
        #expect(doc.page.resources.load(URL(string: firstSource)!) == nil)

        access.revokeAll()
        #expect(await eventually { doc.page.html.contains("glance-allow") })
        await present()
        #expect(try await js("document.querySelectorAll('img').length") as? Int == 0)
        #expect(try await js("document.querySelectorAll('.glance-allow').length") as? Int == 1)
        doc.detach()
    }

    @Test func scrollIsPerFileAndReturnsToTop() async throws {
        let a = fixtures.appendingPathComponent("A/same.md"), b = fixtures.appendingPathComponent("B/same.md")
        await show(a)
        _ = try await js("(window.scrollTo(0, 600), 1)")
        #expect(await eventually { scroll.offset(for: a.path) == 600 })
        await show(b)
        #expect(try await js("window.scrollY") as? Double == 0)
        await show(a)
        #expect(try await js("window.scrollY") as? Double == 600)
        _ = try await js("(window.scrollTo(0, 0), 1)")
        #expect(await eventually { scroll.offset(for: a.path) == 0 })
        await show(b)
        await show(a)
        #expect(try await js("window.scrollY") as? Double == 0)
        // A message naming a page that isn't current is ignored.
        coordinator.receive(["page": "someone-else", "kind": "scroll", "value": 99])
        #expect(scroll.offset(for: a.path) == 0 && scroll.offset(for: b.path) == 0)
        doc.detach()
    }

    @Test func styleChangesInPlaceAndPDFWorks() async throws {
        await show(fixtures.appendingPathComponent("safe.md"))
        coordinator.show(doc.page, style: PageStyle(fontSize: 22, fontFamily: .serif, pageWidth: .wide))
        #expect(try await js("getComputedStyle(document.body).fontSize") as? String == "22px")
        #expect(try await js("getComputedStyle(document.querySelector('main')).maxWidth") as? String == "92%")
        let pdf = try await view.pdf()
        #expect(pdf.starts(with: Data("%PDF".utf8)))
        doc.detach()
    }

    /// A new window starts on a blank page and gets its file moments later,
    /// often before the blank one has finished loading.
    @Test func aPageShownDuringAnotherLoadStillAppears() async throws {
        let access = access
        func page(_ text: String) -> RenderedPage {
            RenderedPage(html: "<p>\(text)</p>", fileURL: nil, resources: DocumentResources(directory: nil, access: access))
        }
        coordinator.show(.empty(), style: style)
        coordinator.show(page("first"), style: style)
        let last = page("last")
        coordinator.show(last, style: style)
        #expect(await eventually(4) { coordinator.settledPage == last.id })
        #expect(try await js("document.body.innerText.trim()") as? String == "last")
    }

    @Test func messagesAreValidated() {
        #expect(PageAction.parse("text") == nil)
        #expect(PageAction.parse(["page": "p", "kind": "run", "value": "x"]) == nil)
        #expect(PageAction.parse(["page": "p", "kind": "link", "value": 3]) == nil)
        #expect(PageAction.parse(["page": "p", "kind": "scroll", "value": Double.infinity]) == nil)
        #expect(PageAction.parse(["page": "p", "kind": "link", "value": "a.md"])?.action == .link("a.md"))
    }
}

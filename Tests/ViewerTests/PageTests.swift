import AppKit
import Testing
import WebKit
@testable import vu

/// A real web view driven through the real coordinator.
@MainActor @Suite(.serialized) struct Pages {
    let box: Sandbox
    let access: FolderAccess
    let scroll: ScrollStore
    let style = PageStyle(fontSize: 16, fontFamily: .sans, pageWidth: .narrow)

    init() throws {
        _ = NSApplication.shared
        PageShell.resourceDirectory = resources
        box = try Sandbox()
        access = FolderAccess(defaults: box.defaults)
        scroll = ScrollStore(defaults: box.defaults)
    }

    /// A document in a web view, as a window holds it.
    @MainActor final class Shown {
        let doc: MarkdownDocument
        let coordinator: PageCoordinator
        let view: GlanceWebView
        let style = PageStyle(fontSize: 16, fontFamily: .sans, pageWidth: .narrow)

        init(_ url: URL, _ access: FolderAccess, _ scroll: ScrollStore) {
            doc = MarkdownDocument(url: url, access: access)
            coordinator = PageCoordinator(document: doc, scroll: scroll)
            view = coordinator.makeWebView()
            view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        }
        func present() async {
            coordinator.show(doc.page, style: style)
            #expect(await eventually { coordinator.settledPage == doc.page.id })
        }
        func js(_ s: String) async throws -> Any? {
            try await view.callAsyncJavaScript("return (\(s));", contentWorld: PageShell.world)
        }
        deinit { let doc = doc; Task { @MainActor in doc.close() } }
    }

    private func show(_ url: URL) async -> Shown {
        let shown = Shown(url, access, scroll)
        shown.doc.open { _ in }
        #expect(await eventually { shown.doc.page.fileURL == url })
        await shown.present()
        return shown
    }

    private func bare() -> Shown { Shown(URL(fileURLWithPath: "/none.md"), access, scroll) }

    @Test func safeFixtureIsHighlightedWithCopyButtons() async throws {
        let s = await show(fixtures.appendingPathComponent("safe.md"))
        #expect(try await s.js("document.querySelectorAll('pre code .hljs-keyword').length") as? Int ?? 0 > 0)
        #expect(try await s.js("document.querySelectorAll('.glance-copy').length") as? Int ?? 0 > 0)
        #expect(try await s.js("!!document.getElementById('details')") as? Bool == true)
        #expect(try await s.js("document.body.innerText.includes('ש')") as? Bool == true)
        let found = try await s.view.find("strong", configuration: WKFindConfiguration())
        #expect(found.matchFound)
    }

    @Test func aHostilePageCanDoNothing() async throws {
        let before = NSPasteboard.general.changeCount
        let s = bare()
        // Bypass the renderer: even live markup must be harmless.
        let hostile = """
        <script>document.title='pwned'; try { webkit.messageHandlers.viewer.postMessage({}) } catch (e) {}</script>
        <img src="x" onerror="document.title='pwned'"><img id="remote" src="http://127.0.0.1:9/x.png">
        <meta http-equiv="refresh" content="0;url=https://example.com/"><iframe src="file:///etc/passwd"></iframe>
        <a id="l" href="https://example.com/">x</a><pre><code>copy me</code></pre>
        """
        let page = RenderedPage(html: hostile, fileURL: nil, resources: DocumentResources(directory: nil, access: access))
        s.coordinator.show(page, style: style)
        #expect(await eventually { s.coordinator.settledPage == page.id })
        _ = try await s.js("(document.getElementById('l').click(), document.querySelector('.glance-copy').click(), 1)")
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(s.view.title != "pwned")
        #expect(s.view.url?.absoluteString == "about:blank")
        #expect(NSPasteboard.general.changeCount == before)
        let seen = try await s.view.callAsyncJavaScript("return typeof (window.webkit||{}).messageHandlers?.viewer", contentWorld: .page)
        #expect(seen as? String == "undefined")
    }

    @Test func identicalTextInTwoFoldersIsTwoPages() async throws {
        access.grant(fixtures)
        func pixels(_ s: Shown) async throws -> Data {
            #expect(try await s.js("document.querySelector('img').naturalWidth") as? Int ?? 0 > 0)
            let url = try #require(URL(string: try await s.js("document.querySelector('img').src") as? String ?? ""))
            return try #require(s.doc.page.resources.load(url)).data
        }
        let a = await show(fixtures.appendingPathComponent("A/same.md"))
        let b = await show(fixtures.appendingPathComponent("B/same.md"))
        #expect(try await pixels(a) != pixels(b))

        access.revokeAll()
        #expect(await eventually { a.doc.page.html.contains("glance-allow") })
        await a.present()
        #expect(try await a.js("document.querySelectorAll('img').length") as? Int == 0)
        #expect(try await a.js("document.querySelectorAll('.glance-allow').length") as? Int == 1)
    }

    @Test func scrollIsRememberedAndReturnsToTop() async throws {
        let a = fixtures.appendingPathComponent("A/same.md"), b = fixtures.appendingPathComponent("B/same.md")
        var s = await show(a)
        _ = try await s.js("(window.scrollTo(0, 600), 1)")
        #expect(await eventually { scroll.offset(for: a.path) == 600 })
        s = await show(b)
        #expect(try await s.js("window.scrollY") as? Double == 0)
        s = await show(a)
        #expect(try await s.js("window.scrollY") as? Double == 600)
        _ = try await s.js("(window.scrollTo(0, 0), 1)")
        #expect(await eventually { scroll.offset(for: a.path) == 0 })
        // A message naming a page that isn't current is ignored.
        s.coordinator.receive(["page": "someone-else", "kind": "scroll", "value": 99])
        #expect(scroll.offset(for: a.path) == 0 && scroll.offset(for: b.path) == 0)
    }

    @Test func styleChangesInPlaceAndPDFWorks() async throws {
        let s = await show(fixtures.appendingPathComponent("safe.md"))
        s.coordinator.show(s.doc.page, style: PageStyle(fontSize: 22, fontFamily: .serif, pageWidth: .wide))
        #expect(try await s.js("getComputedStyle(document.body).fontSize") as? String == "22px")
        #expect(try await s.js("getComputedStyle(document.querySelector('main')).maxWidth") as? String == "92%")
        let pdf = try await s.view.pdf()
        #expect(pdf.starts(with: Data("%PDF".utf8)))
    }

    /// A new window starts on a blank page and gets its file moments later,
    /// often before the blank one has finished loading.
    @Test func aPageShownDuringAnotherLoadStillAppears() async throws {
        let access = access, s = bare()
        func page(_ text: String) -> RenderedPage {
            RenderedPage(html: "<p>\(text)</p>", fileURL: nil, resources: DocumentResources(directory: nil, access: access))
        }
        s.coordinator.show(.empty(), style: style)
        s.coordinator.show(page("first"), style: style)
        let last = page("last")
        s.coordinator.show(last, style: style)
        #expect(await eventually(4) { s.coordinator.settledPage == last.id })
        #expect(try await s.js("document.body.innerText.trim()") as? String == "last")
    }

    @Test func messagesAreValidated() {
        #expect(PageAction.parse("text") == nil)
        #expect(PageAction.parse(["page": "p", "kind": "run", "value": "x"]) == nil)
        #expect(PageAction.parse(["page": "p", "kind": "link", "value": 3]) == nil)
        #expect(PageAction.parse(["page": "p", "kind": "scroll", "value": Double.infinity]) == nil)
        #expect(PageAction.parse(["page": "p", "kind": "link", "value": "a.md"])?.action == .link("a.md"))
    }
}

import Foundation
import WebKit

struct PageStyle: Equatable {
    var fontSize: Double
    var fontFamily: FontFamily
    var pageWidth: PageWidth

    var properties: [(name: String, value: String)] {
        [("--glance-font-size", "\(Int(FontSize.clamped(fontSize)))px"),
         ("--glance-font-family", fontFamily.cssStack),
         ("--glance-page-width", pageWidth.cssMaxWidth)]
    }
}

/// Something the user did in the page, as reported by our own script.
enum PageAction: Equatable {
    case link(String)
    case copy(String)
    case allowImages
    case scrolled(Double)

    static let maxCopy = 100 * 1024 * 1024

    /// The document's own scripts never run, but the DOM our script reads is
    /// still the document's, so nothing here is taken on trust.
    static func parse(_ body: Any) -> (page: String, action: PageAction)? {
        guard let body = body as? [String: Any], let page = body["page"] as? String,
              let kind = body["kind"] as? String else { return nil }
        switch kind {
        case "link":
            guard let href = body["value"] as? String, href.utf8.count <= LinkPolicy.maxLength else { return nil }
            return (page, .link(href))
        case "copy":
            guard let text = body["value"] as? String, text.utf8.count <= maxCopy else { return nil }
            return (page, .copy(text))
        case "allow":
            return (page, .allowImages)
        case "scroll":
            guard let y = (body["value"] as? NSNumber)?.doubleValue, y.isFinite else { return nil }
            return (page, .scrolled(y))
        default:
            return nil
        }
    }
}

/// The HTML page around a rendered document, and the script that serves it.
///
/// Scripts in the page itself are off, both by WebKit setting and by content
/// security policy. Highlighting, copy buttons and link handling run in a
/// separate content world, the only one the native message handler exists in.
enum PageShell {
    static let world = WKContentWorld.world(name: "viewer")
    static let handlerName = "viewer"

    static let policy = "default-src 'none'; img-src \(DocumentResources.scheme): data:; "
        + "style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    static func makeConfiguration(handler: WKScriptMessageHandler,
                                  resources: WKURLSchemeHandler) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(resources, forURLScheme: DocumentResources.scheme)
        config.userContentController.add(handler, contentWorld: world, name: handlerName)
        for source in [hljsJS, pageJS] {
            config.userContentController.addUserScript(WKUserScript(
                source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        }
        return config
    }

    static func html(for page: RenderedPage, style: PageStyle) -> String {
        """
        <!doctype html>
        <html data-page="\(page.id)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root {
        \(style.properties.map { "\($0.name): \($0.value);" }.joined(separator: "\n"))
        }
        \(css)
        \(hljsLightCSS)
        @media (prefers-color-scheme: dark) {
        \(hljsDarkCSS)
        }
        </style>
        </head>
        <body><main>\(page.html)</main></body>
        </html>
        """
    }

    /// Restyle a page in place: no reload, no scroll jump.
    static func apply(_ style: PageStyle, to webView: WKWebView) {
        let values = Dictionary(uniqueKeysWithValues: style.properties.map { ($0.name, $0.value) })
        webView.callAsyncJavaScript(
            "for (const k in values) document.documentElement.style.setProperty(k, values[k]);",
            arguments: ["values": values], in: nil, in: world, completionHandler: nil)
    }

    // MARK: Script

    static let pageJS = """
    (function () {
        var root = document.documentElement;
        var page = root.getAttribute('data-page');
        if (!page) return;
        function post(kind, value) {
            window.webkit.messageHandlers.\(handlerName).postMessage({ page: page, kind: kind, value: value });
        }
        if (window.hljs) {
            document.querySelectorAll('pre code').forEach(function (el) { hljs.highlightElement(el); });
        }

        // Links never navigate. Fragments scroll here; the rest is reported,
        // and only for a real click.
        function follow(event) {
            var link = event.target.closest && event.target.closest('a');
            if (!link) return;
            event.preventDefault();
            var href = link.getAttribute('href');
            if (!event.isTrusted || !href) return;
            if (href.charAt(0) !== '#') { post('link', href); return; }
            var name = href.slice(1);
            try { name = decodeURIComponent(name); } catch (e) {}
            var target = document.getElementById(name) || document.getElementById(name.toLowerCase());
            if (target) target.scrollIntoView(); else if (!name || name === 'top') window.scrollTo(0, 0);
        }
        document.addEventListener('click', follow, true);
        document.addEventListener('auxclick', follow, true);
        document.querySelectorAll('.glance-allow').forEach(function (button) {
            button.addEventListener('click', function (event) { if (event.isTrusted) post('allow'); });
        });

        // An icon-only copy button on every code block, including the single
        // big block that whole-file views (source, JSON, raw) render.
        var COPY = '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><rect x="5.5" y="5.5" width="8" height="8" rx="1.5"/><path d="M10.5 3.5 A1.5 1.5 0 0 0 9 2.5 H4 A1.5 1.5 0 0 0 2.5 4 v5 a1.5 1.5 0 0 0 1 1"/></svg>';
        var DONE = '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M3 8.5 6.2 11.7 13 5"/></svg>';
        document.querySelectorAll('pre').forEach(function (pre) {
            var button = document.createElement('button');
            button.className = 'glance-copy';
            button.type = 'button';
            button.title = 'Copy';
            button.setAttribute('aria-label', 'Copy code');
            button.innerHTML = COPY;
            button.addEventListener('click', function (event) {
                event.preventDefault();
                event.stopPropagation();
                if (!event.isTrusted) return;
                post('copy', (pre.querySelector('code') || pre).innerText);
                button.innerHTML = DONE;
                button.classList.add('copied');
                setTimeout(function () {
                    button.innerHTML = COPY;
                    button.classList.remove('copied');
                }, 1200);
            });
            pre.appendChild(button);
        });

        var pending = null;
        window.addEventListener('scroll', function () {
            if (pending) return;
            pending = setTimeout(function () { pending = null; post('scroll', window.scrollY); }, 100);
        }, { passive: true });
        window.addEventListener('pagehide', function () {
            if (pending) { clearTimeout(pending); pending = null; post('scroll', window.scrollY); }
        });
    })();
    """

    // MARK: Bundled assets

    /// Where the highlighting files are. Tests point this at the source tree.
    static var resourceDirectory = Bundle.main.resourceURL

    static let hljsJS:       String = loadResource("highlight.min.js")
    static let hljsLightCSS: String = loadResource("atom-one-light.min.css")
    static let hljsDarkCSS:  String = loadResource("atom-one-dark.min.css")

    private static func loadResource(_ name: String) -> String {
        guard let url = resourceDirectory?.appendingPathComponent(name),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            // build.sh refuses to produce a bundle without these.
            NSLog("Missing resource %@: code will not be highlighted", name)
            return ""
        }
        return content
    }

    // MARK: Page CSS

    static let css = """
    :root { color-scheme: light dark; }
    html, body {
        margin: 0;
        padding: 0;
        -webkit-font-smoothing: antialiased;
    }
    body {
        font: var(--glance-font-size, 16px)/1.65 var(--glance-font-family, -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif);
        color: #1d1d1f;
        background: #ffffff;
    }
    main {
        max-width: var(--glance-page-width, 720px);
        margin: 56px auto 96px;
        padding: 0 32px;
    }
    h1, h2, h3, h4, h5, h6 {
        font-family: var(--glance-font-family, -apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif);
        font-weight: 600;
        line-height: 1.2;
        margin: 1.6em 0 0.5em;
        letter-spacing: -0.011em;
    }
    h1 { font-size: 2.1em; letter-spacing: -0.022em; margin-top: 0.2em; }
    h2 { font-size: 1.55em; }
    h3 { font-size: 1.25em; }
    h4 { font-size: 1.05em; }
    p  { margin: 0 0 1em; }
    a  { color: #0066cc; text-decoration: none; }
    a:hover { text-decoration: underline; }
    strong { font-weight: 600; }
    em { font-style: italic; }
    code {
        font: 0.88em/1.5 "SF Mono", ui-monospace, Menlo, monospace;
        background: rgba(0,0,0,0.055);
        padding: 0.15em 0.4em;
        border-radius: 5px;
    }
    pre {
        position: relative;
        background: rgba(0,0,0,0.045);
        padding: 16px 20px;
        border-radius: 10px;
        overflow-x: auto;
        line-height: 1.55;
        margin: 1.2em 0;
    }
    /* One point smaller than the document text, so code sits quieter than
       prose without going small enough to squint at. */
    pre code {
        background: none;
        padding: 0;
        font-size: calc(var(--glance-font-size, 16px) - 1px);
    }
    .glance-copy {
        position: absolute;
        top: 8px;
        right: 8px;
        width: 26px;
        height: 26px;
        padding: 0;
        display: inline-flex;
        align-items: center;
        justify-content: center;
        border: 1px solid rgba(128,128,128,0.28);
        border-radius: 6px;
        background: rgba(128,128,128,0.12);
        color: #55555a;
        cursor: pointer;
        opacity: 0;
        transition: opacity 0.12s ease, background 0.12s ease;
    }
    pre:hover > .glance-copy, .glance-copy:focus-visible { opacity: 1; }
    .glance-copy:hover { background: rgba(128,128,128,0.24); }
    .glance-copy.copied { opacity: 1; color: #1a8a3f; }
    .glance-copy svg { width: 14px; height: 14px; display: block; }
    @media print { .glance-copy { display: none; } }
    /* Let highlight.js token colors apply but keep our pre background. */
    pre code.hljs {
        background: transparent !important;
        padding: 0 !important;
        display: inline !important;
        overflow: visible !important;
        color: inherit;
    }
    blockquote {
        margin: 1.2em 0;
        padding: 0.2em 0 0.2em 1.1em;
        border-left: 3px solid #d2d2d7;
        color: #6e6e73;
    }
    blockquote p:last-child { margin-bottom: 0; }
    hr {
        border: none;
        border-top: 1px solid rgba(0,0,0,0.1);
        margin: 2.2em 0;
    }
    ul, ol { padding-left: 1.6em; margin: 0 0 1em; }
    li { margin: 0.2em 0; }
    li > p { margin: 0.2em 0; }
    li.task { list-style: none; margin-left: -1.4em; }
    li.task input { margin-right: 0.5em; }
    table {
        border-collapse: collapse;
        margin: 1.2em 0;
        font-size: 0.95em;
    }
    th, td {
        padding: 8px 14px;
        border: 1px solid rgba(128,128,128,0.28);
        text-align: left;
    }
    th { background: rgba(128,128,128,0.08); font-weight: 600; }
    img { max-width: 100%; border-radius: 8px; }
    .glance-blocked {
        display: inline-block;
        padding: 6px 10px;
        border: 1px dashed rgba(128,128,128,0.5);
        border-radius: 8px;
        font-size: 0.88em;
        color: #6e6e73;
    }
    .glance-allow { font: inherit; margin-left: 6px; }
    .glance-badlink { text-decoration: underline dotted; }
    @media print { .glance-allow { display: none; } }
    kbd {
        font: 0.85em/1 "SF Mono", ui-monospace, Menlo, monospace;
        padding: 2px 6px;
        border: 1px solid rgba(128,128,128,0.35);
        border-bottom-width: 2px;
        border-radius: 5px;
        background: rgba(128,128,128,0.08);
    }
    @media (prefers-color-scheme: dark) {
        body { color: #f5f5f7; background: #1e1e1e; }
        a { color: #6cb4ff; }
        code { background: rgba(255,255,255,0.085); }
        pre  { background: rgba(255,255,255,0.06); }
        blockquote { border-color: #444; color: #a1a1a6; }
        .glance-blocked { color: #a1a1a6; }
        .glance-copy { color: #b0b0b5; border-color: rgba(255,255,255,0.18); background: rgba(255,255,255,0.08); }
        .glance-copy:hover { background: rgba(255,255,255,0.16); }
        .glance-copy.copied { color: #4fd07a; }
        hr   { border-color: rgba(255,255,255,0.12); }
        th   { background: rgba(255,255,255,0.06); }
        th, td { border-color: rgba(255,255,255,0.14); }
        kbd { background: rgba(255,255,255,0.08); border-color: rgba(255,255,255,0.2); }
    }
    """
}

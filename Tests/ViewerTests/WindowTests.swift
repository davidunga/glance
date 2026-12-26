import AppKit
import Testing
@testable import vu

@MainActor @Suite(.serialized) struct Windows {
    let box: Sandbox
    let a: URL, b: URL

    init() throws {
        _ = NSApplication.shared
        PageShell.resourceDirectory = resources
        box = try Sandbox()
        a = try box.write("a.md", "alpha")
        b = try box.write("b.md", "beta")
    }

    private func make(noteRecent: @escaping (URL) -> Void = { _ in }, quit: @escaping () -> Void = {}) -> Documents {
        Documents(session: SessionStore(defaults: box.defaults),
                  config: ConfigStore(configURL: box.dir.appendingPathComponent("config.json"), defaults: box.defaults),
                  noteRecent: noteRecent, quit: quit)
    }
    private func names(_ d: Documents) -> [String] { d.entries.map(\.document.url.lastPathComponent).sorted() }
    private func allShown(_ d: Documents) -> Bool { d.entries.allSatisfy { $0.window?.isVisible == true } }
    private func finish(_ d: Documents) { d.prepareToQuit(); d.entries.forEach { $0.window?.close() } }

    @Test func aFileHasOneWindowHoweverItIsAskedFor() async throws {
        let link = box.dir.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let d = make()
        // Before the first request has even loaded.
        d.open([a, a, link, box.dir.appendingPathComponent("x/../a.md"), b])
        #expect(d.entries.count == 2)
        #expect(await eventually { allShown(d) })
        let window = try #require(d.entries[0].window)
        #expect(window.title.hasSuffix("a.md") && window.representedURL?.lastPathComponent == "a.md")

        window.setFrame(NSRect(x: 80, y: 80, width: 800, height: 600), display: false)
        let frame = window.frame
        d.open([a])
        #expect(d.entries.count == 2 && d.entries[0].window === window && window.frame == frame)
        finish(d)
    }

    @Test func recentsAreWhatTheUserOpened() async throws {
        var noted: [String] = []
        let first = make(noteRecent: { noted.append($0.lastPathComponent) })
        first.open([a, b])
        #expect(await eventually { allShown(first) })
        #expect(noted.sorted() == ["a.md", "b.md"])
        first.open([a])
        #expect(noted.last == "a.md" && noted.count == 3)
        finish(first)
        // Reopening the session isn't the user opening files.
        let second = make(noteRecent: { noted.append($0.lastPathComponent) })
        second.restoreSession()
        #expect(await eventually { second.entries.count == 2 && allShown(second) })
        #expect(noted.count == 3)
        finish(second)
        #expect(MainMenu.recentTitles([URL(fileURLWithPath: "/x/A/n.md"), URL(fileURLWithPath: "/x/B/n.md"), a])
                == ["n.md — A", "n.md — B", "a.md"])
    }

    @Test func aMinimizedWindowComesBack() async throws {
        let d = make()
        d.open([a])
        #expect(await eventually { allShown(d) })
        let window = try #require(d.entries[0].window)
        window.miniaturize(nil)
        guard await eventually(3, { window.isMiniaturized }) else { finish(d); return } // no Dock to go to
        d.open([a])
        #expect(await eventually { !window.isMiniaturized })
        finish(d)
    }

    @Test func quittingRemembersWhatWasOpen() async throws {
        let first = make()
        first.open([a, b])
        #expect(await eventually { allShown(first) })
        first.entries[0].window?.setFrame(NSRect(x: 60, y: 70, width: 777, height: 555), display: false)
        finish(first)
        #expect(SessionStore(defaults: box.defaults).load().count == 2)

        // One file has gone since: no alert, no window for it.
        try FileManager.default.removeItem(at: b)
        let second = make()
        second.restoreSession()
        #expect(await eventually { names(second) == ["a.md"] && allShown(second) })
        #expect(second.entries[0].window?.frame.width == 777)
        finish(second)
    }

    @Test func aRequestedFileOpensInFrontOfTheSession() async throws {
        let first = make()
        first.open([a, b])
        #expect(await eventually { allShown(first) })
        finish(first)
        let second = make()
        second.restoreSession()
        second.open([a])
        #expect(second.entries.count == 2)
        let top = second.entries.max { $0.rank < $1.rank }
        #expect(top?.document.url.lastPathComponent == "a.md")
        #expect(await eventually { allShown(second) })
        finish(second)
    }

    @Test func closingTheLastWindowQuitsWithNothingToRestore() async throws {
        var quits = 0
        let d = make { quits += 1 }
        d.open([a, b])
        #expect(await eventually { allShown(d) })
        d.entries[0].window?.close()
        #expect(SessionStore(defaults: box.defaults).load().map { ($0.path as NSString).lastPathComponent } == ["b.md"])
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(quits == 0)
        d.entries[0].window?.close()
        #expect(await eventually { quits == 1 })
        #expect(SessionStore(defaults: box.defaults).load().isEmpty)
    }
}

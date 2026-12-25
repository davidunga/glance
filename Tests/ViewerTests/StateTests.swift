import AppKit
import Foundation
import Testing
@testable import glance

@Suite struct Settings {
    private func store(_ box: Sandbox) -> ConfigStore {
        ConfigStore(configURL: box.dir.appendingPathComponent("config.json"), defaults: box.defaults)
    }
    private func json(_ box: Sandbox) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: box.dir.appendingPathComponent("config.json"))) as? [String: Any])
    }

    @Test func legacyFileLoadsUntouched() throws {
        let box = try Sandbox()
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent("config-legacy.json"))
        let url = box.dir.appendingPathComponent("config.json")
        try bytes.write(to: url)
        let c = store(box)
        #expect(c.theme == .dark && c.fontSize == 16 && c.pageWidth == .wide && c.problem == nil)
        #expect(c.editor == [EditorRule(app: "/Applications/Jot.app", extensions: ["md"])])
        #expect(try Data(contentsOf: url) == bytes)
        #expect(store(box).theme == .dark)
    }

    @Test func seedsOnlyWhenMissing() throws {
        let box = try Sandbox()
        box.defaults.set("dark", forKey: "theme")
        box.defaults.set(20.0, forKey: "fontSize")
        #expect(store(box).theme == .dark)
        #expect(try json(box)["fontSize"] as? Double == 20)
    }

    @Test(arguments: ["{\"theme\":\"dark\", \"fontSize\": }", "[]", "", "{\"fontSize\":1e9}", "{\"fontSize\":\"16\"}",
                      "{\"fontSize\":true}", "{\"theme\":\"sepia\"}", "{\"editor\":[{\"app\":1}]}"])
    func unusableFileIsNeverWritten(_ text: String) throws {
        let box = try Sandbox()
        let url = try box.write("config.json", text)
        let c = store(box)
        #expect(c.problem?.blocksSaving == true)
        c.theme = .light
        c.fontSize = 20
        c.setEditor(appPath: "/A.app", forExtension: "md")
        #expect(try Data(contentsOf: url) == Data(text.utf8))
        // Repaired by the user: usable and writable again.
        try box.write("config.json", "{\"theme\":\"dark\"}")
        c.retry()
        #expect(c.problem == nil && c.theme == .dark)
        c.fontSize = 18
        #expect(try json(box)["fontSize"] as? Double == 18)
    }

    @Test func validValuesApplyBesideABadOne() throws {
        let box = try Sandbox()
        try box.write("config.json", "{\"theme\":\"dark\",\"fontSize\":-3}")
        let c = store(box)
        #expect(c.theme == .dark && c.fontSize == FontSize.default && c.problem == .invalidValues(["fontSize"]))
    }

    @Test func unreadableFileIsNotMissing() throws {
        let box = try Sandbox()
        let url = try box.write("config.json", "{\"theme\":\"dark\"}")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let c = store(box)
        c.theme = .light
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(try String(contentsOf: url, encoding: .utf8) == "{\"theme\":\"dark\"}")
        c.retry()
        #expect(c.theme == .dark && c.problem == nil)
    }

    @Test func savesKeepUnknownKeysAndConcurrentEdits() throws {
        let box = try Sandbox()
        try box.write("config.json", #"{"future":{"a":[1]},"editor":[{"app":"/J.app","extensions":["md"],"args":["-n"]}]}"#)
        let c = store(box)
        try box.write("config.json", #"{"future":{"a":[2]},"fontSize":20,"editor":[{"app":"/J.app","extensions":["md"],"args":["-n"]}]}"#)
        c.theme = .dark
        c.setEditor(appPath: "/J.app", forExtension: "txt")
        let out = try json(box)
        #expect(out["theme"] as? String == "dark" && out["fontSize"] as? Double == 20)
        #expect((out["future"] as? [String: [Int]])?["a"] == [2])
        let rule = try #require((out["editor"] as? [[String: Any]])?.first)
        #expect(rule["args"] as? [String] == ["-n"] && rule["extensions"] as? [String] == ["md", "txt"])
    }

    @Test func failedSaveIsReportedAndRetried() throws {
        let box = try Sandbox()
        let url = try box.write("sub/config.json", "{}")
        let c = ConfigStore(configURL: url, defaults: box.defaults)
        let sub = url.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sub)
        c.theme = .dark
        #expect(c.problem != nil && c.theme == .dark)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sub)
        c.retry()
        #expect(c.problem == nil)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("dark"))
    }
}

@Suite struct Queueing {
    let a = URL(fileURLWithPath: "/x/a.md"), b = URL(fileURLWithPath: "/x/b.md")

    @Test func deduplicatesAcrossEveryStage() {
        var q = OpenQueue()
        #expect(q.enqueue([a, a, URL(fileURLWithPath: "/x/y/../a.md"), b]) { _ in false } == 2)
        #expect(q.assignPending() == 2)
        #expect(q.enqueue([a, b]) { _ in false } == 0)
        #expect(q.popPending() == nil)
        #expect(q.popForNewWindow() == a)
        #expect(q.enqueue([a]) { $0 == a } == 0)
        #expect(q.enqueue([a]) { _ in false } == 1)
        #expect(q.popForNewWindow() == b)
        #expect(q.popForNewWindow() == a)
    }
}

@Suite struct Scrolling {
    @Test func remembersTopAndStaysBounded() throws {
        let box = try Sandbox()
        box.defaults.set(["/old.md": 120.0], forKey: "scrollPositions")
        let s = ScrollStore(defaults: box.defaults)
        #expect(s.offset(for: "/old.md") == 120)
        for i in 0..<(ScrollStore.limit + 5) { s.save(Double(i + 1), for: "/\(i)") }
        #expect(box.defaults.dictionary(forKey: "scrollPositions")?.count == ScrollStore.limit)
        #expect(s.offset(for: "/old.md") == 0 && s.offset(for: "/0") == 0 && s.offset(for: "/504") == 505)
        s.save(0, for: "/504")
        s.save(.nan, for: "/503")
        #expect(s.offset(for: "/504") == 0 && s.offset(for: "/503") == 504)
    }
}

@Suite struct Images {
    @Test func onlyAllowedFoldersAndNoEscape() throws {
        let box = try Sandbox()
        let png = try Data(contentsOf: fixtures.appendingPathComponent("A/figure.png"))
        let docs = box.dir.appendingPathComponent("my docs ש")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try png.write(to: docs.appendingPathComponent("a b.png"))
        try png.write(to: box.dir.appendingPathComponent("secret.png"))
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("link.png"),
                                                   withDestinationURL: box.dir.appendingPathComponent("secret.png"))
        let access = FolderAccess(defaults: box.defaults)
        let before = DocumentResources(directory: docs, access: access)
        #expect(before.resolve("a%20b.png") == .blocked(.needsPermission))

        access.grant(docs)
        let r = DocumentResources(directory: docs, access: access)
        guard case .show(let s) = r.resolve("a%20b.png"), let url = URL(string: s) else { Issue.record("blocked"); return }
        #expect(!s.contains("docs"))
        #expect(r.load(url)?.data == png && r.load(url)?.mime == "image/png")
        #expect(r.resolve("link.png") == .blocked(.needsPermission))
        #expect(r.resolve("../secret.png") == .blocked(.needsPermission))
        #expect(r.resolve("gone.png") == .blocked(.missing))
        #expect(r.resolve("https://example.com/a.png") == .blocked(.remote))
        #expect(r.resolve("//example.com/a.png") == .blocked(.remote))
        #expect(r.resolve("note.md") == .blocked(.unsupported))
        #expect(before.load(url) == nil)

        // Swapped for a symlink after rendering: checked again when loaded.
        try FileManager.default.removeItem(at: docs.appendingPathComponent("a b.png"))
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("a b.png"),
                                                   withDestinationURL: box.dir.appendingPathComponent("secret.png"))
        #expect(r.load(url) == nil)
        try FileManager.default.removeItem(at: docs.appendingPathComponent("a b.png"))
        try png.write(to: docs.appendingPathComponent("a b.png"))
        #expect(r.load(url) != nil)
        access.revokeAll()
        #expect(r.load(url) == nil)
    }
}

@MainActor @Suite struct Documents {
    /// Reader whose results the test controls, with an optional delay.
    final class Fake {
        let lock = NSLock()
        var texts: [String: Result<String, DocumentError>] = [:]
        var delays: [String: Double] = [:]
        var stamp = 0
        func set(_ name: String, _ r: Result<String, DocumentError>) { lock.withLock { texts[name] = r; stamp += 1 } }
        private func rev() -> FileRevision { var s = stat(); s.st_mtimespec.tv_sec = stamp; return FileRevision(s) }
        var reader: DocumentReader {
            DocumentReader(revision: { [self] u in try lock.withLock { _ = try texts[u.lastPathComponent]!.get(); return rev() } },
                           read: { [self] u in
                if let d = lock.withLock({ delays[u.lastPathComponent] }) { Thread.sleep(forTimeInterval: d) }
                return try lock.withLock { FileContents(text: try texts[u.lastPathComponent]!.get(), revision: rev()) }
            })
        }
    }
    let a = URL(fileURLWithPath: "/t/A/a.md"), b = URL(fileURLWithPath: "/t/B/b.md")

    private func make() throws -> (Fake, MarkdownDocument, Sandbox) {
        let fake = Fake(), box = try Sandbox()
        fake.set("a.md", .success("alpha")); fake.set("b.md", .success("beta"))
        return (fake, MarkdownDocument(reader: fake.reader, access: FolderAccess(defaults: box.defaults)), box)
    }

    @Test func failedOpenLeavesThePreviousFileWhole() async throws {
        let (fake, doc, _) = try make()
        doc.load(a)
        #expect(await eventually { doc.page.html.contains("alpha") })
        let id = doc.page.id
        fake.set("b.md", .failure(.notText))
        doc.load(b)
        #expect(await eventually { doc.notice != nil })
        #expect(doc.page.id == id && doc.currentURL == a && doc.claimedURL == a && doc.title.hasSuffix("a.md"))
        fake.set("b.md", .success("beta"))
        doc.retry()
        #expect(await eventually { doc.page.html.contains("beta") })
        #expect(doc.title.hasSuffix("b.md") && doc.notice == nil && doc.page.fileURL == b)
        doc.detach()
    }

    @Test func failedOpenReleasesAnEmptyWindow() async throws {
        let (fake, doc, _) = try make()
        fake.set("a.md", .failure(.missing))
        doc.load(a)
        #expect(!doc.canClaimFile)
        #expect(await eventually { doc.notice != nil })
        #expect(doc.canClaimFile && !doc.isSurplus && doc.title == "Glance")
    }

    @Test func aSlowLoadCannotReplaceALaterOne() async throws {
        let (fake, doc, _) = try make()
        fake.delays["a.md"] = 0.3
        doc.load(a)
        doc.load(b)
        #expect(await eventually { doc.page.html.contains("beta") })
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(doc.page.html.contains("beta") && doc.currentURL == b && doc.title.hasSuffix("b.md"))
        doc.detach()
    }

    @Test func refreshFailureMarksStaleThenRecovers() async throws {
        let (fake, doc, _) = try make()
        doc.load(a)
        #expect(await eventually { doc.page.html.contains("alpha") })
        doc.toggleRaw()
        #expect(await eventually { doc.showRaw })
        fake.set("a.md", .failure(.missing))
        #expect(await eventually { doc.isStale })
        #expect(doc.page.html.contains("alpha") && doc.title.hasSuffix("[not current]") && doc.notice != nil)
        fake.set("a.md", .success("alpha two"))
        #expect(await eventually { doc.page.html.contains("alpha two") })
        #expect(!doc.isStale && doc.notice == nil && doc.showRaw)
        doc.load(b)
        #expect(await eventually { doc.currentURL == b })
        #expect(!doc.showRaw)
        doc.detach()
        #expect(!doc.isPolling)
    }

    @Test func rawToggledDuringARefreshWins() async throws {
        let (fake, doc, _) = try make()
        doc.load(a)
        #expect(await eventually { doc.currentURL == a })
        fake.set("a.md", .success("**new**"))
        fake.delays["a.md"] = 0.2
        doc.reload()
        doc.toggleRaw()
        #expect(await eventually { doc.showRaw && doc.page.html.contains("**new**") })
        doc.detach()
    }

    @Test func atomicReplacementAndRapidSavesOnDisk() async throws {
        let box = try Sandbox()
        let url = try box.write("f.md", "v0")
        let doc = MarkdownDocument(access: FolderAccess(defaults: box.defaults))
        doc.load(url)
        #expect(await eventually { doc.page.html.contains("v0") })
        for i in 1...20 { try Data("v\(i) same length".utf8).write(to: url, options: .atomic) }
        try FileManager.default.removeItem(at: url)
        try box.write("f.md", "final")
        #expect(await eventually { doc.page.html.contains("final") })
        #expect(!doc.isStale)
        doc.detach()
    }

    @Test func readerRejectsWhatIsNotText() throws {
        let box = try Sandbox()
        #expect(throws: DocumentError.notAFile) { try DocumentReader.disk.read(box.dir) }
        #expect(throws: DocumentError.missing) { try DocumentReader.disk.read(box.dir.appendingPathComponent("no")) }
        #expect(throws: DocumentError.notText) { try DocumentReader.disk.read(fixtures.appendingPathComponent("invalid-utf8.txt")) }
        #expect(try DocumentReader.decode(Data([0xEF, 0xBB, 0xBF, 0x41])) == "A")
    }
}

import Foundation
@testable import glance

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
let fixtures = root.appendingPathComponent("Tests/Fixtures")
let resources = root.appendingPathComponent("Sources/glance/Resources")

func fixtureText(_ name: String) throws -> String {
    try DocumentReader.disk.read(fixtures.appendingPathComponent(name)).text
}

/// A directory and a defaults domain that vanish afterwards. Nothing in these
/// tests touches the real preferences or container.
final class Sandbox {
    let dir: URL
    let defaults: UserDefaults
    private let suite = "viewer-tests-" + UUID().uuidString

    init() throws {
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        dir = URL(fileURLWithPath: FolderAccess.canonical(raw.path)!)
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
}

@MainActor
func eventually(_ seconds: Double = 8, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

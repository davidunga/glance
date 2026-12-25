import Foundation

/// Files waiting for a window. A file is in at most one place: pending (any
/// empty window may take it) or assigned (a new window is on its way for it).
struct OpenQueue {
    private(set) var pending: [URL] = []
    private(set) var assigned: [URL] = []

    /// Two spellings of one file count as the same file.
    static func identity(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Queue files, skipping duplicates and anything `isShown` says already
    /// has a window. Returns how many were added.
    @discardableResult
    mutating func enqueue(_ urls: [URL], isShown: (URL) -> Bool) -> Int {
        var known = Set((pending + assigned).map(Self.identity))
        var added = 0
        for url in urls.map(\.standardizedFileURL) {
            guard known.insert(Self.identity(url)).inserted, !isShown(url) else { continue }
            pending.append(url)
            added += 1
        }
        return added
    }

    /// Move everything pending to assigned; returns the windows needed.
    mutating func assignPending() -> Int {
        let count = pending.count
        assigned += pending
        pending = []
        return count
    }

    mutating func popForNewWindow() -> URL? {
        assigned.isEmpty ? popPending() : assigned.removeFirst()
    }

    mutating func popPending() -> URL? {
        pending.isEmpty ? nil : pending.removeFirst()
    }
}

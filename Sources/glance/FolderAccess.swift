import AppKit
import UniformTypeIdentifiers

/// Folders the user has allowed documents to load images from. Nothing is
/// allowed until chosen in an open panel, and the choice can be withdrawn.
final class FolderAccess {
    static let shared = FolderAccess(defaults: .standard)
    static let didChange = Notification.Name("glance.folderAccessChanged")

    private struct Root {
        var path: String
        var url: URL
        var scoped: Bool
    }

    private let defaults: UserDefaults
    private let key = "authorizedFolders"
    private let lock = NSLock()
    private var roots: [Root] = []

    init(defaults: UserDefaults) {
        self.defaults = defaults
        for case let data as Data in defaults.array(forKey: key) ?? [] {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            add(url)
        }
    }

    var isEmpty: Bool { lock.withLock { roots.isEmpty } }

    /// `path` must already be canonical (see `canonical`).
    func allows(canonical path: String) -> Bool {
        lock.withLock { roots.contains { Self.contains($0.path, path) } }
    }

    func grant(_ folder: URL) {
        guard add(folder) else { return }
        // Remembering the folder is a convenience: if it fails, access still
        // lasts until quit.
        if let data = try? folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                               includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set((defaults.array(forKey: key) ?? []) + [data], forKey: key)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func revokeAll() {
        let old = lock.withLock { () -> [Root] in defer { roots = [] }; return roots }
        old.filter(\.scoped).forEach { $0.url.stopAccessingSecurityScopedResource() }
        defaults.removeObject(forKey: key)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Ask the user for a folder. Only ever called from a click.
    func request(near directory: URL?) {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder whose images may be shown in documents."
        panel.prompt = "Allow"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        grant(url)
    }

    @discardableResult
    private func add(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        guard let path = Self.canonical(url.path) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return false
        }
        let isNew = lock.withLock { () -> Bool in
            guard !roots.contains(where: { $0.path == path }) else { return false }
            roots.append(Root(path: path, url: url, scoped: scoped))
            return true
        }
        if !isNew, scoped { url.stopAccessingSecurityScopedResource() }
        return isNew
    }

    // MARK: Paths

    /// Absolute path with every symlink resolved, or nil if it can't be.
    static func canonical(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
}

// MARK: - Per-document resources

/// The images one rendering of one document may load. The page sees opaque
/// numbered URLs, which stop working once the document is replaced or closed.
final class DocumentResources: ImageResolver {
    static let scheme = "glance-res"
    static let maxBytes: Int64 = 64 * 1024 * 1024

    let token = UUID().uuidString.lowercased()
    private let directory: URL?
    private let access: FolderAccess
    private let lock = NSLock()
    private var paths: [String] = []
    private var revoked = false

    init(directory: URL?, access: FolderAccess = .shared) {
        self.directory = directory
        self.access = access
    }

    func revoke() { lock.withLock { revoked = true; paths = [] } }

    func resolve(_ source: String) -> ImageOutcome {
        if URLScheme.isInlineImage(source) { return .show(source) }
        let path: String?
        switch URLScheme.of(source) {
        case "http", "https": return .blocked(.remote)
        case "file":          path = URL(string: source)?.path
        case nil:
            if source.hasPrefix("//") { return .blocked(.remote) }
            path = LocalReference.path(source, relativeTo: directory)
        default:              return .blocked(.unsupported)
        }
        guard let path, Self.mimeType(path) != nil else { return .blocked(.unsupported) }
        // An unresolvable path is "missing" only where we may look; elsewhere
        // it may simply be out of the sandbox's sight.
        guard let real = FolderAccess.canonical(path) else {
            let parent = FolderAccess.canonical((path as NSString).deletingLastPathComponent)
            return .blocked(parent.map(access.allows(canonical:)) == true ? .missing : .needsPermission)
        }
        guard access.allows(canonical: real) else { return .blocked(.needsPermission) }
        return lock.withLock {
            paths.append(path)
            return .show("\(Self.scheme)://\(token)/\(paths.count - 1)")
        }
    }

    /// Bytes for a resource URL. Every check is repeated here, against the
    /// file actually opened, so nothing that changed since rendering — a
    /// revoked folder, a swapped symlink — gets through.
    func load(_ url: URL) -> (data: Data, mime: String)? {
        guard url.scheme == Self.scheme, url.host == token, let index = Int(url.lastPathComponent),
              let path = lock.withLock({ !revoked && paths.indices.contains(index) ? paths[index] : nil })
        else { return nil }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= Self.maxBytes
        else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        let real = FolderAccess.canonical(String(cString: buffer)) ?? String(cString: buffer)
        guard access.allows(canonical: real), let mime = Self.mimeType(real),
              let data = try? handle.readToEnd() else { return nil }
        return (data, mime)
    }

    private static func mimeType(_ path: String) -> String? {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension),
              type.conforms(to: .image) else { return nil }
        return type.preferredMIMEType
    }
}

import AppKit

/// Which app "Open in Editor" should use, before anything is launched.
enum EditorChoice: Equatable {
    case open(URL)
    /// The configured app isn't there any more.
    case missing(URL)
    /// The configured app is this viewer.
    case isViewer
    /// No rule, and no other app the system would use.
    case none

    static func resolve(configured: URL?, systemDefault: URL?,
                        exists: (URL) -> Bool, isViewer: (URL) -> Bool) -> EditorChoice {
        if let app = configured {
            if isViewer(app) { return .isViewer }
            return exists(app) ? .open(app) : .missing(app)
        }
        // The system default may well be this viewer: handing the file back
        // to ourselves would do nothing, or loop.
        guard let app = systemDefault, !isViewer(app) else { return .none }
        return .open(app)
    }
}

enum EditorLauncher {
    static func open(_ file: URL) {
        let choice = EditorChoice.resolve(
            configured: ConfigStore.shared.editorApp(for: file),
            systemDefault: NSWorkspace.shared.urlForApplication(toOpen: file),
            exists: { FileManager.default.fileExists(atPath: $0.path) },
            isViewer: isViewer)
        switch choice {
        case .open(let app):
            launch(app, with: file)
        case .missing(let app):
            let name = app.deletingPathExtension().lastPathComponent
            offerReplacement(for: file, title: "“\(name)” can’t be found.",
                             detail: "It is set as the editor for this file, but isn’t at \(app.path).")
        case .isViewer:
            offerReplacement(for: file, title: "The editor for this file is set to this viewer.",
                             detail: "Choose an app that can edit it.")
        case .none:
            offerReplacement(for: file, title: "No editor is set for this file.",
                             detail: "Choose an app to edit it with.")
        }
    }

    /// Pick an app, remember it for this file type and open the file.
    static func choose(for file: URL) {
        let panel = NSOpenPanel()
        panel.title = "Choose an app to open this file"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let app = panel.url else { return }
        use(app, for: file)
    }

    private static func offerReplacement(for file: URL, title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let edt = URL(fileURLWithPath: "/Applications/Edt.app")
        let hasEdt = FileManager.default.fileExists(atPath: edt.path)
        if hasEdt { alert.addButton(withTitle: "Use Edt") }
        alert.addButton(withTitle: "Choose Editor…")
        alert.addButton(withTitle: "Cancel")
        let button = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        switch (hasEdt, button) {
        case (true, 0):             use(edt, for: file)
        case (true, 1), (false, 0): choose(for: file)
        default:                    break
        }
    }

    private static func use(_ app: URL, for file: URL) {
        guard !isViewer(app) else {
            let alert = NSAlert()
            alert.messageText = "That app is this viewer."
            alert.informativeText = "Choose an app that can edit the file."
            alert.runModal()
            return
        }
        ConfigStore.shared.setEditor(appPath: app.path, forExtension: file.pathExtension)
        launch(app, with: file)
    }

    private static func launch(_ app: URL, with file: URL) {
        NSWorkspace.shared.open([file], withApplicationAt: app,
                                configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            DispatchQueue.main.async { NSAlert(error: error).runModal() }
        }
    }

    private static func isViewer(_ app: URL) -> Bool {
        if Documents.identity(app) == Documents.identity(Bundle.main.bundleURL) { return true }
        guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
        return id == Bundle.main.bundleIdentifier
    }
}

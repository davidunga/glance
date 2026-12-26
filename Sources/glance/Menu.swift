import AppKit

/// The menu bar and its commands. There is no New: a window is always some
/// file's.
final class MainMenu: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private let config = ConfigStore.shared
    private var entry: Documents.Entry? { Documents.shared.front }

    func install() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            bar.addItem(holder)
            return menu
        }
        let services = item("Services")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        _ = menu("Vu", [
            item("About Vu", #selector(about)), .separator(),
            item("View Releases…", #selector(releases)),
            item("Reveal Config…", #selector(revealConfig)),
            item("Forget Allowed Folders", #selector(forgetFolders)), .separator(),
            services, .separator(),
            system("Hide Vu", #selector(NSApplication.hide(_:)), "h"),
            system("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            system("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            system("Quit Vu", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let recent = item("Open Recent")
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = self
        _ = menu("File", [
            item("Open…", #selector(open), "o"), recent, .separator(),
            system("Close", #selector(NSWindow.performClose(_:)), "w"), .separator(),
            item("Export as PDF…", #selector(exportPDF), "e", [.command, .shift]),
            item("Print…", #selector(printDocument), "p"),
        ])
        _ = menu("Edit", [
            system("Cut", #selector(NSText.cut(_:)), "x"),
            system("Copy", #selector(NSText.copy(_:)), "c"),
            system("Paste", #selector(NSText.paste(_:)), "v"),
            system("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
            item("Find…", #selector(find), "f"),
            item("Find Next", #selector(findNext), "g"),
            item("Find Previous", #selector(findPrevious), "g", [.command, .shift]),
        ])
        _ = menu("View", [
            item("Actual Size", #selector(actualSize), "0"),
            item("Zoom In", #selector(zoomIn), "="),
            item("Zoom Out", #selector(zoomOut), "-"), .separator(),
            item("Reload", #selector(reload), "r"), .separator(),
            choices("Theme", Theme.allCases.map { ($0.label, $0.rawValue) }, #selector(setTheme)),
            choices("Font", FontFamily.allCases.map { ($0.label, $0.rawValue) }, #selector(setFont)),
            choices("Page Width", PageWidth.allCases.map { ($0.label, $0.rawValue) }, #selector(setWidth)),
            .separator(),
            system("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        NSApp.windowsMenu = menu("Window", [
            system("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            system("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            system("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.mainMenu = bar
    }

    /// One of ours.
    private func item(_ title: String, _ action: Selector? = nil, _ key: String = "",
                      _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = system(title, action, key, modifiers)
        item.target = action == nil ? nil : self
        return item
    }

    /// Handled by whatever is focused, down to AppKit itself.
    private func system(_ title: String, _ action: Selector?, _ key: String = "",
                        _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private func choices(_ title: String, _ options: [(label: String, value: String)], _ action: Selector) -> NSMenuItem {
        let holder = item(title)
        let menu = NSMenu(title: title)
        for option in options {
            let choice = item(option.label, action)
            choice.representedObject = option.value
            menu.addItem(choice)
        }
        holder.submenu = menu
        return holder
    }

    /// Fill in Open Recent. The system keeps the list, and with it the
    /// sandbox's permission to read those files again.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs
        for (url, title) in zip(urls, Self.recentTitles(urls)) {
            let choice = item(title, #selector(openRecent))
            choice.representedObject = url
            choice.toolTip = url.path
            menu.addItem(choice)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item("Clear Menu", #selector(clearRecent)))
    }

    /// File names, with the folder added where names repeat.
    static func recentTitles(_ urls: [URL]) -> [String] {
        let count = Dictionary(urls.map { ($0.lastPathComponent, 1) }, uniquingKeysWith: +)
        return urls.map {
            let name = $0.lastPathComponent
            return count[name]! > 1 ? "\(name) — \($0.deletingLastPathComponent().lastPathComponent)" : name
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let value = item.representedObject as? String
        switch item.action {
        case #selector(setTheme): item.state = value == config.theme.rawValue ? .on : .off
        case #selector(setFont):  item.state = value == config.fontFamily.rawValue ? .on : .off
        case #selector(setWidth): item.state = value == config.pageWidth.rawValue ? .on : .off
        case #selector(clearRecent): return !NSDocumentController.shared.recentDocumentURLs.isEmpty
        case #selector(forgetFolders): return !FolderAccess.shared.isEmpty
        case #selector(exportPDF), #selector(printDocument), #selector(reload),
             #selector(find), #selector(findNext), #selector(findPrevious):
            return entry != nil
        default: break
        }
        return true
    }

    // MARK: Actions

    @objc private func about() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(
            string: "Document viewer\nunga",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.secondaryLabelColor,
                         .paragraphStyle: centered])])
    }
    @objc private func releases() {
        NSWorkspace.shared.open(URL(string: "https://github.com/davidunga/glance/releases")!)
    }
    @objc private func revealConfig()  { config.revealInFinder() }
    @objc private func forgetFolders() { FolderAccess.shared.revokeAll() }

    @objc private func open()        { Documents.shared.showDialog() }
    @objc private func clearRecent() { NSDocumentController.shared.clearRecentDocuments(nil) }
    @objc private func openRecent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { Documents.shared.open([url]) }
    }

    @objc private func exportPDF()     { NotificationCenter.default.post(name: .glanceExportPDF, object: nil) }
    @objc private func printDocument() { NotificationCenter.default.post(name: .glancePrint, object: nil) }

    @objc private func find()         { entry?.find.show() }
    @objc private func findNext()     { entry?.find.findNext() }
    @objc private func findPrevious() { entry?.find.findPrevious() }

    @objc private func actualSize() { config.fontSize = FontSize.default }
    @objc private func zoomIn()     { config.fontSize = FontSize.clamped(config.fontSize + FontSize.step) }
    @objc private func zoomOut()    { config.fontSize = FontSize.clamped(config.fontSize - FontSize.step) }
    @objc private func reload()     { entry?.document.reload() }

    @objc private func setTheme(_ sender: NSMenuItem) {
        if let v = (sender.representedObject as? String).flatMap(Theme.init(rawValue:)) { config.theme = v }
    }
    @objc private func setFont(_ sender: NSMenuItem) {
        if let v = (sender.representedObject as? String).flatMap(FontFamily.init(rawValue:)) { config.fontFamily = v }
    }
    @objc private func setWidth(_ sender: NSMenuItem) {
        if let v = (sender.representedObject as? String).flatMap(PageWidth.init(rawValue:)) { config.pageWidth = v }
    }
}

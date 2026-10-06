import AppKit
import QuickRateCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let cache = PreviewCache(directory: PreviewCache.defaultDirectory())
    private var viewer: ViewerWindowController!

    // A folder passed at launch arrives between will- and didFinishLaunching, so the viewer must exist by then.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Purge on launch as well as quit: a crash or force-quit skips applicationWillTerminate.
        cache.purge()
        NSApp.mainMenu = MainMenu.build()
        viewer = ViewerWindowController(pipeline: PreviewPipeline(cache: cache, maxPixelSize: PreviewPipeline.screenPixelSize()))
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let folder = urls.first(where: { $0.hasDirectoryPath }) ?? urls.first?.deletingLastPathComponent() else { return }
        viewer.open(folder)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        viewer.showWindow(nil)

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(volumeDidMount(_:)), name: NSWorkspace.didMountNotification, object: nil)
        workspace.addObserver(self, selector: #selector(volumeWillUnmount(_:)), name: NSWorkspace.willUnmountNotification, object: nil)
        workspace.addObserver(self, selector: #selector(volumeWillUnmount(_:)), name: NSWorkspace.didUnmountNotification, object: nil)

        if viewer.root == nil {
            let cards = PhotoScanner.mountedCards()
            if cards.count == 1 {
                viewer.open(cards[0])
            } else if cards.count > 1 {
                openDocument(nil)
            }
        }
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cache.purge()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc func openDocument(_ sender: Any?) {
        guard let window = viewer.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open"
        panel.message = "Choose an SD card or a folder of photos"
        panel.directoryURL = PhotoScanner.mountedCards().first ?? URL(fileURLWithPath: "/Volumes")
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.viewer.open(url) }
        }
    }

    @objc private func volumeDidMount(_ notification: Notification) {
        guard viewer.root == nil,
              let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              PhotoScanner.isCard(volume)
        else { return }
        viewer.open(volume)
    }

    @objc private func volumeWillUnmount(_ notification: Notification) {
        guard let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              let root = viewer.root,
              root.path == volume.path || root.path.hasPrefix(volume.path + "/")
        else { return }
        viewer.close(message: "\(volume.lastPathComponent) was ejected. Insert a card, or press ⌘O to open a folder.")
        cache.purge()
    }
}

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let app = submenu(in: main, title: "QuickRate")
        app.addItem(withTitle: "About QuickRate", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide QuickRate", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit QuickRate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(in: main, title: "File")
        file.addItem(withTitle: "Open…", action: #selector(AppDelegate.openDocument(_:)), keyEquivalent: "o")
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let view = submenu(in: main, title: "View")
        view.addItem(withTitle: "Zoom In", action: #selector(ViewerWindowController.zoomIn(_:)), keyEquivalent: "=")
        view.addItem(withTitle: "Zoom Out", action: #selector(ViewerWindowController.zoomOut(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Zoom to Fit", action: #selector(ViewerWindowController.zoomToFit(_:)), keyEquivalent: "0")
        view.addItem(withTitle: "Actual Size", action: #selector(ViewerWindowController.zoomToActualSize(_:)), keyEquivalent: "1")
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]

        let go = submenu(in: main, title: "Go")
        go.addItem(withTitle: "Command Bar…", action: #selector(ViewerWindowController.showCommandBar(_:)), keyEquivalent: "k")
        go.addItem(withTitle: "Go to Photo…", action: #selector(ViewerWindowController.showGoTo(_:)), keyEquivalent: "l")

        let tags = submenu(in: main, title: "Tags")
        for (index, tag) in FinderTag.standard.enumerated() {
            let item = tags.addItem(withTitle: tag.name, action: #selector(ViewerWindowController.toggleTag(_:)), keyEquivalent: "\(index + 1)")
            item.keyEquivalentModifierMask = [.control]
            item.tag = index
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [tag.color.displayColor]))
        }
        tags.addItem(.separator())
        let removeAll = tags.addItem(withTitle: "Remove All Tags", action: #selector(ViewerWindowController.removeAllTags(_:)), keyEquivalent: "0")
        removeAll.keyEquivalentModifierMask = [.control]

        let window = submenu(in: main, title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window

        return main
    }

    private static func submenu(in menu: NSMenu, title: String) -> NSMenu {
        let item = NSMenuItem()
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        menu.addItem(item)
        return submenu
    }
}

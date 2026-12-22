import AppKit
import Combine
import SwiftUI

/// The menu bar icon and window are plain AppKit, because SwiftUI's versions cannot
/// reliably hide the icon when the earbuds disconnect or keep the window closed at launch.
@main
enum BudsBarApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate // held weakly by NSApplication, so keep it alive below
        // Stay a background app for good, even with the window open. macOS keeps the panels
        // of a normal Dock app on the desktop, so over a full-screen video the menu bar
        // panel would open out of sight.
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = BudsModel()
    private var popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var changes: AnyCancellable?
    private var shownLook: BudsModel.MenuBarLook?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.mainMenu = makeMenu()
        changes = model.objectWillChange
            .receive(on: RunLoop.main) // the new values are in place by the next pass
            .sink { [weak self] _ in self?.updateStatusItem() }
        updateStatusItem()
        if !wasStartedAtLogin { showWindow() }
    }

    /// The window opens only when the user opens the app, never when macOS starts it at login.
    /// macOS marks login launches with 'lgit' in the 'prdt' field of the launch event.
    private var wasStartedAtLogin: Bool {
        let reason = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: 0x7072_6474)
        return reason?.enumCodeValue == 0x6C67_6974
    }

    /// Closing the window leaves BudsBar watching for the earbuds.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening BudsBar again, for example from Spotlight, shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    // MARK: Menu bar icon

    private func updateStatusItem() {
        let look = model.menuBarLook
        guard look != shownLook else { return }
        shownLook = look

        guard let look = look else {
            popover.performClose(nil)
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
            statusItem = nil
            return
        }
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        guard let button = item.button else { return }
        button.image = look.symbols.lazy
            .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Earbuds") }
            .first
        button.imagePosition = .imageLeading
        button.title = look.title
        button.target = self
        button.action = #selector(togglePopover(_:))
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        // "Shown" is not enough: it can be shown on another Space, where nobody sees it.
        let isVisibleHere = popover.isShown
            && popover.contentViewController?.view.window?.isOnActiveSpace == true
        popover.close()
        if isVisibleHere { return }

        // A new popover each time, because a reused one can stay tied to its first Space.
        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = makePanel()
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        let window = popover.contentViewController?.view.window
        window?.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window?.makeKey()
    }

    // MARK: Window

    private func makePanel() -> NSViewController {
        let controller = NSHostingController(rootView: PanelView(model: model))
        controller.sizingOptions = [.preferredContentSize]
        return controller
    }

    private func showWindow() {
        let window = self.window ?? {
            let new = NSWindow(contentViewController: makePanel())
            new.title = "BudsBar"
            new.styleMask = [.titled, .closable, .miniaturizable]
            new.isReleasedWhenClosed = false
            new.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            new.center()
            self.window = new
            return new
        }()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Main menu

    /// Without an Edit menu, copy and paste shortcuts do not work in text fields.
    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            for item in items { menu.addItem(item) }
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        add("BudsBar", [
            NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
            NSMenuItem(title: "Quit BudsBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        add("Edit", [
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ])
        return main
    }
}

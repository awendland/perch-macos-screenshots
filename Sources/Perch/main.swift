import SwiftUI
import ServiceManagement
import Combine
#if PERCH_UPDATES
import Sparkle

extension AppDelegate: SPUUpdaterDelegate {
    // Perch can stay open for weeks. Relaunch only when there is no work to interrupt.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        guard EditorWindow.all.isEmpty, !capture.busy, !store.out else { return false }
        install()
        return true
    }
}
#endif

final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, key: String = "", mods: NSEvent.ModifierFlags = [], on: Bool = false, enabled: Bool = true, _ run: @escaping () -> Void = {}) -> NSMenuItem {
        let action = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = action
        item.representedObject = action   // keeps the target alive
        item.state = on ? .on : .off
        item.isEnabled = enabled
        addItem(item)
        return item
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var store: Store!
    var controller: PanelController!
    let capture = Capture()
    let hotkeys = Hotkeys()
    #if PERCH_UPDATES
    private lazy var updates = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    #endif
    var status: NSStatusItem!
    private var escape: AnyCancellable?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = EditorWindow.mainMenu()
        #if DEBUG
        if SelfTest.run(self) { return }
        #endif
        start(store: Store(), folder: Capture.folder)

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "square.stack.fill", accessibilityDescription: "Perch")
        let menu = NSMenu(); menu.delegate = self
        status.menu = menu

        capture.willStart = { [weak self] in self?.hotkeys.capturing = true; self?.controller.stash(true) }
        capture.didFinish = { [weak self] in self?.hotkeys.capturing = false; self?.controller.stash(false); self?.store.rescan() }
        hotkeys.onPress = { [weak self] in self?.capture.take($0) }
        hotkeys.start()
        #if PERCH_UPDATES
        _ = updates
        #endif
    }

    func start(store: Store, folder: URL) {
        self.store = store
        var actions = Actions()
        actions.mainMenu = { [weak self] in let m = NSMenu(); self?.fill(m); return m }
        actions.shotMenu = { [weak self] in self?.shotMenu($0) ?? NSMenu() }
        actions.annotate = { [weak self] in self?.annotate($0) }
        controller = PanelController(store: store, actions: actions)
        // A peek you didn't ask for leaves Escape alone unless the pointer is on it.
        escape = store.$out.combineLatest(store.$peeked, store.$pointerInside)
            .map { out, peeked, inside in out && (peeked == nil || inside) }
            .removeDuplicates()
            .sink { [weak self] in self?.hotkeys.wantsEscape = $0 }
        hotkeys.onEscape = { [weak self] in self?.store.tuck() }
        store.watch(folder)
    }

    func annotate(_ shot: Shot) {
        store.tuck()
        EditorWindow.open(shot) { [weak self] in self?.store.rescan() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        EditorWindow.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func menuNeedsUpdate(_ menu: NSMenu) { menu.removeAllItems(); fill(menu) }

    func fill(_ m: NSMenu) {
        m.autoenablesItems = false
        m.add("Capture Area", key: "4", mods: [.command, .shift]) { [weak self] in self?.capture.take(.area) }
        m.add("Capture Screen", key: "3", mods: [.command, .shift]) { [weak self] in self?.capture.take(.screen) }
        m.addItem(.separator())
        m.add(store.out ? "Put Away" : "Pull Out") { [weak self] in if let s = self?.store { s.out ? s.tuck() : s.pullOut(pin: true) } }
        m.addItem(.separator())
        m.add("Left Side", on: store.side == .left) { [weak self] in self?.controller.move(to: .left) }
        m.add("Right Side", on: store.side == .right) { [weak self] in self?.controller.move(to: .right) }
        m.add("Peek Out for New Screenshots", on: store.peeks) { [weak self] in self?.store.peeks.toggle() }
        m.addItem(.separator())
        let login = SMAppService.mainApp
        m.add("Open at Login", on: login.status == .enabled) {
            if login.status == .enabled { try? login.unregister() } else { try? login.register() }
        }
        #if PERCH_UPDATES
        let updater = updates.updater
        m.add("Check for Updates…", enabled: updater.canCheckForUpdates) { [weak self] in
            self?.updates.checkForUpdates(nil)
        }
        m.add("Automatically Update", on: updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates) {
            let enable = !(updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates)
            updater.automaticallyChecksForUpdates = enable
            updater.automaticallyDownloadsUpdates = enable
        }
        #endif
        m.add("Quit Perch", key: "q", mods: .command) { NSApp.terminate(nil) }
    }

    func shotMenu(_ s: Shot) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let picked = store.selected.contains(s.id) ? store.selectedShots : [s]
        m.add(picked.count > 1 ? "Copy \(picked.count)" : "Copy") { [weak self] in self?.store.copy(picked, token: s.id) }
        m.add("Annotate") { [weak self] in picked.forEach { self?.annotate($0) } }
        m.add("Open") { picked.forEach { NSWorkspace.shared.open($0.url) } }
        m.add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(picked.map(\.url)) }
        m.addItem(.separator())
        m.add("Remove from Perch") { [weak self] in self?.store.dismiss(picked.map(\.id)) }
        m.add("Move to Trash") { [weak self] in self?.store.trash(picked) }
        return m
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

import SwiftUI
import os

/// Never takes focus, so ⌘V after Copy still goes to the app you were in.
final class PerchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class PanelController {
    private(set) var panel: PerchPanel
    let store: Store
    private var measured: [String: CGRect] = [:]
    /// Live areas in panel coordinates (top-left origin), placed by whether the drawer is out, not by where the animation is.
    var regions: [String: CGRect] {
        guard let all = measured["all"], let drawer = measured["drawer"] else { return [:] }
        let hidden = store.out ? 0 : drawer.width
        let x = store.side == .right ? Metrics.panelWidth - all.width + hidden : -hidden
        let y = panel.frame.height - all.height
        return measured.filter { $0.key != "all" }.mapValues { $0.offsetBy(dx: x - all.minX, dy: y - all.minY) }
    }
    private var monitors: [Any] = []
    private var screenID: CGDirectDisplayID? = NSScreen.screens.first?.displayID
    private var glide: Timer?
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    var buttons: () -> Int = { NSEvent.pressedMouseButtons }

    init(store: Store, actions base: Actions) {
        self.store = store
        panel = Self.makePanel()

        var actions = base
        actions.moveTab = { [weak self] in self?.carry(by: $0) }
        actions.dropTab = { [weak self] in self?.settle() }
        actions.regions = { [weak self] in self?.measured = $0; self?.updateHitTesting() }
        let host = FirstMouseHostingView(rootView: RootView(store: store, actions: actions))
        host.sizingOptions = []
        panel.contentView = host

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseUp]
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in MainActor.assumeIsolated { self?.updateHitTesting() } } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in MainActor.assumeIsolated { self?.updateHitTesting() }; return e } as Any)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(animated: false) }
        }
        place(animated: false)
        panel.orderFrontRegardless()
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkVisible() } }
    }

    private static func makePanel() -> PerchPanel {
        let panel = PerchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .none
        panel.title = "Perch"
        return panel
    }

    // MARK: Staying visible

    private static let log = Logger(subsystem: "com.alexwendland.perch", category: "panel")
    private var watchdog: Timer?
    private var misses = 0
    private var stashed = false

    /// Out of the picture during a capture. Moved away rather than ordered out, so the window stays alive.
    func stash(_ on: Bool) {
        stashed = on
        glide?.invalidate(); glide = nil
        panel.alphaValue = on ? 0 : 1
        if on { panel.setFrameOrigin(NSPoint(x: -20000, y: -20000)) } else { place(animated: false) }
    }

    /// What the window server says; `isVisible` has been seen to claim yes while nothing was on screen.
    var onScreen: Bool {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber)) as? [[String: Any]]
        return info?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    private func checkVisible() {
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        if stashed || locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0 || onScreen { misses = 0; return }
        misses += 1
        // Twice in a row, then back off so a hopeless case doesn't churn.
        if misses == 2 || misses % 15 == 0 { rebuild() }
    }

    /// Reordering a lost window doesn't bring it back, so move everything into a new one.
    func rebuild() {
        Self.log.error("panel was not on screen; replacing its window")
        let old = panel, content = old.contentView
        old.contentView = nil
        panel = Self.makePanel()
        panel.contentView = content
        place(animated: false)
        panel.orderFrontRegardless()
        old.orderOut(nil)
    }

    private var screen: NSScreen {
        NSScreen.screens.first { $0.displayID == screenID } ?? NSScreen.screens.first ?? NSScreen.main!
    }

    func restFrame(on s: NSScreen) -> NSRect {
        let v = s.visibleFrame
        let h = min(v.height, 700)
        return NSRect(x: store.side == .right ? v.maxX - Metrics.panelWidth : v.minX, y: v.minY, width: Metrics.panelWidth, height: h)
    }

    func place(animated: Bool) {
        guard !stashed else { return }
        let f = restFrame(on: screen)
        glide?.invalidate(); glide = nil
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { panel.setFrame(f, display: true); return updateHitTesting() }
        // Clock-driven rather than animator(): that one stalls, short of its target, while the display sleeps.
        let from = panel.frame, start = CACurrentMediaTime(), duration = 0.34
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return t.invalidate() }
                let p = min((CACurrentMediaTime() - start) / duration, 1)
                let e = 1 - pow(1 - p, 4)
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
                self.panel.setFrame(NSRect(x: mix(from.minX, f.minX), y: mix(from.minY, f.minY), width: f.width, height: f.height), display: true)
                if p >= 1 { t.invalidate(); self.glide = nil; self.updateHitTesting() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    /// Clicks only land on the visible pieces; the empty part of the panel is transparent to them.
    func updateHitTesting() {
        guard buttons() == 0 else { return }
        let inside = hits(mouse())
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        if store.pointerInside != inside { store.pointerInside = inside }
    }

    func hits(_ p: NSPoint) -> Bool {
        let f = panel.frame
        // The tucked drawer's region sits past the screen edge, possibly on the next display.
        guard f.insetBy(dx: -1, dy: -1).contains(p) else { return false }
        let local = CGPoint(x: p.x - f.minX, y: f.maxY - p.y)
        return regions.values.contains { $0.insetBy(dx: -2, dy: -2).contains(local) }
    }

    // MARK: Moving sides

    /// Unrounded: windows snap to whole points, which adds up over a drag.
    private var exact = NSPoint.zero
    private var start: (side: Side, screen: CGDirectDisplayID?, out: Bool)?

    private func carry(by d: NSPoint) {
        glide?.invalidate(); glide = nil
        if start == nil { exact = panel.frame.origin }
        var o = exact
        if start == nil {
            start = (store.side, screenID, store.out)
            if store.out {
                // Put the drawer away but leave the tab under the pointer.
                let w = regions["drawer"]?.width ?? 0
                store.tuck(animated: false)
                o.x += store.side == .right ? -w : w
            }
        }
        o.x += d.x; o.y += d.y
        exact = o
        panel.setFrameOrigin(o)
        let mid = NSPoint(x: tabX + Metrics.tabWidth / 2, y: o.y + Metrics.tabBottom + Metrics.tabHeight / 2)
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(mid) }) else { return }
        screenID = s.displayID
        let side: Side = mid.x < s.frame.midX ? .left : .right
        if side != store.side { flip(to: side) }
    }

    /// Left edge of the tucked tab, in screen coordinates.
    private var tabX: CGFloat { store.side == .right ? panel.frame.maxX - Metrics.tabWidth : panel.frame.minX }

    /// Mirrors the layout inside the panel while keeping the tab itself where it is on screen.
    private func flip(to side: Side) {
        let shift = Metrics.panelWidth - Metrics.tabWidth
        store.side = side
        var o = panel.frame.origin
        o.x += side == .left ? shift : -shift
        exact.x += side == .left ? shift : -shift
        panel.setFrameOrigin(o)
    }

    private func settle() {
        // Pulled inward and let go on the same edge: that's a pull, not a move.
        if let s = start, s.side == store.side, s.screen == screenID, !s.out { store.pullOut(pin: true) }
        start = nil
        place(animated: true)
    }

    func move(to side: Side) {
        guard side != store.side else { return }
        store.tuck(animated: false)
        flip(to: side)
        place(animated: true)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}

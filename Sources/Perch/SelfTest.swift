#if DEBUG
import Carbon.HIToolbox
import SwiftUI

/// `PERCH_SELFTEST=<dir> Perch` drives the real panel with synthetic events against throwaway
/// folders in <dir> and writes window snapshots there. Debug builds only.
@MainActor
enum SelfTest {
    static func run(_ app: AppDelegate) -> Bool {
        guard let path = ProcessInfo.processInfo.environment["PERCH_SELFTEST"] else { return false }
        Task { @MainActor in
            await Runner(app: app, dir: URL(fileURLWithPath: path)).go()
            exit(Runner.failures == 0 ? 0 : 1)
        }
        return true
    }

    @MainActor final class Runner {
        static var failures = 0
        let app: AppDelegate, dir: URL
        var mac: URL { dir.appendingPathComponent("shots") }
            var store: Store { app.store }
        var panel: NSPanel { app.controller.panel }
        init(app: AppDelegate, dir: URL) { self.app = app; self.dir = dir }

        func check(_ name: String, _ ok: Bool, _ detail: Any = "") {
            print(ok ? "ok   " : "FAIL ", name, detail); fflush(stdout)
            if !ok { Self.failures += 1 }
        }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

        func image(_ url: URL, _ w: Int, _ h: Int, _ hue: CGFloat) {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGradient(starting: NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1), ending: NSColor(hue: hue + 0.12, saturation: 0.8, brightness: 0.5, alpha: 1))!.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -60)
            (url.deletingPathExtension().lastPathComponent as NSString).draw(at: NSPoint(x: CGFloat(w) * 0.1, y: CGFloat(h) * 0.45), withAttributes: [.font: NSFont.boldSystemFont(ofSize: CGFloat(w) / 7), .foregroundColor: NSColor.white])
            NSGraphicsContext.restoreGraphicsState()
            // Land it the way screencapture does: hidden temp name, then rename.
            let tmp = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent)
            try! rep.representation(using: .png, properties: [:])!.write(to: tmp)
            try! FileManager.default.moveItem(at: tmp, to: url)
        }

        /// Offscreen render, so it works on a locked screen. Glass is a flat stand-in (see Snapshot).
        func snap(_ name: String, hover: Bool = false) async {
            for s in store.shots { _ = await Thumbnails.load(s) }
            Snapshot.on = true; Snapshot.hover = hover
            let r = ImageRenderer(content: RootView(store: store, actions: Actions())
                .frame(width: Metrics.panelWidth, height: 520)
                .background(LinearGradient(colors: [.indigo, .orange], startPoint: .top, endPoint: .bottom))
                .environment(\.colorScheme, .light))
            r.scale = 2
            if let cg = r.cgImage {
                try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
            }
            Snapshot.on = false; Snapshot.hover = false
        }

        /// Region-relative point (0...1, top-left origin) to window coordinates.
        func at(_ region: String, _ x: CGFloat, _ y: CGFloat) -> NSPoint {
            let r = app.controller.regions[region] ?? .zero
            return NSPoint(x: r.minX + r.width * x, y: panel.frame.height - (r.minY + r.height * y))
        }
        func send(_ t: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) {
            panel.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!)
        }
        func click(_ p: NSPoint) async { panel.ignoresMouseEvents = false; send(.leftMouseDown, p); send(.leftMouseUp, p); await wait(0.6) }

        /// Width of a region that is actually on the panel.
        func visible(_ region: String) -> CGFloat {
            (app.controller.regions[region] ?? .zero).intersection(CGRect(origin: .zero, size: panel.frame.size)).width
        }

        /// Delivers a hotkey press the way the system does.
        func press(hotkey: UInt32) {
            var e: EventRef?, id = EventHotKeyID(signature: 0x50524348, id: hotkey)
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &e)
            SetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(e, GetApplicationEventTarget())
            ReleaseEvent(e)
        }

        /// Draws every kind of mark with real mouse events, then saves.
        func annotate() async {
            let one = store.shots.first { $0.url.lastPathComponent == "One.png" }!
            let original = try! Data(contentsOf: one.url)
            EditorWindow.quiet = true
            guard let w = EditorWindow.open(one, onSaved: { [store] in store.rescan() }) else { return check("editor opens", false) }
            await wait(0.8)
            let e = w.editor
            guard let c = e.canvas else { return check("editor opens", false) }
            check("editor opens", w.window.isVisible)
            func ev(_ t: NSEvent.EventType, _ p: CGPoint, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: c.convert(c.toView(p), to: nil), modifierFlags: mods, timestamp: 0, windowNumber: w.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            func drag(_ pts: [CGPoint], _ mods: NSEvent.ModifierFlags = []) {
                w.window.sendEvent(ev(.leftMouseDown, pts[0], mods))
                pts.dropFirst().forEach { w.window.sendEvent(ev(.leftMouseDragged, $0, mods)) }
                w.window.sendEvent(ev(.leftMouseUp, pts.last!, mods))
            }
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            /// Runs the menu command for a shortcut on this window; the menu itself only reaches an active app's key window.
            func command(_ k: String) {
                let items = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
                guard let action = items.first(where: { $0.keyEquivalent == k })?.action else { return check("menu has ⌘\(k)", false) }
                var r: NSResponder? = w.window.firstResponder
                while let x = r, !x.responds(to: action) { r = x.nextResponder }
                NSApp.sendAction(action, to: r ?? w.window.delegate, from: nil)
            }
            func key(_ s: String, _ mods: NSEvent.ModifierFlags = []) {
                let k = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: w.window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: ["z": 6, "s": 1, "r": 15][s.lowercased()] ?? 0)!
                if mods.contains(.command) { command(s) } else { w.window.sendEvent(k) }
            }
            e.tool = .blur; drag([pt(150, 350), pt(620, 560)])
            e.tool = .arrow; e.setSize(2); drag([pt(1100, 700), pt(900, 600), pt(760, 480)])
            check("arrow follows the drag", e.doc.marks.last.map { $0.tool == .arrow && hypot($0.b.x - 760, $0.b.y - 480) < 2 } == true)
            guard e.doc.marks.count == 2 else { return check("both marks were drawn", false, e.doc.marks.count) }
            drag([pt(930, 590), pt(980, 590)])
            check("a just-drawn arrow can be moved", e.doc.marks.count == 2 && abs(e.doc.marks[1].b.x - 810) < 2, e.doc.marks[1].b)
            e.tool = .line; e.paint = .green; drag([pt(100, 800), pt(500, 830)], .shift)
            check("shift keeps lines straight", e.doc.marks.last.map { abs($0.a.y - $0.b.y) < 0.5 } == true)
            key("r"); e.paint = .blue
            check("tool shortcuts work", e.tool == .rect)
            drag([pt(1150, 120), pt(1500, 340)])
            e.tool = .ellipse; drag([pt(1150, 420), pt(1500, 640)])
            e.tool = .highlight; drag([pt(150, 150), pt(400, 160), pt(700, 150)])
            check("highlighter starts yellow", e.doc.marks.last?.paint == .yellow)
            e.tool = .pen; e.paint = .purple; drag((0...30).map { pt(150 + CGFloat($0) * 15, 250 + sin(CGFloat($0) / 2) * 25) })
            e.tool = .counter; e.paint = .red; for x in [1200, 1300, 1400] { drag([pt(CGFloat(x), 760)]) }
            check("numbers count up", e.doc.marks.suffix(3).map(\.number) == [1, 2, 3])
            e.tool = .text; e.paint = .white; drag([pt(700, 740)])
            (w.window.firstResponder as? NSTextView)?.insertText("Look here", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("typing makes text", e.doc.marks.last?.text == "Look here")
            c.endTyping()
            let n = e.doc.marks.count
            key("z", .command); check("⌘Z undoes", e.doc.marks.count == n - 1)
            key("Z", [.command, .shift]); check("⇧⌘Z redoes", e.doc.marks.count == n, (e.doc.marks.count, n))
            e.tool = .select; drag([pt(720, 745)]); c.needsDisplay = true
            if let v = w.window.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("8-editor.png"))
            }
            e.tool = .crop; drag([pt(0, 0), pt(100, 100)])
            check("crop trims from the corner", e.doc.crop == CGRect(x: 100, y: 100, width: 1500, height: 800), e.doc.crop as Any)
            key("s", .command); await wait(1.5)
            let copy = mac.appendingPathComponent("One (annotated).png")
            check("⌘S saves a cropped copy and closes", ShotScanner.pixelSize(copy) == CGSize(width: 1500, height: 800) && !w.window.isVisible)
            check("the original is untouched", (try? Data(contentsOf: one.url)) == original)
            check("the copy peeks out, the original stays listed", store.peeked?.url.lastPathComponent == copy.lastPathComponent && store.shots.contains { $0.id == one.id }, store.peeked?.url.lastPathComponent ?? "-")
            try? FileManager.default.copyItem(at: copy, to: dir.appendingPathComponent("9-saved.png"))
        }

        func go() async {
            let fm = FileManager.default
            try? fm.removeItem(at: mac); try! fm.createDirectory(at: mac, withIntermediateDirectories: true)
            let suite = "perch.selftest"
            UserDefaults().removePersistentDomain(forName: suite)
            image(mac.appendingPathComponent("Old.png"), 1200, 800, 0.1)
            await wait(1)
            app.start(store: Store(defaults: UserDefaults(suiteName: suite)!), folder: mac)
            var mouse = NSPoint(x: -9999, y: -9999)      // stands in for the real pointer
            app.controller.mouse = { mouse }; app.controller.buttons = { 0 }
            await wait(1)
            check("existing files are listed without a peek", store.shots.count == 1 && !store.out)
            check("panel visible", panel.isVisible && !panel.canBecomeKey)
            check("at rest only the tab shows", !store.out && visible("tab") == Metrics.tabWidth && visible("drawer") < 1, (visible("tab"), visible("drawer")))
            await snap("0-rest")
            app.controller.stash(true); await wait(0.2)
            check("out of the way during a capture", !panel.frame.intersects(NSScreen.screens[0].frame) && panel.alphaValue == 0)
            app.controller.stash(false); await wait(0.2)
            check("back afterwards", app.controller.onScreen && panel.alphaValue == 1 && abs(panel.frame.maxX - NSScreen.screens[0].visibleFrame.maxX) < 1)
            let lost = panel.windowNumber
            panel.orderOut(nil); await wait(6)
            check("a lost panel is replaced", app.controller.onScreen && panel.windowNumber != lost)

            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!; cal.locale = Locale(identifier: "en_US")
            let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 21))!
            // Minutes before 9 PM.
            func groups(_ ago: [Double]) -> [String] {
                ShotGroup.make(ago.map { Shot(url: URL(fileURLWithPath: "/\($0)"), date: now.addingTimeInterval(-$0 * 60), size: .zero) }, now: now, calendar: cal)
                    .map { "\($0.title) ×\($0.shots.count)".replacingOccurrences(of: "[\\u2009\\u202F]", with: " ", options: .regularExpression) }
            }
            let day = 1440.0
            let named = groups([2, 9, 40, 50, 62, 180, 1300, day, day + 10, 3 * day, 3 * day + 5, 12 * day, 60 * day, 400 * day])
            check("shots taken together are grouped", named == ["Just Now ×2", "7:58 – 8:20 PM ×3", "6:00 PM ×1", "Yesterday, 11:20 PM ×1", "Yesterday, 8:50 – 9:00 PM ×2",
                "Sunday ×2", "Fri, Dec 11 ×1", "October ×1", "November 2025 ×1"], named)
            let steady = groups(stride(from: 100, through: 220, by: 10).map { Double($0) })
            check("a steady run splits by the hour", steady == ["6:30 – 7:20 PM ×6", "5:20 – 6:20 PM ×7"], steady)

            let t = Date()
            image(mac.appendingPathComponent("One.png"), 1600, 900, 0.55)
            while store.peeked == nil && Date().timeIntervalSince(t) < 5 { await wait(0.02) }
            check("a new screenshot is picked up", store.peeked?.url.lastPathComponent == "One.png", String(format: "%.2fs", Date().timeIntervalSince(t)))
            await wait(0.6)
            check("it peeks out on the new shot", store.out && !store.pinned && visible("drawer") > 200, visible("drawer"))
            check("a peek leaves Escape alone", !app.hotkeys.escapeActive)
            await snap("1-peek"); await snap("1-peek-hover", hover: true)
            await wait(3.6)
            check("then tucks itself away", !store.out && store.peeked == nil)
            let spot = at("tab", 0.5, 0.5)
            mouse = NSPoint(x: panel.frame.minX + spot.x, y: panel.frame.minY + spot.y); app.controller.updateHitTesting(); await wait(0.7)
            check("hovering the tab opens everything", store.out && !store.pinned && store.peeked == nil && visible("drawer") == Metrics.trayWidth)
            mouse = NSPoint(x: -9999, y: -9999); app.controller.updateHitTesting(); await wait(1)
            check("leaving puts it back", !store.out)
            await click(at("tab", 0.5, 0.5))
            check("clicking the tab pins it, on everything", store.out && store.pinned && store.peeked == nil)
            image(mac.appendingPathComponent("Two.png"), 1400, 1000, 0.75); await wait(1)
            image(mac.appendingPathComponent("Three.png"), 1800, 800, 0.9); await wait(1.2)
            check("shots landing while it is open just join the list", store.peeked == nil && store.shots.map(\.url.lastPathComponent) == ["Three.png", "Two.png", "One.png", "Old.png"], store.shots.map(\.url.lastPathComponent))
            store.tuck(); await wait(0.8)

            check("Escape is free while tucked", !app.hotkeys.escapeActive)
            store.pullOut(pin: true); await wait(0.6)
            app.hotkeys.capturing = true
            check("Escape still cancels a capture", !app.hotkeys.escapeActive)
            app.hotkeys.capturing = false
            check("Escape is live while open", app.hotkeys.escapeActive)
            press(hotkey: Hotkeys.escapeID); await wait(0.8)
            check("Escape closes the drawer", !store.out && !store.pinned && !app.hotkeys.escapeActive)

            // Hit area: pieces catch the mouse, the empty panel doesn't.
            let f = panel.frame, c = at("tab", 0.5, 0.5)
            check("tab catches clicks", app.controller.hits(NSPoint(x: f.minX + c.x, y: f.minY + c.y)))
            check("empty area passes clicks through", !app.controller.hits(NSPoint(x: f.minX + 20, y: f.maxY - 20)))

            for i in 1...4 { image(mac.appendingPathComponent("Tall \(i).png"), 590, 1278, CGFloat(i) * 0.2); await wait(0.1) }
            await wait(1.5)
            check("a burst of shots all land", store.shots.count == 8)
            check("the peek shows the newest", store.peeked == store.shots.first, store.peeked?.url.lastPathComponent ?? "-")
            await snap("3-portrait", hover: true)
            await click(at("tab", 0.5, 0.5))
            check("clicking the tab during a peek opens everything", store.pinned && store.peeked == nil)

            // Age two files so the tray has more than one group.
            let real = store.shots
            store.apply(real.enumerated().map { i, s in i < real.count - 3 ? s : Shot(url: s.url, date: s.date.addingTimeInterval(i == real.count - 1 ? -86400 * 60 : -86400 * 4), size: s.size) })
            await wait(0.6); await snap("5-groups")
            store.apply(real); await wait(0.3)
            await snap("5-tray")
            store.toggleSelected(store.shots.prefix(1).map(\.id) + store.shots.suffix(2).map(\.id)); await wait(0.6); await snap("6-select")

            let pb = NSPasteboard(name: .init("perch.selftest"))
            Clipboard.copy(store.selectedShots, to: pb)
            let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            check("copying 3 yields 3 files", urls.count == 3 && urls.allSatisfy { fm.fileExists(atPath: $0.path) })
            Clipboard.copy([store.shots.last!], to: pb)
            check("single copy also carries pixels", NSImage(data: pb.data(forType: .png) ?? Data()) != nil)
            check("drag carries one item per shot", DragSurfaceView.items(for: store.selectedShots, at: .zero).count == 3)

            await click(at("tab", 0.5, 0.5)); await wait(0.8)
            check("clicking again puts it away", !store.out && !store.selecting && visible("drawer") < 1)

            // Drag the tab across the screen, starting with the drawer out.
            store.pullOut(pin: true); await wait(0.7)
            check("the open drawer takes clicks", visible("drawer") == Metrics.trayWidth && app.controller.hits(NSPoint(x: panel.frame.maxX - 150, y: panel.frame.minY + 200)), visible("drawer"))
            let grab = at("tab", 0.5, 0.5)
            var pointer = NSPoint(x: panel.frame.minX + grab.x, y: panel.frame.minY + grab.y)
            TabSurfaceView.pointer = { _ in pointer }
            panel.ignoresMouseEvents = false
            send(.leftMouseDown, grab)
            let v = NSScreen.screens[0].visibleFrame
            let from = pointer.x
            func tabMid() -> CGFloat { panel.frame.minX + (app.controller.regions["tab"]?.midX ?? 0) }
            for i in 1...30 {
                pointer.x = from + (v.minX + 200 - from) * CGFloat(i) / 30; send(.leftMouseDragged, grab); await wait(0.01)
                if i == 6 { await wait(0.1); check("tab stays under the pointer", abs(tabMid() - pointer.x) < 12, tabMid() - pointer.x) }
            }
            check("side flips mid-drag", store.side == .left)
            await wait(0.2)
            check("still under the pointer after flipping", abs(tabMid() - pointer.x) < 12, [tabMid(), pointer.x, panel.frame.minX, app.controller.regions["tab"]!.minX, panel.frame.width])
            send(.leftMouseUp, grab); await wait(0.6)
            check("snaps to the left edge", abs(panel.frame.minX - v.minX) < 1 && app.controller.regions["tab"]!.minX < 1 && visible("drawer") < 1)
            check("side is remembered", store.defaults.string(forKey: "side") == "left")
            store.pullOut(pin: true); await wait(0.6); await snap("7-left")
            app.controller.move(to: .right); await wait(0.6)
            check("menu moves it back right", abs(panel.frame.maxX - v.maxX) < 1 && !store.out, panel.frame.maxX)

            await annotate()

            // Lifecycle.
            try? fm.removeItem(at: mac.appendingPathComponent("Two.png")); await wait(1.2)
            check("a deleted file leaves the list", !store.shots.contains { $0.url.lastPathComponent == "Two.png" } && store.shots.count == 8, store.shots.count)
            let one = mac.appendingPathComponent("One.png")
            store.dismiss([store.shots.first { $0.url.lastPathComponent == "One.png" }!.id]); store.rescan(); await wait(0.6)
            check("removing a shot keeps its file", fm.fileExists(atPath: one.path) && !store.shots.contains { $0.url.lastPathComponent == "One.png" })

            var pressed: CaptureKind?
            app.hotkeys.onPress = { pressed = $0 }
            press(hotkey: 4); check("⌘⇧4 captures an area", pressed == .area)
            press(hotkey: 3); check("⌘⇧3 captures the screen", pressed == .screen)
            UserDefaults().removePersistentDomain(forName: suite)
            print(Self.failures == 0 ? "ALL PASSED" : "\(Self.failures) FAILED")
        }
    }
}
#endif

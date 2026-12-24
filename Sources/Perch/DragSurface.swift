import SwiftUI

/// The AppKit layer under each thumbnail: real multi-file drags, plus click and right-click.
/// SwiftUI's own .onDrag can only carry a single item.
struct DragSurface: View {
    var shots: () -> [Shot]
    var onClick: (Int, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var menu: (() -> NSMenu)? = nil

    var body: some View {
        if Snapshot.on { Color.clear } else { Layer(config: self) }
    }

    private struct Layer: NSViewRepresentable {
        let config: DragSurface
        func makeNSView(context: Context) -> DragSurfaceView { let v = DragSurfaceView(); v.config = config; return v }
        func updateNSView(_ v: DragSurfaceView, context: Context) { v.config = config }
    }
}

final class DragSurfaceView: NSView, NSDraggingSource {
    var config: DragSurface!
    private var down: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { config.menu?() }

    override func mouseDown(with event: NSEvent) { down = event }

    override func mouseDragged(with event: NSEvent) {
        guard let start = down else { return }
        let a = start.locationInWindow, b = event.locationInWindow
        guard hypot(a.x - b.x, a.y - b.y) > 4 else { return }
        down = nil
        let shots = config.shots()
        guard !shots.isEmpty else { return }
        let session = beginDraggingSession(with: Self.items(for: shots, at: convert(b, from: nil)), event: start, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        config.onClick(event.clickCount, event.modifierFlags)
    }

    static func items(for shots: [Shot], at p: NSPoint) -> [NSDraggingItem] {
        shots.enumerated().map { i, shot in
            let item = NSDraggingItem(pasteboardWriter: shot.url as NSURL)
            let k = min(130 / max(shot.size.width, 1), 130 / max(shot.size.height, 1))
            let size = NSSize(width: max(shot.size.width * k, 24), height: max(shot.size.height * k, 24))
            let off = CGFloat(min(i, 4)) * 5
            let img = Thumbnails.cached(shot) ?? NSWorkspace.shared.icon(forFile: shot.url.path)
            item.setDraggingFrame(NSRect(x: p.x - size.width / 2 + off, y: p.y - size.height / 2 + off, width: size.width, height: size.height),
                                  contents: rounded(img, size))
            return item
        }
    }

    private static func rounded(_ img: NSImage, _ size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).addClip()
            img.draw(in: r)
            return true
        }
    }

    // Copy only: dropping on a Finder folder must never move the original out of the tray.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
}

/// The tab's layer: click pins the drawer, dragging carries the whole thing to the other side.
struct TabSurface: View {
    var onClick: () -> Void
    var onMove: (NSPoint) -> Void
    var onDrop: () -> Void
    var menu: () -> NSMenu

    var body: some View {
        if Snapshot.on { Color.clear } else { Layer(config: self) }
    }

    private struct Layer: NSViewRepresentable {
        let config: TabSurface
        func makeNSView(context: Context) -> TabSurfaceView { let v = TabSurfaceView(); v.config = config; return v }
        func updateNSView(_ v: TabSurfaceView, context: Context) { v.config = config }
    }
}

final class TabSurfaceView: NSView {
    var config: TabSurface!
    private var last: NSPoint?
    private var moving = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { config.menu() }

    /// The live pointer, not the event's window coordinates: the window is moving underneath them.
    static var pointer: (NSEvent) -> NSPoint = { _ in NSEvent.mouseLocation }
    private func screenPoint(_ e: NSEvent) -> NSPoint { Self.pointer(e) }

    override func mouseDown(with e: NSEvent) { last = screenPoint(e); moving = false }
    override func mouseDragged(with e: NSEvent) {
        guard let from = last else { return }
        let p = screenPoint(e)
        if !moving && hypot(p.x - from.x, p.y - from.y) < 5 { return }
        moving = true
        last = p
        config.onMove(NSPoint(x: p.x - from.x, y: p.y - from.y))
    }
    override func mouseUp(with e: NSEvent) {
        guard last != nil else { return }
        last = nil
        moving ? config.onDrop() : config.onClick()
        moving = false
    }
}

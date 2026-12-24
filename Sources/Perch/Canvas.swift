import AppKit

/// Where annotations are drawn, moved and typed.
final class CanvasView: NSView, NSTextViewDelegate {
    let editor: Editor
    private var typing: NSTextView?
    private var typingID: UUID?

    private enum Grab { case create, move(CGPoint), handle(Int), cropNew(CGPoint), cropMove(CGPoint), cropHandle(Int) }
    private var grab: Grab?
    private var before: Editor.Doc?

    init(_ editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        editor.canvas = self
        setAccessibilityLabel("Screenshot")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// The first stroke counts even if another app was in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); layoutTyping(); needsDisplay = true }

    func refresh() { layoutTyping(); needsDisplay = true; window?.invalidateCursorRects(for: self) }

    // MARK: Geometry

    /// The part of the picture on show: all of it while cropping, otherwise just the crop.
    private var shown: CGRect { editor.tool == .crop ? editor.picture.rect : editor.doc.crop ?? editor.picture.rect }

    /// View points per image pixel. Fits the window; small shots grow a little, never past 1:1 pixels otherwise.
    var zoom: CGFloat {
        let s = shown.size, longest = max(s.width, s.height)
        let fit = min((bounds.width - 48) / s.width, (bounds.height - 48) / s.height)
        let natural = 1 / (window?.backingScaleFactor ?? 2)
        return max(0.01, min(fit, max(natural, min(1, 500 / longest))))
    }
    private var origin: CGPoint {
        CGPoint(x: (bounds.width - shown.width * zoom) / 2 - shown.minX * zoom, y: (bounds.height - shown.height * zoom) / 2 - shown.minY * zoom)
    }
    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom + origin.x, y: p.y * zoom + origin.y) }
    private func toImage(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / zoom, y: (p.y - origin.y) / zoom) }
    private func toView(_ r: CGRect) -> CGRect { CGRect(origin: toView(r.origin), size: CGSize(width: r.width * zoom, height: r.height * zoom)) }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let area = toView(shown)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: CGColor(gray: 0, alpha: 0.35))
        ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(area)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.clip(to: area)
        ctx.translateBy(x: origin.x, y: origin.y); ctx.scaleBy(x: zoom, y: zoom)
        editor.picture.draw(editor.doc.marks.filter { $0.id != typingID }, in: ctx, scale: zoom * (window?.backingScaleFactor ?? 2))
        ctx.restoreGState()

        if editor.tool == .crop { drawCrop(ctx) }
        else if let m = editor.selected, typing == nil {
            if m.handles.isEmpty {
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(1.5)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                let pad = m.tool.isStroke ? m.width * (m.tool == .highlight ? 2.5 : 0.5) * zoom : 0
                ctx.stroke(toView(m.bounds).insetBy(dx: -4 - pad, dy: -4 - pad)); ctx.setLineDash(phase: 0, lengths: [])
            }
            m.handles.forEach { knob(toView($0), ctx) }
        }
    }

    private func knob(_ p: CGPoint, _ ctx: CGContext) {
        let r = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
        ctx.setFillColor(.white); ctx.fillEllipse(in: r)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(2); ctx.strokeEllipse(in: r)
    }

    private func drawCrop(_ ctx: CGContext) {
        let r = toView(cropRect)
        ctx.saveGState()
        ctx.addRect(toView(shown)); ctx.addRect(r)
        ctx.setFillColor(gray: 0, alpha: 0.55); ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(gray: 1, alpha: 0.35); ctx.setLineWidth(0.5)
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY), CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y)])
        }
        ctx.setStrokeColor(.white); ctx.setLineWidth(1.5); ctx.stroke(r)
        ctx.restoreGState()
        cropHandles.forEach { knob(toView($0), ctx) }
    }

    private var cropRect: CGRect { editor.doc.crop ?? editor.picture.rect }
    /// Corners clockwise from top left, then top, right, bottom, left.
    private var cropHandles: [CGPoint] {
        let r = cropRect
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
                CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: editor.tool == .select ? .arrow : editor.tool == .text ? .iBeam : .crosshair)
    }

    // MARK: Mouse

    private func near(_ handles: [CGPoint], _ p: CGPoint) -> Int? {
        handles.indices.filter { hypot(handles[$0].x - p.x, handles[$0].y - p.y) * zoom < 10 }
            .min { hypot(handles[$0].x - p.x, handles[$0].y - p.y) < hypot(handles[$1].x - p.x, handles[$1].y - p.y) }
    }

    override func mouseDown(with e: NSEvent) {
        let wasTyping = typing != nil
        endTyping()
        window?.makeFirstResponder(self)
        let p = toImage(convert(e.locationInWindow, from: nil))
        before = editor.doc
        grab = nil
        defer { needsDisplay = true }

        if editor.tool == .crop {
            if let i = near(cropHandles, p) { grab = .cropHandle(i) }
            else if editor.doc.crop != nil, cropRect.contains(p) { grab = .cropMove(p) }
            else { grab = .cropNew(p) }
            return
        }
        if let m = editor.selected {
            if let i = near(m.handles, p) { grab = .handle(i); return }
            if editor.tool != .text, m.hit(p, 5 / zoom, inside: editor.tool == .select) {
                if m.tool == .text && e.clickCount == 2 { return beginTyping(m) }
                grab = .move(p); return
            }
        }
        if editor.tool == .select || editor.tool == .text {
            let hit = editor.doc.marks.last { (editor.tool == .select || $0.tool == .text) && $0.hit(p, 5 / zoom, inside: false) }
                ?? (editor.tool == .select ? editor.doc.marks.last { $0.hit(p, 5 / zoom, inside: true) } : nil)
            if let hit {
                editor.selection = hit.id
                if hit.tool == .text && (editor.tool == .text || e.clickCount == 2) { return beginTyping(hit) }
                grab = .move(p); return
            }
            editor.selection = nil
            if editor.tool == .select || wasTyping { return }   // the click that ends typing doesn't start another
        }

        var m = Mark(tool: editor.tool, a: p, b: p, paint: editor.paint, width: editor.width)
        if m.tool.isStroke { m.points = [p] }
        if m.tool == .counter { m.number = (editor.doc.marks.map(\.number).max() ?? 0) + 1 }
        if m.tool == .text {
            m.a.y -= m.font.pointSize * 0.6
            return beginTyping(m)
        }
        editor.doc.marks.append(m)
        editor.selection = m.id
        grab = .create
    }

    override func mouseDragged(with e: NSEvent) {
        guard let grab else { return }
        let p = toImage(convert(e.locationInWindow, from: nil))
        let shift = e.modifierFlags.contains(.shift)
        switch grab {
        case .create:
            editor.change { m in
                if m.tool == .counter { m.a = p; m.b = p }
                else if m.tool.isStroke {
                    if shift { m.points = [m.points[0], p] }
                    else if let l = m.points.last, hypot(l.x - p.x, l.y - p.y) * self.zoom > 2 { m.points.append(p) }
                } else { m.b = shift ? Self.constrain(p, from: m.a, box: m.tool.isBox) : p }
            }
        case .handle(let i):
            editor.change { m in m.moveHandle(i, to: shift && m.tool.isLine ? Self.constrain(p, from: i == 0 ? m.b : m.a, box: false) : p) }
        case .move(let from):
            editor.change { $0.offset(CGPoint(x: p.x - from.x, y: p.y - from.y)) }
            self.grab = .move(p)
        case .cropNew(let from):
            guard hypot(p.x - from.x, p.y - from.y) * zoom > 5 else { return }
            setCrop(CGRect(x: min(p.x, from.x), y: min(p.y, from.y), width: abs(p.x - from.x), height: abs(p.y - from.y)))
        case .cropMove(let from):
            var r = cropRect; let full = editor.picture.rect
            r.origin.x = max(0, min(full.width - r.width, r.minX + p.x - from.x))
            r.origin.y = max(0, min(full.height - r.height, r.minY + p.y - from.y))
            editor.doc.crop = r
            self.grab = .cropMove(p)
        case .cropHandle(let i):
            guard let r = before.map({ $0.crop ?? editor.picture.rect }) else { return }
            var (x0, y0, x1, y1) = (r.minX, r.minY, r.maxX, r.maxY)
            if [0, 3, 7].contains(i) { x0 = p.x }
            if [1, 2, 5].contains(i) { x1 = p.x }
            if [0, 1, 4].contains(i) { y0 = p.y }
            if [2, 3, 6].contains(i) { y1 = p.y }
            setCrop(CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)))
        }
        needsDisplay = true
    }

    private func setCrop(_ r: CGRect) {
        let c = r.intersection(editor.picture.rect).integral
        if !c.isNull, c.width >= 8, c.height >= 8 { editor.doc.crop = c }
    }

    override func mouseUp(with e: NSEvent) {
        defer { grab = nil; before = nil; needsDisplay = true }
        guard let grab, let before else { return }
        // A bare click with a drag-to-draw tool leaves nothing behind.
        if case .create = grab, let m = editor.selected, m.tool != .counter, !m.tool.isStroke, hypot(m.b.x - m.a.x, m.b.y - m.a.y) * zoom < 4 {
            editor.doc = before; editor.selection = nil; return
        }
        editor.commit(from: before)
    }

    static func constrain(_ p: CGPoint, from a: CGPoint, box: Bool) -> CGPoint {
        let dx = p.x - a.x, dy = p.y - a.y
        if box { let s = max(abs(dx), abs(dy)); return CGPoint(x: a.x + (dx < 0 ? -s : s), y: a.y + (dy < 0 ? -s : s)) }
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * .pi / 4, len = hypot(dx, dy)
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    // MARK: Text

    var isTyping: Bool { typing != nil }

    private func beginTyping(_ m: Mark) {
        let start = editor.doc
        if !editor.doc.marks.contains(where: { $0.id == m.id }) { editor.doc.marks.append(m) }
        before = start
        editor.selection = m.id
        typingID = m.id
        let t = NSTextView(frame: .zero)
        t.isRichText = false; t.drawsBackground = false; t.allowsUndo = true; t.importsGraphics = false
        t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticDashSubstitutionEnabled = false
        t.textContainerInset = .zero
        t.textContainer?.lineFragmentPadding = 0
        t.textContainer?.widthTracksTextView = false
        t.textContainer?.containerSize = NSSize(width: 1e5, height: 1e5)
        t.string = m.text
        t.delegate = self
        typing = t; typingStart = start
        addSubview(t)
        layoutTyping()
        window?.makeFirstResponder(t)
        t.selectAll(nil)
        needsDisplay = true
    }
    private var typingStart: Editor.Doc?

    private func layoutTyping() {
        guard let t = typing, let m = editor.doc.marks.first(where: { $0.id == typingID }) else { return }
        let f = Mark.font(m.font.pointSize * zoom)
        t.font = f; t.textColor = m.paint.color; t.insertionPointColor = m.paint.color
        let s = (t.string as NSString).size(withAttributes: [.font: f])
        t.frame = NSRect(origin: toView(m.a), size: NSSize(width: s.width + f.pointSize, height: max(s.height, f.pointSize * 1.3)))
    }

    func textDidChange(_ n: Notification) {
        guard let t = typing else { return }
        editor.change { $0.text = t.string }
        layoutTyping()
    }
    func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.cancelOperation(_:)) { endTyping(); return true }
        return false
    }

    func endTyping() {
        guard let t = typing, let id = typingID, let start = typingStart else { return }
        typing = nil; typingID = nil; typingStart = nil
        t.delegate = nil
        t.removeFromSuperview()
        if t.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editor.doc.marks.removeAll { $0.id == id }; editor.selection = nil
        }
        editor.commit(from: start)
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: Keys and menu commands

    override func keyDown(with e: NSEvent) {
        let step: CGFloat = (e.modifierFlags.contains(.shift) ? 10 : 1) / zoom
        switch e.specialKey {
        case .delete, .deleteForward, .backspace: return editor.removeSelected()
        case .leftArrow: return editor.nudge(-step, 0)
        case .rightArrow: return editor.nudge(step, 0)
        case .upArrow: return editor.nudge(0, -step)
        case .downArrow: return editor.nudge(0, step)
        case .carriageReturn, .enter: if editor.tool == .crop { editor.tool = .select }; return
        default: break
        }
        if e.keyCode == 53 {
            if editor.tool == .crop { editor.tool = .select } else { editor.selection = nil }
            return
        }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, let c = e.charactersIgnoringModifiers?.lowercased() {
            if let t = Tool.allCases.first(where: { $0.key == c }) { editor.tool = t; return }
            if let n = Int(c), (1...Paint.allCases.count).contains(n) { editor.paint = Paint(rawValue: n - 1)!; return }
        }
        super.keyDown(with: e)
    }

    @objc func undo(_ sender: Any?) { if let t = typing { t.undoManager?.undo() } else { editor.undo() } }
    @objc func redo(_ sender: Any?) { if let t = typing { t.undoManager?.redo() } else { editor.redo() } }
    @objc func copy(_ sender: Any?) { editor.copy() }
    @objc func delete(_ sender: Any?) { editor.removeSelected() }
}

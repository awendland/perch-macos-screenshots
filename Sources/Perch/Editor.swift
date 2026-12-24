import SwiftUI

@MainActor
final class Editor: ObservableObject {
    struct Doc: Equatable { var marks: [Mark] = []; var crop: CGRect? }
    static let widths: [CGFloat] = [2.5, 4, 6.5, 10]

    let shot: Shot
    let picture: Picture
    weak var canvas: CanvasView?
    var onSaved: () -> Void = {}
    var close: () -> Void = {}

    @Published var doc = Doc() { didSet { canvas?.refresh() } }
    @Published var selection: UUID? {
        didSet {
            // The palette always describes the selected mark.
            if let m = selected { paints[m.tool] = m.paint; paintShown = m.paint; size = Self.widths.firstIndex { abs($0 * picture.unit - m.width) < 0.01 } ?? size }
            else { paintShown = paints[tool] ?? .red }
            canvas?.refresh()
        }
    }
    @Published var tool: Tool = .arrow {
        willSet { if newValue != tool { canvas?.endTyping() } }
        didSet { if tool != oldValue { selection = nil }; canvas?.refresh() }
    }
    @Published private(set) var size = 1
    @Published private(set) var paintShown: Paint = .red
    @Published private(set) var copied = false
    @Published private var undone: [Doc] = []
    @Published private var history: [Doc] = []
    /// Highlighter keeps its own colour; everything else shares one.
    private var paints: [Tool: Paint] = [.highlight: .yellow]
    private var output: URL?
    private var settled = Doc()                 // last saved or copied

    init?(_ shot: Shot) {
        guard let p = Picture(shot.url) else { return nil }
        self.shot = shot; picture = p
    }

    var selected: Mark? { doc.marks.first { $0.id == selection } }
    var width: CGFloat { Self.widths[size] * picture.unit }
    var dirty: Bool { doc != settled }
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    var paint: Paint {
        get { paintShown }
        set {
            paintShown = newValue
            let kind = selected?.tool ?? tool
            if kind == .highlight { paints[.highlight] = newValue }
            else { for t in Tool.allCases where t != .highlight { paints[t] = newValue } }
            edit { $0.paint = newValue }
        }
    }
    func setSize(_ i: Int) { size = i; let w = width; edit { $0.width = w } }

    /// Live change to the selected mark, no history entry.
    func change(_ f: (inout Mark) -> Void) {
        guard let i = doc.marks.firstIndex(where: { $0.id == selection }) else { return }
        var d = doc; f(&d.marks[i]); doc = d
    }
    private func edit(_ f: (inout Mark) -> Void) {
        let b = doc; change(f)
        if canvas?.isTyping != true { commit(from: b) }   // typing records one step when it ends
    }

    func commit(from before: Doc) {
        guard before != doc else { return }
        history.append(before); undone = []
    }
    func undo() { canvas?.endTyping(); guard let d = history.popLast() else { return }; undone.append(doc); doc = d; selection = nil }
    func redo() { canvas?.endTyping(); guard let d = undone.popLast() else { return }; history.append(doc); doc = d; selection = nil }
    func removeSelected() { let b = doc; doc.marks.removeAll { $0.id == selection }; selection = nil; commit(from: b) }
    func nudge(_ x: CGFloat, _ y: CGFloat) { edit { $0.offset(CGPoint(x: x, y: y)) } }

    // MARK: Out

    func copy() {
        canvas?.endTyping()
        guard let d = picture.png(doc.marks, crop: doc.crop) else { return NSSound.beep() }
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setData(d, forType: .png)
        settled = doc
        withAnimation(.snappy(duration: 0.15)) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { withAnimation { self.copied = false } }
    }

    /// Writes a copy beside the original, which is never changed. Saving again updates that same copy.
    @discardableResult
    func write() -> Shot? {
        canvas?.endTyping()
        if doc == Doc() && output == nil { return shot }
        let url = output ?? Self.freeName(beside: shot.url)
        guard let d = picture.png(doc.marks, crop: doc.crop) else { return nil }
        do { try d.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal(); return nil }
        // On a shared folder like the Desktop, this tag is how Perch recognises screenshots.
        let tag = "com.apple.metadata:kMDItemIsScreenCapture"
        let n = getxattr(shot.url.path, tag, nil, 0, 0, 0)
        if n > 0 {
            var buf = [UInt8](repeating: 0, count: n)
            if getxattr(shot.url.path, tag, &buf, n, 0, 0) == n { setxattr(url.path, tag, buf, n, 0, 0) }
        }
        output = url; settled = doc
        onSaved()
        return Shot(url: url, date: Date(), size: ShotScanner.pixelSize(url) ?? shot.size)
    }

    func save() { if write() != nil { close() } }

    static func freeName(beside url: URL) -> URL {
        let dir = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent
        var n = 1
        while true {
            let u = dir.appendingPathComponent("\(stem) (annotated\(n == 1 ? "" : " \(n)")).png")
            if !FileManager.default.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }
}

// MARK: Toolbar

struct EditorView: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 1) { ForEach(Tool.allCases, id: \.self) { toolButton($0) } }
                Divider().frame(height: 20)
                HStack(spacing: 5) { ForEach(Paint.allCases, id: \.self) { swatch($0) } }
                Divider().frame(height: 20)
                HStack(spacing: 1) { ForEach(Editor.widths.indices, id: \.self) { sizeButton($0) } }
                Spacer(minLength: 8)
                icon("arrow.uturn.backward", "Undo (⌘Z)", on: false) { editor.undo() }.disabled(!editor.canUndo)
                icon("arrow.uturn.forward", "Redo (⇧⌘Z)", on: false) { editor.redo() }.disabled(!editor.canRedo)
                Label("Drag", systemImage: "hand.draw").font(.system(size: 12, weight: .medium)).fixedSize()
                    .padding(.horizontal, 9).frame(height: 26).background(.quaternary, in: .rect(cornerRadius: 7))
                    .overlay(DragSurface(shots: { editor.write().map { [$0] } ?? [] }))
                    .help("Drag the annotated image into another app").accessibilityLabel("Drag the annotated image")
                Button { editor.copy() } label: { Text(editor.copied ? "Copied" : "Copy").frame(width: 46) }.help("Copy (⌘C)")
                Button("Save") { editor.save() }.fixedSize().buttonStyle(.borderedProminent).help("Save a copy next to the original (⌘S)")
            }
            .padding(.horizontal, 14).frame(height: 48)
            .background(.bar)
            Divider()
            CanvasHost(editor: editor).background(Color(nsColor: .underPageBackgroundColor))
        }
        .frame(minWidth: 1020, minHeight: 420)
        .ignoresSafeArea()
    }

    private func toolButton(_ t: Tool) -> some View {
        icon(t.symbol, "\(t.title) (\(t.key.uppercased()))", on: editor.tool == t) { editor.tool = t }
    }

    private func icon(_ symbol: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(width: 30, height: 28).background(on ? Color.accentColor : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }.buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func swatch(_ p: Paint) -> some View {
        let on = editor.paintShown == p
        return Button { editor.paint = p } label: {
            Circle().fill(Color(nsColor: p.color)).frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 0.75))
                .padding(3).overlay(Circle().strokeBorder(Color.accentColor, lineWidth: on ? 2 : 0)).contentShape(.circle)
        }.buttonStyle(.plain).help("\(p.name) (\(p.rawValue + 1))").accessibilityLabel(p.name).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func sizeButton(_ i: Int) -> some View {
        let on = editor.size == i, d = [4.0, 7, 10, 14][i]
        return Button { editor.setSize(i) } label: {
            Circle().fill(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)).frame(width: d, height: d)
                .frame(width: 24, height: 28).background(on ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }.buttonStyle(.plain).help(["Small", "Medium", "Large", "Extra large"][i]).accessibilityLabel(["Small", "Medium", "Large", "Extra large"][i])
    }
}

private struct CanvasHost: NSViewRepresentable {
    let editor: Editor
    func makeNSView(context: Context) -> CanvasView { CanvasView(editor) }
    func updateNSView(_ v: CanvasView, context: Context) {}
}

// MARK: Window

@MainActor
final class EditorWindow: NSObject, NSWindowDelegate {
    private(set) static var all: [EditorWindow] = []
    let editor: Editor
    let window: NSWindow

    @discardableResult
    static func open(_ shot: Shot, onSaved: @escaping () -> Void) -> EditorWindow? {
        if let w = all.first(where: { $0.editor.shot.id == shot.id }) { w.show(); return w }
        guard let e = Editor(shot) else { NSSound.beep(); return nil }
        e.onSaved = onSaved
        let w = EditorWindow(e)
        all.append(w)
        w.show()
        return w
    }

    private init(_ e: Editor) {
        editor = e
        let area = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let k = 1 / (NSScreen.main?.backingScaleFactor ?? 2)
        let size = NSSize(width: min(max(e.picture.size.width * k + 80, 1040), area.width * 0.9),
                          height: min(max(e.picture.size.height * k + 160, 520), area.height * 0.9))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = e.shot.url.lastPathComponent
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let host = NSHostingView(rootView: EditorView(editor: e))
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.setContentSize(size)
        window.center()
        e.close = { [weak self] in self?.window.close() }
    }

    #if DEBUG
    /// The self-test edits off screen, without taking focus.
    static var quiet = false
    #endif

    private func show() {
        #if DEBUG
        if Self.quiet {
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFrontRegardless()
            if let c = editor.canvas { window.makeFirstResponder(c) }
            return
        }
        #endif
        // A Dock icon and ⌘-Tab entry while an editor is open, so the window can't get lost.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if let c = editor.canvas { window.makeFirstResponder(c) }
    }

    func windowShouldClose(_ w: NSWindow) -> Bool {
        editor.canvas?.endTyping()
        guard editor.dirty else { return true }
        let a = NSAlert()
        a.messageText = "Save your annotations?"
        a.informativeText = "They’re saved as a copy. The original screenshot stays as it is."
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Discard").hasDestructiveAction = true
        a.beginSheetModal(for: w) { [self] r in
            if r == .alertFirstButtonReturn { editor.save() } else if r == .alertThirdButtonReturn { window.close() }
        }
        return false
    }

    func windowWillClose(_ n: Notification) {
        Self.all.removeAll { $0 === self }
        if Self.all.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }

    static func confirmQuit() -> Bool {
        all.forEach { $0.editor.canvas?.endTyping() }
        guard all.contains(where: \.editor.dirty) else { return true }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Quit without saving your annotations?"
        a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Quit").hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }

    @objc private func saveDocument(_ sender: Any?) { editor.save() }

    /// Only visible while an editor is open, but it is also what makes ⌘Z, ⌘C, ⌘V and ⌘W work.
    static func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [(String, Selector, String, NSEvent.ModifierFlags)]) {
            let m = NSMenu(title: title)
            for (t, s, k, f) in items { m.addItem(withTitle: t, action: s, keyEquivalent: k).keyEquivalentModifierMask = f }
            let i = NSMenuItem(); i.submenu = m; bar.addItem(i)
        }
        menu("Perch", [("Quit Perch", #selector(NSApplication.terminate(_:)), "q", .command)])
        menu("File", [("Save", #selector(saveDocument(_:)), "s", .command), ("Close", #selector(NSWindow.performClose(_:)), "w", .command)])
        menu("Edit", [("Undo", Selector(("undo:")), "z", .command), ("Redo", Selector(("redo:")), "Z", .command),
                      ("Cut", #selector(NSText.cut(_:)), "x", .command), ("Copy", #selector(NSText.copy(_:)), "c", .command),
                      ("Paste", #selector(NSText.paste(_:)), "v", .command), ("Select All", #selector(NSText.selectAll(_:)), "a", .command)])
        return bar
    }
}

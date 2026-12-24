import SwiftUI

enum Side: String { case left, right }
@MainActor
final class Store: ObservableObject {
    static let spring = Animation.spring(response: 0.36, dampingFraction: 0.8)

    @Published private(set) var shots: [Shot] = []           // newest first, minus dismissed
    @Published var side: Side { didSet { defaults.set(side.rawValue, forKey: "side") } }
    /// The shot being shown off after landing; nil means the drawer shows everything.
    @Published private(set) var peeked: Shot?
    @Published var selecting = false
    @Published var selected: Set<String> = []
    @Published var copied: String?                           // which control shows the checkmark
    @Published var pointerInside = false { didSet { if pointerInside != oldValue { pointerMoved() } } }
    /// Slid out from the screen edge. `pinned` keeps it out after the pointer leaves.
    @Published private(set) var out = false
    @Published private(set) var pinned = false
    @Published var peeks: Bool { didSet { defaults.set(peeks, forKey: "peeks") } }
    @Published var denied = false

    let defaults: UserDefaults
    private var dismissed: Set<String>
    private var found: [String: Shot] = [:]
    private let launched = Date()
    private var watcher: FolderWatcher?
    private var pending: Timer?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        side = Side(rawValue: defaults.string(forKey: "side") ?? "") ?? .right
        peeks = defaults.object(forKey: "peeks") as? Bool ?? true
        dismissed = Set(defaults.stringArray(forKey: "dismissed") ?? [])
    }

    // MARK: Drawer

    func pullOut(pin: Bool = false) {
        pending?.invalidate()
        if !out { peeked = nil }
        withAnimation(Self.spring) { out = true; pinned = pinned || pin; if pin { peeked = nil } }
        rescan()
    }

    func tuck(animated: Bool = true) {
        pending?.invalidate()
        withAnimation(animated ? Self.spring : nil) { out = false; pinned = false }
        // Reset once it is out of sight.
        after(0.5) { [weak self] in if let self, !self.out { self.peeked = nil; self.selecting = false; self.selected = [] } }
    }

    func showAll() { withAnimation(Self.spring) { peeked = nil } }

    /// Hovering already slides it out, so a click means "stay"; a second click puts it away.
    func tabClicked() { pinned ? tuck() : pullOut(pin: true) }

    /// Slides out just the newest shot. Leaves the drawer alone if it is already open on everything.
    private func peek(_ shot: Shot) {
        guard peeks, !out || peeked != nil else { return }
        withAnimation(Self.spring) { peeked = shot; out = true }
        after(3.5) { [weak self] in self?.tuckIfIdle() }
    }

    private func pointerMoved() {
        pending?.invalidate()
        if pointerInside { if !out { after(0.15) { [weak self] in self?.pullOut() } } }
        else if out { after(0.45) { [weak self] in self?.tuckIfIdle() } }
    }

    private func tuckIfIdle() { if out && !pinned && !selecting && !pointerInside { tuck() } }

    /// Default run loop mode on purpose: waits while a menu is open.
    private func after(_ s: Double, _ run: @escaping @MainActor () -> Void) {
        pending?.invalidate()
        pending = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { _ in MainActor.assumeIsolated { run() } }
    }

    // MARK: Folder

    func watch(_ folder: URL) {
        watcher = FolderWatcher(folder: folder) { [weak self] in
            // Snapshot on main, scan on the watcher's own queue, apply back on main.
            let old = DispatchQueue.main.sync { MainActor.assumeIsolated { self?.found ?? [:] } }
            let result = ShotScanner.scan(folder, reusing: old)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(result) } }
        }
    }

    func rescan() { watcher?.poke() }

    func apply(_ result: [Shot]?) {
        denied = result == nil
        guard let result else { return }
        let fresh = result.filter { found[$0.id] == nil && $0.date > launched && !dismissed.contains($0.id) }
        found = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
        withAnimation(Self.spring) { rebuild() }
        if let newest = fresh.max(by: { $0.date < $1.date }) { peek(newest) }
    }

    private func rebuild() {
        shots = found.values.filter { !dismissed.contains($0.id) }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        let ids = Set(shots.map(\.id))
        selected.formIntersection(ids)
        if let p = peeked { peeked = found[p.id] }
    }

    // MARK: Tray

    func toggleSelected(_ ids: [String]) {
        withAnimation(.snappy(duration: 0.2)) {
            selecting = true
            if selected.isSuperset(of: ids) { selected.subtract(ids) } else { selected.formUnion(ids) }
        }
    }

    var selectedShots: [Shot] { shots.filter { selected.contains($0.id) } }

    /// Forget a shot without touching its file.
    func dismiss(_ ids: [String]) {
        dismissed.formUnion(ids)
        defaults.set(Array(dismissed), forKey: "dismissed")
        withAnimation(Self.spring) { rebuild() }
    }

    func trash(_ list: [Shot]) {
        for s in list { try? FileManager.default.trashItem(at: s.url, resultingItemURL: nil) }
        rescan()
    }

    func copy(_ list: [Shot], token: String) {
        guard !list.isEmpty, Clipboard.copy(list) else { return }
        withAnimation(.snappy(duration: 0.15)) { copied = token }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            withAnimation(.snappy(duration: 0.2)) { if self.copied == token { self.copied = nil } }
        }
    }
}

/// Runs `onChange` on its own queue now and whenever the folder's contents change.
final class FolderWatcher {
    private let queue: DispatchQueue
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?

    init(folder: URL, onChange: @escaping () -> Void) {
        self.onChange = onChange
        queue = DispatchQueue(label: "perch.watch.\(folder.lastPathComponent)", qos: .userInitiated)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            let me = Unmanaged<FolderWatcher>.fromOpaque(info!).takeUnretainedValue()
            me.onChange()
            // xattrs and large files can land just after the rename that woke us.
            me.queue.asyncAfter(deadline: .now() + 0.7) { [weak me] in me?.onChange() }
        }, &ctx, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream { FSEventStreamSetDispatchQueue(stream, queue); FSEventStreamStart(stream) }
        poke()
    }

    func poke() { queue.async { [weak self] in self?.onChange() } }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}

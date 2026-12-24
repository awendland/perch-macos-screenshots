import AppKit
import Carbon.HIToolbox
import os

enum CaptureKind { case area, screen }

/// Takes screenshots with macOS's own `screencapture`, so selection feels exactly like the native one.
@MainActor
final class Capture {
    private(set) var busy = false
    var willStart: () -> Void = {}
    var didFinish: () -> Void = {}

    static var folder: URL {
        let d = UserDefaults(suiteName: "com.apple.screencapture")
        let raw = d?.string(forKey: "location-screenshot") ?? d?.string(forKey: "location") ?? "~/Desktop"
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true).resolvingSymlinksInPath()
    }

    /// macOS shows its own prompt only once, so after that go straight to the settings page instead of doing nothing.
    private func askForAccess() {
        let asked = UserDefaults.standard.bool(forKey: "askedScreenAccess")
        UserDefaults.standard.set(true, forKey: "askedScreenAccess")
        CGRequestScreenCaptureAccess()
        if asked { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
    }

    func take(_ kind: CaptureKind) {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else { askForAccess(); return }
        busy = true
        willStart()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let base = "Screenshot \(f.string(from: Date()))"
        let count = kind == .screen ? NSScreen.screens.count : 1
        let dir = Self.folder
        let paths = (0..<count).map { dir.appendingPathComponent($0 == 0 ? "\(base).png" : "\(base) (\($0 + 1)).png").path }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = (kind == .area ? ["-i"] : []) + paths
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.busy = false; self?.didFinish() } }
        }
        // Give the window server a beat to take our own panel off screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            do { try p.run() } catch { self.busy = false; self.didFinish() }
        }
    }
}

/// ⌘⇧4 and ⌘⇧3, handed back while another screenshot app that wants them is running.
@MainActor
final class Hotkeys {
    static let log = Logger(subsystem: "com.alexwendland.perch", category: "hotkeys")
    static let rivals = ["com.awesomemacapps.capso", "com.bettershot.app", "pl.maketheweb.cleanshotx", "cc.ffitch.shottr"]
    var rivals = Hotkeys.rivals
    private var watcher: NSKeyValueObservation?
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    var onPress: (CaptureKind) -> Void = { _ in }
    var enabled = true { didSet { refresh() } }

    var rivalNames: [String] {
        NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && rivals.contains($0.bundleIdentifier ?? "") }.compactMap(\.localizedName)
    }

    private func install() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, info in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let me = Unmanaged<Hotkeys>.fromOpaque(info!).takeUnretainedValue()
            return MainActor.assumeIsolated {
                switch id.id {
                case 4: me.onPress(.area)
                case 3: me.onPress(.screen)
                case Hotkeys.escapeID where me.escapeRef != nil: me.onEscape()
                default: return OSStatus(eventNotHandledErr)
                }
                return noErr
            }
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    // MARK: Escape

    static let escapeID: UInt32 = 53
    private var escapeRef: EventHotKeyRef?
    var onEscape: () -> Void = {}
    /// The drawer never has keyboard focus, so Escape is borrowed system-wide, only while there is a drawer to close.
    var wantsEscape = false { didSet { refreshEscape() } }
    /// Escape cancels a capture in progress, so it must get through then.
    var capturing = false { didSet { refreshEscape() } }
    var escapeActive: Bool { escapeRef != nil }

    private func refreshEscape() {
        let want = wantsEscape && !capturing
        if want == escapeActive { return }
        if let r = escapeRef { UnregisterEventHotKey(r); escapeRef = nil; return }
        install()
        RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x50524348, id: Self.escapeID), GetApplicationEventTarget(), 0, &escapeRef)
    }

    func start() {
        install()
        // Not the launch/terminate notifications: macOS never sends those for menu bar apps, which these all are.
        watcher = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
        }
        refresh()
    }

    var active: Bool { !refs.isEmpty }

    func refresh() {
        let want = enabled && rivalNames.isEmpty
        if want == active { return }
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        guard want else { Self.log.notice("shortcuts off"); return }
        for (id, key) in [(UInt32(4), kVK_ANSI_4), (3, kVK_ANSI_3)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x50524348, id: id), GetApplicationEventTarget(), 0, &ref)
            if let ref { refs.append(ref) }
        }
        Self.log.notice("shortcuts on: \(self.refs.count, privacy: .public) of 2")
    }
}

import SwiftUI

struct Regions: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

extension View {
    /// Marks an area that should catch the mouse; everywhere else clicks fall through to the app below.
    func region(_ name: String) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: Regions.self, value: [name: g.frame(in: .named("perch"))]) })
    }
}

/// Offscreen rendering for the self-test. Always off in release builds.
enum Snapshot {
    #if DEBUG
    nonisolated(unsafe) static var on = false
    nonisolated(unsafe) static var hover = false
    #else
    static let on = false, hover = false
    #endif
}

extension View {
    /// onHover, plus a reset when the pointer leaves the panel's live areas: the panel stops
    /// receiving events at that moment, so the exit event itself can go missing.
    func trackHover(_ hover: Binding<Bool>, _ store: Store) -> some View {
        onHover { hover.wrappedValue = $0 }
            .onChange(of: store.pointerInside) { _, inside in if !inside { hover.wrappedValue = false } }
    }

    @ViewBuilder func glass(_ tint: Color? = nil, in shape: some Shape) -> some View {
        if Snapshot.on { background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.white.opacity(0.62)), in: shape) }
        else { glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape) }
    }
}

struct Scroller<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if Snapshot.on { Color.clear.overlay(alignment: .topLeading) { content.fixedSize(horizontal: false, vertical: true) }.clipped() }
        else { ScrollView(showsIndicators: false) { content } }
    }
}

enum Metrics {
    static let panelWidth: CGFloat = 380
    static let tabWidth: CGFloat = 16
    static let tabHeight: CGFloat = 64
    static let tabBottom: CGFloat = 28
    static let trayWidth: CGFloat = 308
    static let trayHeight: CGFloat = 430
}

struct Actions {
    var moveTab: (NSPoint) -> Void = { _ in }
    var dropTab: () -> Void = {}
    var regions: ([String: CGRect]) -> Void = { _ in }
    var mainMenu: () -> NSMenu = { NSMenu() }
    var shotMenu: (Shot) -> NSMenu = { _ in NSMenu() }
    var annotate: (Shot) -> Void = { _ in }
}

struct RootView: View {
    @ObservedObject var store: Store
    let actions: Actions
    @State private var width: CGFloat = 340

    var body: some View {
        let right = store.side == .right
        DrawerView(store: store, actions: actions)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .region("drawer")
            .accessibilityHidden(!store.out)
            .padding(right ? .leading : .trailing, Metrics.tabWidth)
            // One overlay that realigns, not two branches: the tab must survive a side change mid-drag.
            .overlay(alignment: right ? .bottomLeading : .bottomTrailing) { tab }
            .region("all")
            // Measured before the slide: geometry read through an animating offset can stick at its starting value.
            .coordinateSpace(.named("perch"))
        .offset(x: store.out ? 0 : (right ? width : -width))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .bottomTrailing : .bottomLeading)
        .onPreferenceChange(Regions.self) { r in MainActor.assumeIsolated { actions.regions(r) } }
    }

    private var tab: some View {
        TabHandle(store: store, actions: actions).region("tab").padding(.bottom, Metrics.tabBottom)
    }
}

/// Rounded on the side facing into the screen, square against the edge.
func edgeShape(_ side: Side, _ r: CGFloat) -> UnevenRoundedRectangle {
    side == .right ? .rect(topLeadingRadius: r, bottomLeadingRadius: r, style: .continuous)
                   : .rect(bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous)
}

// MARK: Drawer

struct DrawerView: View {
    @ObservedObject var store: Store
    let actions: Actions

    var body: some View {
        ZStack(alignment: .bottom) {
            if let shot = store.peeked { PeekView(shot: shot, store: store, actions: actions).transition(.opacity) }
            else { TrayView(store: store, actions: actions).transition(.opacity) }
        }
        .frame(minHeight: Metrics.tabBottom * 2 + Metrics.tabHeight)
        .clipShape(edgeShape(store.side, 20))
        .glass(in: edgeShape(store.side, 20))
    }
}

/// The newest screenshot, for the few seconds after it lands.
struct PeekView: View {
    let shot: Shot
    @ObservedObject var store: Store
    let actions: Actions
    @State private var hover = false

    var body: some View {
        let k = min(244 / max(shot.size.width, 1), 230 / max(shot.size.height, 1))
        ZStack {
            Thumb(shot: shot, radius: 12).shadow(color: .black.opacity(0.28), radius: 6, y: 3)
            DragSurface(shots: { [shot] }, onClick: { n, _ in if n == 2 { actions.annotate(shot) } }, menu: { actions.shotMenu(shot) })
            if hover || Snapshot.hover {
                CopyPill(done: store.copied == shot.id) { store.copy([shot], token: shot.id) }
                VStack {
                    HStack {
                        RoundButton(symbol: "xmark", label: "Put away") { store.tuck() }
                        Spacer()
                        RoundButton(symbol: "pencil.tip", label: "Annotate") { actions.annotate(shot) }
                    }
                    Spacer()
                }.padding(7)
            }
        }
        .frame(width: max(shot.size.width * k, 104), height: max(shot.size.height * k, 96))
        .contentShape(.rect)
        .trackHover($hover, store)
        .animation(.easeOut(duration: 0.12), value: hover)
        .id(shot.id)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottomTrailing) {
            Button(action: store.showAll) {
                HStack(spacing: 3) { Text("All"); Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)) }
                    .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8).frame(height: 22).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("All screenshots").offset(y: 28)
        }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 36)
        .frame(width: 268)
    }
}

/// All that shows at rest.
struct TabHandle: View {
    @ObservedObject var store: Store
    let actions: Actions

    var body: some View {
        let right = store.side == .right
        Image(systemName: right != store.out ? "chevron.compact.left" : "chevron.compact.right").font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white.opacity(0.95))
        .frame(width: Metrics.tabWidth, height: Metrics.tabHeight)
        .glass(.black.opacity(store.pointerInside ? 0.6 : 0.4), in: edgeShape(store.side, 8))
        .overlay(TabSurface(onClick: store.tabClicked, onMove: actions.moveTab, onDrop: actions.dropTab, menu: actions.mainMenu))
        .help(store.pinned ? "Click to put away" : "Click to keep open. Drag across the screen to change sides.")
        .accessibilityElement().accessibilityLabel(store.out ? "Put Perch away" : "Pull out Perch").accessibilityAddTraits(.isButton)
        .accessibilityAction { store.tabClicked() }
    }
}

// MARK: Pieces

struct Thumb: View {
    let shot: Shot
    var radius: CGFloat = 9
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .overlay(alignment: .top) {
                if let img = image ?? Thumbnails.cached(shot) {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFill()
                } else { Rectangle().fill(.quaternary) }
            }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
            .task(id: shot) { image = await Thumbnails.load(shot) }
    }
}

struct RoundButton: View {
    let symbol: String
    var size: CGFloat = 20
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.black)
                .frame(width: size, height: size).background(.white, in: .circle)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .contentShape(.circle)
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

struct CopyPill: View {
    let done: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                HStack(spacing: 5) {
                    Image(systemName: "square.on.square").font(.system(size: 11, weight: .semibold))
                    Text("Copy").font(.system(size: 12, weight: .semibold)).fixedSize()
                }.opacity(done ? 0 : 1)
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).opacity(done ? 1 : 0)
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 11).frame(height: 25)
            .background(.white, in: .capsule)
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain).accessibilityLabel("Copy")
    }
}

// MARK: Tray

struct Tile: View {
    let shot: Shot
    @ObservedObject var store: Store
    let actions: Actions
    let height: CGFloat
    let onRemove: () -> Void
    @State private var hover = false

    var body: some View {
        let isSelected = store.selected.contains(shot.id)
        ZStack {
            Thumb(shot: shot)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.accentColor, lineWidth: isSelected ? 2.5 : 0))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            DragSurface(
                shots: { isSelected ? store.selectedShots : [shot] },
                onClick: { n, mods in
                    if store.selecting || mods.contains(.command) { store.toggleSelected([shot.id]) }
                    else if n == 2 { actions.annotate(shot) }
                },
                menu: { actions.shotMenu(shot) })
            if hover && !store.selecting {
                CopyPill(done: store.copied == shot.id) { store.copy([shot], token: shot.id) }
            }
            VStack {
                HStack {
                    if hover && !store.selecting { RoundButton(symbol: "xmark", size: 18, label: "Remove from Perch", action: onRemove) }
                    Spacer()
                    if store.selecting || hover { selectMark(isSelected) }
                }
                Spacer()
                if hover && !store.selecting {
                    HStack { Spacer(); RoundButton(symbol: "pencil.tip", size: 18, label: "Annotate") { actions.annotate(shot) } }
                }
            }.padding(5)
        }
        .frame(height: height)
        .contentShape(.rect)
        .trackHover($hover, store)
        .animation(.easeOut(duration: 0.12), value: hover)
        .accessibilityElement(children: .contain).accessibilityLabel(shot.url.lastPathComponent)
    }

    private func selectMark(_ on: Bool) -> some View {
        Button { store.toggleSelected([shot.id]) } label: {
            Image(systemName: on ? "checkmark" : "circle").font(.system(size: 9, weight: .heavy)).foregroundStyle(on ? .white : .clear)
                .frame(width: 18, height: 18)
                .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.black.opacity(0.25)), in: .circle)
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5)).contentShape(.circle)
        }.buttonStyle(.plain).accessibilityLabel(on ? "Deselect" : "Select")
    }
}

struct TrayView: View {
    @ObservedObject var store: Store
    let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            if store.shots.isEmpty { empty } else { list }
            if store.selecting { footer.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .frame(width: Metrics.trayWidth, height: Metrics.trayHeight)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Screenshots").font(.system(size: 13, weight: .semibold)).padding(.leading, 2)
            Spacer()
            Button {
                withAnimation(.snappy(duration: 0.2)) { store.selecting.toggle(); store.selected = [] }
            } label: {
                Text(store.selecting ? "Done" : "Select").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(store.selecting ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                    .padding(6).contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }

    private var list: some View {
        Scroller {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                ForEach(ShotGroup.make(store.shots)) { group in
                    Section {
                        ForEach(group.shots) { s in
                            Tile(shot: s, store: store, actions: actions, height: 84, onRemove: { store.dismiss([s.id]) })
                        }
                    } header: {
                        Text(group.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.leading, 2).padding(.top, 4).padding(.bottom, -4)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
    }

    private var footer: some View {
        HStack {
            Text("\(store.selected.count) selected").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            Spacer()
            Button { store.copy(store.selectedShots, token: "selection") } label: {
                Label(store.copied == "selection" ? "Copied" : "Copy", systemImage: store.copied == "selection" ? "checkmark" : "square.on.square")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 26).background(Color.accentColor, in: .capsule).contentShape(.capsule)
            }.buttonStyle(.plain).disabled(store.selected.isEmpty).opacity(store.selected.isEmpty ? 0.45 : 1)
        }
        .padding(.horizontal, 14).frame(height: 46)
        .background(alignment: .top) { Divider() }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: !store.denied ? "photo.on.rectangle.angled" : "lock").font(.system(size: 22)).foregroundStyle(.secondary)
            if !store.denied {
                Text("No screenshots yet").font(.system(size: 13, weight: .semibold))
                Text("Take one and it lands here.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Text("Perch can’t read your screenshots folder").font(.system(size: 13, weight: .semibold))
                Button("Open Files & Folders settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                }.font(.system(size: 12))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

import SwiftUI
import UIKit

// MARK: - Dock Hold Menu

/// One row in a dock tab's hold menu.
struct DockHoldEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    var isCurrent = false
    var hasNews = false
    /// A second, smaller line under the title (the account switcher's npub).
    var subtitle: String?
    /// Set for an account row: its picture replaces the symbol.
    var avatarHex: String?
    var avatarURL: URL?
    /// A thin line under this row, as drawn: it ends a group (the account
    /// menu's settings rows, above the accounts).
    var dividerBelow = false
}

/// Press a dock tab and hold it briefly, or slide a little from it, and the
/// menu opens; slide onto a row and let go: that row is picked. Let go
/// anywhere else and the menu closes with nothing picked. A plain tap is
/// still the tab's own tap.
///
/// The finger never leaves the tab's own drag gesture, so the menu does not
/// take touches while dragging: the tab hit-tests the finger against the
/// rows' global frames itself.
///
/// The numbers live here so Android can match them.
@MainActor
final class DockHoldMenu: ObservableObject {
    static let shared = DockHoldMenu()

    /// The menu opens on whichever comes first: this hold, in seconds...
    static let holdDelay: Double = 0.12
    /// ...or this slide from where the finger went down, in points (dp on
    /// Android), while still pressed.
    static let slideOpen: CGFloat = 6
    /// A hold this short that never left the tab and never reached a row lets
    /// go as a plain tap, so a slow tap still taps even though the menu
    /// opened under it. Seconds from touch-down.
    static let tapGrace: Double = 0.3
    /// Extra width either side of a row that still counts as on it.
    static let rowSideSlop: CGFloat = 28

    @Published private(set) var isOpen = false
    /// The row under the finger. Not published here: it lives in
    /// `DockHoldHover`, which only the menu's rows watch.
    var hovered: String? {
        get { DockHoldHover.shared.id }
        set { if DockHoldHover.shared.id != newValue { DockHoldHover.shared.id = newValue } }
    }
    /// The tab's frame, global coordinates; the menu rises from it.
    @Published private(set) var anchor: CGRect = .zero
    /// Rows in menu order. The overlay draws them bottom-up, so the first one
    /// sits right above the finger.
    @Published private(set) var entries: [DockHoldEntry] = []
    /// Centered on screen and growing up from the middle (the account
    /// picker, Logen 2026-11-01); otherwise on its tab's side of the screen.
    @Published private(set) var centered = false
    /// Beside its tab, toward the middle of the screen, instead of above it:
    /// the tab is on a side rail (the iPhone Duo's), with no room above.
    @Published private(set) var beside = false
    /// Set for a thumb-centered menu (Messages, WoT; Logen 2026-12-06): the
    /// finger's x, global coordinates, when the menu opened. The menu's
    /// middle sits there, kept on screen (`DockMenuPlacement`).
    @Published private(set) var thumbX: CGFloat?
    /// The menu opened or closed while its last move still ran.
    private(set) var turnedMidMove = false
    private var turns = TurnClock()
    /// About how long a move takes to rest, the Post fan's stagger included.
    private static let moveLength = 0.65
    /// Each row's frame, global coordinates.
    var rowFrames: [String: CGRect] = [:]
    private var onPick: ((String) -> Void)?

    /// Extra width either side of a row that counts as on it, for this
    /// menu. The Post fan's items sit close side by side: none.
    var sideSlop: CGFloat = DockHoldMenu.rowSideSlop

    /// Set for a menu picked by the slide's direction instead of the
    /// finger's spot (the Post fan, Logen 2026-12-08): given the slide from
    /// where the finger went down, the row it points at, or nil.
    var directionalPick: ((CGVector) -> String?)?

    /// The row a finger at `point`, which went down at `start`, picks: by
    /// direction when the menu picks that way, otherwise the row under it.
    func entry(at point: CGPoint, from start: CGPoint) -> String? {
        if let directionalPick {
            return directionalPick(CGVector(dx: point.x - start.x, dy: point.y - start.y))
        }
        return entry(at: point)
    }

    /// The row under `point`; where two frames overlap, the one whose middle
    /// is nearer (the fan's tight arc), so the pick never rides on
    /// dictionary order.
    func entry(at point: CGPoint) -> String? {
        rowFrames
            .filter { $0.value.insetBy(dx: -sideSlop, dy: -1).contains(point) }
            .min { hypot($0.value.midX - point.x, $0.value.midY - point.y)
                < hypot($1.value.midX - point.x, $1.value.midY - point.y) }?
            .key
    }

    func open(from anchor: CGRect, entries: [DockHoldEntry], centered: Bool = false, beside: Bool = false,
              thumbX: CGFloat? = nil, onPick: @escaping (String) -> Void) {
        self.anchor = anchor
        self.centered = centered
        self.beside = beside
        self.thumbX = thumbX
        self.entries = entries
        self.onPick = onPick
        // Rows caught on their way out come back where they were and don't
        // report their frames again, so what is known of them is kept.
        let ids = Set(entries.map(\.id))
        rowFrames = rowFrames.filter { ids.contains($0.key) }
        hovered = nil
        // A tutorial card draws over everything, this menu too; it waits
        // until the menu closes (the WoT card sat on the menu's rows).
        TutorialCenter.shared.setCovered(Self.tutorialCoverKey, true)
        move(open: true)
    }

    func pick(_ id: String) {
        let action = onPick
        close()
        action?(id)
    }

    func close() {
        move(open: false)
        hovered = nil
        onPick = nil
        TutorialCenter.shared.setCovered(Self.tutorialCoverKey, false)
    }

    private func move(open: Bool) {
        guard open != isOpen else { return }
        turnedMidMove = turns.starts(at: CACurrentMediaTime(), length: Self.moveLength)
        withAnimation(MenuMotion.menu(open: open)) { isOpen = open }
    }

    private static let tutorialCoverKey = "dockHoldMenu"

}

// MARK: - Hold Button

/// A dock tab with a hold menu. `entries` is read when the hold lands, so it
/// shows the state of that moment.
struct DockHoldButton<Label: View>: View {
    let onTap: () -> Void
    let entries: () -> [DockHoldEntry]
    let onPick: (String) -> Void
    /// Draw the menu centered on screen instead of on the tab's side.
    var centered = false
    /// Open beside the tab, not above it (a tab on the Duo's side rail).
    var beside = false
    /// Center the menu on the finger's x when it opens, kept on screen,
    /// instead of lining it up with the tab's side.
    var thumbCentered = false
    /// A plain tap opens the menu and leaves it open for a tap on a row,
    /// instead of running `onTap` (the Duo rail's account picture).
    var tapOpensMenu = false
    /// Adds Edit dock as the menu's top row (the dock's own buttons; a side
    /// rail has its own Edit).
    var editsDock = false
    /// Set for a list that can outgrow the screen (Messages with many
    /// groups): given how many rows fit, the rows to show. Used instead of
    /// `entries` when set.
    var entriesFitting: ((Int) -> [DockHoldEntry])?
    /// The menu this button drives: the dock's shared list, or another
    /// instance with its own overlay (the Post button's fan, `PostFanButton`).
    /// Not observed (DOCK-P1): every dock button redrew on each of the
    /// menu's publishes (anchor, entries, centered, beside, isOpen) on every
    /// hold. A button only draws "open here", mirrored below.
    var menu: DockHoldMenu = .shared
    /// The buzz when the menu opens (the Post fan's is a gentler tick).
    var openHapticStyle: UIImpactFeedbackGenerator.FeedbackStyle = .medium
    @ViewBuilder let label: () -> Label

    @State private var frame: CGRect = .zero
    @State private var pressing = false
    @State private var moved = false
    @State private var openedHere = false
    @State private var downAt = Date()
    /// Where the finger is, global coordinates: the hold timer opens the
    /// menu without a drag value in hand.
    @State private var fingerX: CGFloat = 0
    @State private var visitedRow = false
    @State private var holdTask: Task<Void, Never>?
    @State private var openHaptic: UIImpactFeedbackGenerator?
    @State private var tickHaptic: UISelectionFeedbackGenerator?
    /// `menu.isOpen` on the button this hold opened it from; false on the
    /// others, so they never redraw for a hold (DockHoldFollow).
    @State private var menuOpen = false
    /// True while the drag runs. SwiftUI resets it when the system cancels
    /// the drag (no `onEnded`), so a cancelled hold still shuts the menu
    /// instead of leaving it open and the screen dimmed.
    @GestureState private var dragLive = false

    var body: some View {
        label()
            .contentShape(Rectangle())
            .scaleEffect(size)
            .animation(MenuMotion.press(), value: size)
            .onReceive(menu.$isOpen.removeDuplicates()) { open in
                let follow = DockHoldFollow.mirror(open: open, openedHere: openedHere)
                if follow != menuOpen { menuOpen = follow }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($dragLive) { _, live, _ in live = true }
                    .onChanged(changed)
                    .onEnded(ended)
            )
            .onChange(of: dragLive) { _, live in
                // On a normal end `ended` clears `pressing`; SwiftUI does not
                // promise which of the two lands first, so look a beat later.
                guard !live else { return }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    if !dragLive, pressing { cancelled() }
                }
            }
    }

    private var size: CGFloat {
        Motion.scale(openedHere && menuOpen ? 1.08 : (pressing ? 0.94 : 1))
    }

    private func changed(_ value: DragGesture.Value) {
        if !pressing {
            pressing = true
            moved = false
            openedHere = false
            visitedRow = false
            downAt = Date()
            // Warm the Taptic Engine now, so the open buzz lands on the frame
            // the menu appears instead of a beat later.
            let open = UIImpactFeedbackGenerator(style: openHapticStyle)
            open.prepare()
            openHaptic = open
            let tick = UISelectionFeedbackGenerator()
            tick.prepare()
            tickHaptic = tick
            fingerX = value.location.x
            holdTask?.cancel()
            holdTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(DockHoldMenu.holdDelay * 1_000_000_000))
                guard !Task.isCancelled, pressing, !openedHere else { return }
                openMenu()
            }
        }
        if !openedHere { fingerX = value.location.x }
        if hypot(value.translation.width, value.translation.height) > DockHoldMenu.slideOpen { moved = true }
        // A slight slide opens it at once, without waiting for the hold.
        if moved, !openedHere {
            holdTask?.cancel()
            openMenu()
        }
        guard openedHere, menu.isOpen else { return }
        let id = menu.entry(at: value.location, from: value.startLocation)
        if id != menu.hovered {
            menu.hovered = id
            if id != nil {
                visitedRow = true
                tickHaptic?.selectionChanged()
                tickHaptic?.prepare()
            }
        }
    }

    private func openMenu() {
        openedHere = true
        openHaptic?.impactOccurred()
        tickHaptic?.prepare()
        var rows = entriesFitting.map { $0(rowsThatFit()) } ?? entries()
        if editsDock { rows.append(.editDock(alone: rows.isEmpty)) }
        menu.open(from: frame, entries: rows, centered: centered, beside: beside,
                  thumbX: thumbCentered ? fingerX : nil) { id in
            if id == DockHoldEntry.editDockID { DockLayoutStore.shared.isEditing = true } else { onPick(id) }
        }
    }

    /// Rows that fit between this tab and the top of the window's safe area
    /// (above the tab), or the window's safe height (beside a rail tab).
    private func rowsThatFit() -> Int {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let insets = window?.safeAreaInsets ?? .zero
        let room = beside
            ? (window?.bounds.height ?? frame.minY) - insets.top - insets.bottom
            : frame.minY - insets.top
        return DockMenuRoom.rows(room: Double(room) - (editsDock ? DockMenuRoom.rowHeight : 0))
    }

    /// The system took the drag away (a sheet, a call, a scroll view): shut
    /// the menu with nothing picked.
    private func cancelled() {
        holdTask?.cancel()
        holdTask = nil
        if openedHere, menu.isOpen { menu.close() }
        pressing = false
        openedHere = false
        openHaptic = nil
        tickHaptic = nil
    }

    private func ended(_ value: DragGesture.Value) {
        holdTask?.cancel()
        holdTask = nil
        defer {
            pressing = false
            openedHere = false
            openHaptic = nil
            tickHaptic = nil
        }
        if openedHere {
            guard menu.isOpen else { return }
            if let id = menu.entry(at: value.location, from: value.startLocation) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                menu.pick(id)
            } else {
                let tapped = !moved && !visitedRow && frame.contains(value.location)
                    && Date().timeIntervalSince(downAt) < DockHoldMenu.tapGrace
                // A tap that opens the menu leaves it up for a tap on a row.
                if tapped && tapOpensMenu { return }
                menu.close()
                if tapped { onTap() }
            }
            return
        }
        if !moved && frame.contains(value.location) {
            if tapOpensMenu {
                fingerX = value.location.x
                openMenu()
            } else { onTap() }
        }
    }
}

// MARK: - Overlay

/// The open menu, drawn over the whole screen so it can rise above the bar.
/// It lines up with the side of the screen its tab is on, or sits centered
/// and grows up from the middle when the menu asks for it.
struct DockHoldMenuOverlay: View {
    @ObservedObject private var menu = DockHoldMenu.shared
    /// The list's size, for placing it beside a rail tab.
    @State private var listSize: CGSize = .zero

    var body: some View {
        if menu.beside { besideRail } else if let x = menu.thumbX { underThumb(x) } else { aboveDock }
    }

    /// Beside a side-rail tab, toward the middle of the screen, its middle
    /// level with the tab and kept on screen, growing out of the tab's side.
    private var besideRail: some View {
        GeometryReader { geo in
            let space = geo.frame(in: .global)
            let onRight = menu.anchor.midX > space.midX
            let gap: CGFloat = 8
            let x = onRight
                ? menu.anchor.minX - space.minX - gap - listSize.width / 2
                : menu.anchor.maxX - space.minX + gap + listSize.width / 2
            let halfHeight = listSize.height / 2
            let y = min(max(menu.anchor.midY - space.minY, halfHeight + 12),
                        max(halfHeight + 12, geo.size.height - halfHeight - 12))
            ZStack(alignment: .topLeading) {
                if menu.isOpen {
                    Color.shade.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { menu.close() }
                        .transition(.opacity)

                    list
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { listSize = $0 }
                        .position(x: x, y: y)
                        // Hidden until measured, so it never flashes in the corner.
                        .opacity(listSize == .zero ? 0 : 1)
                        .transition(
                            ShellMotion.grow(from: 0.6, anchor: onRight ? .trailing : .leading)
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(menu.isOpen)
    }

    /// Above the dock, its middle on the finger's x and kept clear of both
    /// screen edges, growing up from the bottom middle.
    private func underThumb(_ fingerX: CGFloat) -> some View {
        GeometryReader { geo in
            let space = geo.frame(in: .global)
            let mid = DockMenuPlacement.centerX(fingerX: Double(fingerX), menuWidth: Double(listSize.width),
                                                screenMinX: Double(space.minX), screenMaxX: Double(space.maxX))
            let leading = CGFloat(mid) - space.minX - listSize.width / 2
            ZStack(alignment: .bottomLeading) {
                if menu.isOpen {
                    Color.shade.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { menu.close() }
                        .transition(.opacity)

                    list
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { listSize = $0 }
                        .offset(x: leading)
                        .padding(.bottom, max(12, space.maxY - menu.anchor.minY + 10))
                        // Hidden until measured, so it never flashes at the edge.
                        .opacity(listSize == .zero ? 0 : 1)
                        .transition(
                            ShellMotion.grow(from: 0.6, anchor: .bottom)
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(menu.isOpen)
    }

    private var aboveDock: some View {
        GeometryReader { geo in
            let space = geo.frame(in: .global)
            let trailing = menu.anchor.midX > space.midX
            let alignment: Alignment = menu.centered ? .bottom : (trailing ? .bottomTrailing : .bottomLeading)
            let grow: UnitPoint = menu.centered ? .bottom : (trailing ? .bottomTrailing : .bottomLeading)
            ZStack(alignment: alignment) {
                if menu.isOpen {
                    Color.shade.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { menu.close() }
                        .transition(.opacity)

                    list
                        .padding(.leading, menu.centered || trailing ? 12 : max(12, menu.anchor.minX - space.minX))
                        .padding(.trailing, !menu.centered && trailing ? max(12, space.maxX - menu.anchor.maxX) : 12)
                        .padding(.bottom, max(12, space.maxY - menu.anchor.minY + 10))
                        .transition(
                            ShellMotion.grow(from: 0.6, anchor: grow)
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: alignment)
        }
        .ignoresSafeArea()
        .allowsHitTesting(menu.isOpen)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 2) {
            DockHoldMenuRows(entries: menu.entries)
        }
        .padding(6)
        .fixedSize()
        .applyGlassRect(cornerRadius: 22)
        .shadow(color: Color.shade.opacity(0.35), radius: 18, y: 6)
    }
}

import SwiftUI

/// The messages of a private chat or a group, a page at a time
/// (`ChatPageWindow`): opens at the newest one, or at `openAt`; draws older
/// ones as you scroll up, asking `onOlder` when this device has no more;
/// follows new ones at the end, and says "New messages" when you are reading
/// higher up. Android and web follow the same rules.
struct ChatMessageList<Item: Identifiable, Row: View>: View where Item.ID == String {
    /// All of them, oldest first.
    let items: [Item]
    var newestIsFromMe = false
    /// Ours not sent yet: a new one brings you down even when a message with
    /// a later clock is below it.
    var sending: Set<String> = []
    /// What there may be above the oldest of `items`.
    let older: ChatOlder
    /// The message to open at, from a search result; nil for the newest.
    var openAt: String?
    var spacing: CGFloat = 10
    var padding = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
    /// A chat shorter than the screen sits on the message box.
    var shortSitsLow = false
    let onOlder: () -> Void
    /// Draws one message; its second argument scrolls to another one.
    @ViewBuilder let row: (Item, @escaping (String) -> Void) -> Row

    @State private var pages = ChatPageWindow()
    @State private var tracker = ChatScrollTracker()
    @State private var hasNewBelow = false
    /// Waits for its page to be drawn.
    @State private var jumpingTo: String?
    @State private var isOpen = false
    /// Counts the pages put in place: each may still leave you near the top.
    @State private var placed = 0

    private static var space: String { "chatScroll" }
    /// This close to the oldest one drawn, the next page comes.
    private static var nearTop: Int { 8 }

    private var drawn: ArraySlice<Item> { items[pages.start(in: items)...] }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                list(height: geometry.size.height, proxy: proxy)
            }
        }
    }

    private func list(height: CGFloat, proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: spacing) {
                ChatOlderRow(older: older, isEmpty: items.isEmpty, onRetry: onOlder)
                ForEach(drawn) { item in
                    row(item) { jump(to: $0, proxy: proxy) }
                        .frame(maxWidth: .infinity)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frame in
                            tracker.row(item.id, frame)
                        }
                        .onAppear {
                            tracker.rowCame(item.id)
                            if isNearTop(item.id) { reachedTop() }
                        }
                        .onDisappear { tracker.rowLeft(item.id) }
                        .id(item.id)
                }
                // The space below the newest message is part of it, or scrolling
                // here would stop short of the end. Its id goes last: under
                // another modifier the list can't find it while it isn't drawn,
                // and that is what left a chat behind after a quick burst.
                Color.clear.frame(height: padding.bottom)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxY } action: {
                        tracker.marker($0, height: height)
                    }
                    .onDisappear { tracker.markerLeft(height: height) }
                    .id("bottom")
            }
            .padding(EdgeInsets(top: padding.top, leading: padding.leading, bottom: 0, trailing: padding.trailing))
            // A short chat fills the screen itself. Shorter than the screen,
            // `scrollTo` the end after a resize (an iPad turned on its side)
            // pushed all but its first message below the message box.
            .frame(minHeight: shortSitsLow ? height : nil, alignment: .bottom)
        }
        .coordinateSpace(name: Self.space)
        .modifier(OnFingerScroll { tracker.finger($0) })
        .modifier(ChatOpensLow(shortSitsLow: shortSitsLow))
        // Dragging the chat puts the keyboard away.
        .scrollDismissesKeyboard(.interactively)
        // The newest message stays above the keyboard.
        .modifier(DMEndHoldModifier(height: height, tracker: tracker.keyboard) { proxy.scrollTo("bottom", anchor: .bottom) })
        .overlay(alignment: .bottom) {
            if hasNewBelow { NewMessagesButton { goDown() }.padding(.bottom, 10) }
        }
        .onAppear { open(proxy) }
        .onChange(of: isOpen) { _, _ in checkTop() }
        .onChange(of: placed) { _, _ in checkTop() }
        .onChange(of: items.count) { _, _ in changed(proxy, height: height) }
        .onChange(of: items.last?.id) { _, _ in changed(proxy, height: height) }
        .onChange(of: pages) { _, _ in
            if let id = jumpingTo { land(on: id, proxy: proxy) } else { hold(proxy, height: height) }
        }
        .onChange(of: older) { _, _ in checkTop() }
    }

    // MARK: - Opening and jumping

    private func open(_ proxy: ScrollViewProxy) {
        // Back from a sheet or a pushed page: it stays where it was.
        guard !tracker.isOpen else { return }
        tracker.toEnd = { animated in
            withAnimation(animated ? Motion.scrollJump : nil) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        tracker.cameToEnd = { if hasNewBelow { hasNewBelow = false } }
        tracker.opened = { isOpen = true }
        remember()
        if let openAt, items.contains(where: { $0.id == openAt }) {
            jump(to: openAt, proxy: proxy)
        } else {
            tracker.headDown(animated: false)
        }
    }

    private func jump(to id: String, proxy: ScrollViewProxy) {
        let before = pages
        var next = pages
        guard next.reach(id, in: items) else { return }
        tracker.jumps()
        guard next != before else {
            withAnimation(tracker.isOpen ? Motion.scrollJump : nil) { proxy.scrollTo(id, anchor: .center) }
            return
        }
        jumpingTo = id
        pages = next
        place()
    }

    /// Its page was just drawn. Once more when the messages around it are measured.
    private func land(on id: String, proxy: ScrollViewProxy) {
        jumpingTo = nil
        tracker.drawn = drawn.map(\.id)
        proxy.scrollTo(id, anchor: .center)
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
    }

    private func goDown() {
        hasNewBelow = false
        tracker.headDown()
    }

    // MARK: - New messages

    private func changed(_ proxy: ScrollViewProxy, height: CGFloat) {
        let newest = items.last?.id
        let isNew = newest != tracker.newestID
        // The newest one deleted: what is newest now isn't new.
        let wasDeleted = tracker.newestID.map { id in !items.contains { $0.id == id } } ?? false
        let follows = DMThreadFollow.shouldFollow(wasNearBottom: tracker.isAtEnd, previousNewestID: tracker.newestID,
                                                  newestID: newest, newestIsFromMe: newestIsFromMe && !wasDeleted)
            || !sending.isSubset(of: tracker.sending)
        guard isNew || items.count != tracker.count || sending != tracker.sending else { return }
        let before = pages
        pages.settle(items, atEnd: follows)
        if follows {
            remember()
            tracker.headDown()
        } else {
            if isNew, !wasDeleted { hasNewBelow = true }
            // A change of page holds it too, once it is drawn.
            if pages == before { hold(proxy, height: height) }
        }
        // A page from the relays: draw it if you are waiting at the top.
        checkTop()
    }

    private func remember() {
        tracker.newestID = items.last?.id
        tracker.count = items.count
        tracker.sending = sending
        tracker.drawn = drawn.map(\.id)
    }

    // MARK: - Older messages

    /// Keeps the message being read in its place when some were drawn above it.
    private func hold(_ proxy: ScrollViewProxy, height: CGFloat) {
        let old = tracker.drawn
        remember()
        guard tracker.isOpen, !tracker.isAtEnd,
              let id = ChatHoldPlace.anchor(tracker.rows, height: height, among: Set(tracker.drawn)),
              let frame = tracker.rows[id],
              old.firstIndex(of: id) != tracker.drawn.firstIndex(of: id) else { return }
        proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: ChatHoldPlace.fraction(frame, height: height)))
    }

    /// The new page shows at the old place for a moment before `hold` moves
    /// it: its top on screen then is not the reader at the top.
    private func place() {
        tracker.isPlacing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            tracker.isPlacing = false
            placed += 1
        }
    }

    private func isNearTop(_ id: String) -> Bool { drawn.prefix(Self.nearTop).contains { $0.id == id } }

    private func checkTop() {
        DispatchQueue.main.async {
            if items.isEmpty || drawn.prefix(Self.nearTop).contains(where: { tracker.rows[$0.id] != nil }) { reachedTop() }
        }
    }

    private func reachedTop() {
        guard tracker.isOpen, jumpingTo == nil, !tracker.isPlacing else { return }
        if pages.older(in: items) { return place() }
        if older == .ask { onOlder() }
    }
}

/// Above the oldest message: still loading, or a relay hasn't given everything.
private struct ChatOlderRow: View {
    let older: ChatOlder
    let isEmpty: Bool
    let onRetry: () -> Void
    /// Its room stays once it had something to say, or the chat would move.
    @State private var hadRoom = false

    var body: some View {
        Group {
            switch older {
            case .loading where !isEmpty:
                ProgressView().controlSize(.small).accessibilityLabel("Loading older messages")
            case .retry:
                Button(action: onRetry) {
                    Text("Older messages may be missing. ").foregroundColor(.secondary)
                        + Text("Ask again").foregroundColor(.accentText).fontWeight(.semibold)
                }
                .font(.appSystem(size: 13))
                .buttonStyle(.plain)
                .accessibilityHint("Looks for older messages again")
            default:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: hadRoom || needsRoom ? 28 : 0)
        .onChange(of: needsRoom, initial: true) { _, needs in if needs { hadRoom = true } }
    }

    private var needsRoom: Bool { older == .retry || older != .nothing && !isEmpty }
}

/// Reading older messages, and a new one came.
private struct NewMessagesButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text("New messages")
                Image(systemName: "arrow.down")
            }
            .font(.appSystem(size: 13, weight: .semibold))
            .foregroundColor(.accentText)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.borderStrong, lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Goes to the newest message")
    }
}

/// The first frame is the newest message, not the top of the page.
private struct ChatOpensLow: ViewModifier {
    let shortSitsLow: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(shortSitsLow ? .bottom : .top, for: .alignment)
        } else if shortSitsLow {
            content.defaultScrollAnchor(.bottom)
        } else {
            content
        }
    }
}

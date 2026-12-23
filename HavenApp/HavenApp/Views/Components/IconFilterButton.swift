import SwiftUI

/// How wide an `IconFilterButton`'s tap target is. A bar that can't fit
/// its row at the usual 36 pt narrows it, so no icon has to go.
private struct FilterButtonWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 36 }
extension EnvironmentValues {
    var filterButtonWidth: CGFloat {
        get { self[FilterButtonWidthKey.self] }
        set { self[FilterButtonWidthKey.self] = newValue }
    }
}

struct IconFilterButton: View {
    /// The drawn height: the bar keeps its look (Tidy, V-A14 follow-up).
    static let minHeight: CGFloat = 36
    /// iOS: Apple's 44 pt minimum tap height. The tap area reaches past the
    /// drawn 36 pt by `tapSlop` above and below without moving the layout.
    /// The Mac's pointer needs none.
    #if os(iOS)
    static let tapHeight: CGFloat = 44
    #else
    static let tapHeight: CGFloat = 36
    #endif
    static var tapSlop: CGFloat { (tapHeight - minHeight) / 2 }
    @Environment(\.filterButtonWidth) private var width
    let icon: String
    let tooltip: String
    let isSelected: Bool
    let color: Color
    /// Shown beside the icon while selected, so a row of bare icons still
    /// says which filter is on.
    var label: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if icon == "GIF" {
                    Text("GIF")
                        .font(.appSystem(size: 9, weight: .black, design: .rounded))
                        .foregroundColor(isSelected ? color : .secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isSelected ? color : Color.secondary, lineWidth: 1.5)
                        )
                } else if isSelected, let label {
                    HStack(spacing: 5) {
                        Image(systemName: icon)
                            .font(.appSystem(size: 15, weight: .semibold))
                        Text(label)
                            .font(.appSystem(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundColor(color)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Capsule().fill(color.opacity(0.16)))
                } else {
                    Image(systemName: icon)
                        .font(.appSystem(size: 15, weight: .semibold))
                        .foregroundColor(isSelected ? color : .secondary)
                }
            }
            .frame(minWidth: width, minHeight: IconFilterButton.minHeight)
            // Grow the tap area, then take the padding back off the layout.
            .padding(.vertical, IconFilterButton.tapSlop)
            .contentShape(Rectangle())
            .padding(.vertical, -IconFilterButton.tapSlop)
            // Selected, it widens to show its name.
            .animation(Motion.moving(Motion.toggle), value: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tooltip)
        #if os(macOS)
        // Icon-only on the Mac too, where hovering is how you find out what
        // an icon does.
        .help(tooltip)
        #endif
    }
}

/// The Global feed's language picker. Pick any number of languages; none
/// picked shows every language. The menu closes after each pick: kept open,
/// a tap meant to close it landed on its first row ("All languages", right
/// under the button) and counted as a pick.
struct LanguageFilterMenu: View {
    let selected: [String]
    let color: Color
    let onChange: ([String]) -> Void

    var body: some View {
        Menu {
            LanguageFilterMenuItems(selected: selected, onChange: onChange)
        } label: {
            Image(systemName: selected.isEmpty ? "character.bubble" : "character.bubble.fill")
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(selected.isEmpty ? .secondary : color)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        #if os(macOS)
        // .borderlessButton flattens the label's modifiers on macOS.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .help(LanguageFilterMenuItems.summary(selected))
        #endif
        .accessibilityLabel("Languages")
        .accessibilityValue(LanguageFilterMenuItems.summary(selected))
    }
}

/// The rows of the language picker, shared by the toolbar button and the
/// compact overflow menu.
struct LanguageFilterMenuItems: View {
    let selected: [String]
    let onChange: ([String]) -> Void

    var body: some View {
        Button {
            onChange([])
        } label: {
            Label("All languages", systemImage: selected.isEmpty ? "checkmark" : "globe")
        }
        Divider()
        ForEach(FeedLanguage.pickerList) { language in
            Button {
                if selected.contains(language.code) {
                    onChange(selected.filter { $0 != language.code })
                } else {
                    onChange(selected + [language.code])
                }
            } label: {
                if selected.contains(language.code) {
                    Label(language.displayName, systemImage: "checkmark")
                } else {
                    Text(language.displayName)
                }
            }
        }
    }

    static func summary(_ selected: [String]) -> String {
        selected.isEmpty
            ? "All languages"
            : selected.map { FeedLanguage(code: $0).displayName }.joined(separator: ", ")
    }
}

/// The line a filter tap leaves under the toolbar, in one grammar for every
/// screen: "what it does · current setting [· count]", e.g.
/// "Global · Web of Trust on", "Mentions · on · 214+". A filter turned off
/// keeps its own icon, dimmed, so the "what it does" half still reads.
/// When the line is too long for the screen, the title is what gets cut;
/// the setting and count always show whole.
struct FilterNote: Equatable {
    let icon: String
    /// What the button does. The only part that truncates.
    let title: String
    /// "setting [· count]", kept whole after the title.
    let detail: String?
    /// An off setting: the icon and text drop to secondary.
    var dimmed: Bool = false

    /// The whole line, as read out.
    var text: String { detail.map { "\(title) · \($0)" } ?? title }

    /// Free text; prefer `init(icon:title:setting:count:)` for the grammar.
    init(icon: String, text: String, dimmed: Bool = false) {
        self.icon = icon
        self.title = text
        self.detail = nil
        self.dimmed = dimmed
    }

    /// "Title · setting", with an optional count last ("Mentions · on · 18").
    init(icon: String, title: String, setting: String, count: String? = nil, dimmed: Bool = false) {
        var parts = [setting]
        if let count, !count.isEmpty { parts.append(count) }
        self.icon = icon
        self.title = title
        self.detail = parts.joined(separator: " · ")
        self.dimmed = dimmed
    }

    /// A filter turned back off: "Title · off" with the button's own icon.
    static func off(_ title: String, icon: String) -> FilterNote {
        FilterNote(icon: icon, title: title, setting: "off", dimmed: true)
    }

    /// A filter turned back off, without its icon.
    @available(*, deprecated, message: "Pass the button's own icon: .off(title, icon:)")
    static func off(_ title: String) -> FilterNote {
        FilterNote(icon: "circle.slash", text: "\(title) off")
    }
}

/// Holds the showing note. `show` is a tap: the text replaces cleanly and
/// the one 2 s timer restarts. `update` is a late result (a count that
/// landed): it changes the text only while the note is still showing, keeps
/// the time left (raised to a short floor so the count is readable, never
/// past a cap after the tap), and is a no-op once the note has gone, so
/// the pill never pops back and a repeating signal can't pin it.
/// VoiceOver reads each out, since it's the only text the tap leaves.
@MainActor
final class FilterNoteModel: ObservableObject {
    @Published private(set) var note: FilterNote?
    /// `show()` gives the pill this long.
    static let duration: Duration = .seconds(2)
    /// `update()` leaves at least this long, so a late count is readable…
    static let updateFloor: Duration = .milliseconds(800)
    /// …but never past this long after `show()`, so a repeating signal
    /// cannot pin the pill.
    static let maxDuration: Duration = .seconds(6)
    private var fade: Task<Void, Never>?
    private var shownAt: ContinuousClock.Instant?
    private var hidesAt: ContinuousClock.Instant?

    func show(_ note: FilterNote) {
        withAnimation(Motion.fade) { self.note = note }
        AccessibilityNotification.Announcement(note.text).post()
        let now = ContinuousClock.now
        shownAt = now
        hide(at: now + Self.duration)
    }

    func update(_ note: FilterNote) {
        guard self.note != nil, let hidesAt, let shownAt else { return }
        withAnimation(Motion.fade) { self.note = note }
        AccessibilityNotification.Announcement(note.text).post()
        // Keep the time left, extended to the floor, within the cap.
        let floor = min(ContinuousClock.now + Self.updateFloor, shownAt + Self.maxDuration)
        if floor > hidesAt { hide(at: floor) }
    }

    func hide() {
        fade?.cancel()
        fade = nil
        hidesAt = nil
        withAnimation(Motion.fade) { note = nil }
    }

    private func hide(at instant: ContinuousClock.Instant) {
        hidesAt = instant
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(until: instant, clock: .continuous)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.fade) { self?.note = nil }
        }
    }
}

/// Lays the title and the "· setting · count" detail on one line. When they
/// fit, each takes its natural width. When they don't, the title gives way
/// first, down to its floor or its full text, whichever is less; past
/// that the detail is what gets cut. So "Lan… · English, Spanish,
/// Portuguese, German" becomes "Languages · English, Spanish, Portu…", and
/// nothing shrinks to a bare "L". With one subview it just hugs it.
struct FilterNoteLine: Layout {
    /// The least width the title keeps once both halves can't fit, at 100%
    /// text size. It scales with `textScale`, so it holds the same glyphs
    /// at every size, and is capped at half the line, so the detail can
    /// never be the half that vanishes on a narrow host.
    static let titleFloor: CGFloat = 72
    /// The text-size setting the pill's font uses (`Font.appSystem`).
    var textScale: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(proposal: proposal, subviews: subviews)
        let height = zip(subviews, widths)
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: proposal.height)).height }
            .max() ?? 0
        return CGSize(width: widths.reduce(0, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(proposal: proposal, subviews: subviews)) {
            subview.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }

    /// Each subview's width: its natural width when they fit, else the
    /// split above, then narrowed to what the subview takes at that
    /// proposal, so a cut title ends where its "…" does.
    private func widths(proposal: ProposedViewSize, subviews: Subviews) -> [CGFloat] {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard let available = proposal.width, subviews.count == 2, ideal.reduce(0, +) > available else {
            return ideal.map { min($0, proposal.width ?? $0) }
        }
        let floor = min(ideal[0], Self.titleFloor * textScale, available / 2)
        let title = min(available, max(available - ideal[1], floor))
        return zip(subviews, [title, max(available - title, 0)]).map { subview, width in
            min(width, subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).width)
        }
    }
}

/// The one filter note on screen, whichever screen's model showed it last.
/// Screens keep their own `FilterNoteModel` (and its timer); `filterNoteHost`
/// forwards each change here, and `FilterNoteBanner` draws it with the
/// app's notification banners, over everything.
@MainActor
final class FilterNoteCenter: ObservableObject {
    static let shared = FilterNoteCenter()
    @Published private(set) var note: FilterNote?
    /// Bumped by each tap's note, so the lane sees a new feedback pill
    /// (one that replaces a toast) rather than an old one coming back.
    private(set) var tap = 0
    /// The model whose note is showing, so a screen clearing its own note
    /// (or going away) can't wipe a note another screen just showed.
    private var owner: ObjectIdentifier?

    func publish(_ note: FilterNote?, from model: FilterNoteModel) {
        let id = ObjectIdentifier(model)
        if let note {
            if self.note == nil || owner != id { tap += 1 }
            owner = id
            self.note = note
        } else if owner == id {
            owner = nil
            self.note = nil
        }
    }
}

/// The filter note as a small, feedback-level pill in the lane (see
/// `docs/pills.md`): purple when the setting is on, grey when off.
/// One line that hugs its text up to the lane's width; past that the title
/// is cut with "…" down to `FilterNoteLine.titleFloor`, then the setting
/// and count. Never takes taps.
struct FilterNoteBanner: View {
    @ObservedObject private var center = FilterNoteCenter.shared

    var body: some View {
        if let note = center.note {
            PillSlot("filterNote-\(center.tap)", level: .feedback) {
                Self.bubble(for: note)
                    // A second tap swaps the text in place, not mid-transition.
                    .contentTransition(.opacity)
                    .animation(Motion.fade, value: note)
                    .allowsHitTesting(false)
                    // `FilterNoteModel` announces each note; as an element it would be read twice.
                    .accessibilityHidden(true)
            }
        }
    }

    static func bubble(for note: FilterNote) -> some View {
        HStack(spacing: 5) {
            Image(systemName: note.icon)
                .font(PillSize.small.iconFont)
            FilterNoteLine(textScale: CGFloat(ConfigService.shared.config.textSizeScale)) {
                Text(note.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let detail = note.detail {
                    Text(" · \(detail)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .monospacedDigit()
        }
        .pillCapsule(note.dimmed ? .neutral : .accent, size: .small)
    }
}

extension View {
    /// Hosts a screen's filter note: each change to `model.note` goes to
    /// `FilterNoteCenter`, and the bubble shows in the banner stack (the
    /// banner window on iOS, the main window's banner overlay on macOS),
    /// never in this screen's layout, so a tap moves nothing. Leaving the
    /// screen takes its note with it. Apply once per screen.
    func filterNoteHost(_ model: FilterNoteModel) -> some View {
        onReceive(model.$note) { FilterNoteCenter.shared.publish($0, from: model) }
            .onDisappear { FilterNoteCenter.shared.publish(nil, from: model) }
    }
}

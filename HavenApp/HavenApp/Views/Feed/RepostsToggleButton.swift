import SwiftUI

/// The feed's Reposts toggle (issue #3977): the repost icon has no filled
/// form, so colour alone was the only sign of its state. On, the icon sits
/// in a tinted circle; off, it is grey and struck through. VoiceOver reads
/// "Reposts, On" / "Reposts, Off". Same size as an `IconFilterButton`, so
/// the toolbar keeps its width.
/// Android twin: ui/screens/feed/RepostsToggleButton.kt; web: FeedPickerMenu.jsx.
struct RepostsToggleButton: View {
    @Environment(\.filterButtonWidth) private var width
    let isOn: Bool
    var color: Color = .havenPurple
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RepostsToggleIcon(isOn: isOn, color: color)
                .frame(minWidth: width, minHeight: IconFilterButton.minHeight)
                .padding(.vertical, IconFilterButton.tapSlop)
                .contentShape(Rectangle())
                .padding(.vertical, -IconFilterButton.tapSlop)
                .animation(Motion.toggle, value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reposts")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("feed.toggle.reposts")
        #if os(macOS)
        .help(isOn ? String(localized: "feed.help.hideReposts") : String(localized: "feed.help.showReposts"))
        #endif
    }
}

/// The toggle's icon alone: tinted circle when on, grey with a slash when off.
struct RepostsToggleIcon: View {
    let isOn: Bool
    var color: Color = .havenPurple

    var body: some View {
        Image(systemName: "arrow.2.squarepath")
            .font(.appSystem(size: 15, weight: .semibold))
            .foregroundColor(isOn ? color : .secondary)
            .frame(width: 30, height: 30)
            .background(Circle().fill(isOn ? color.opacity(0.18) : Color.clear))
            .overlay {
                if !isOn {
                    Capsule()
                        .fill(Color.secondary)
                        .frame(width: 2, height: 24)
                        .rotationEffect(.degrees(-45))
                }
            }
    }
}

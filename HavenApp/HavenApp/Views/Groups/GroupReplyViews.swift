import SwiftUI

/// "Replying to Name: first line ✕" over the group composer while a reply is
/// being written (GroupReply). ✕ drops the reply; the words stay.
struct GroupReplyBar: View {
    let name: String
    let line: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.havenPurple).frame(width: 3).clipShape(Capsule())
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(CleanMode.shown(name))")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.accentText)
                Text(CleanMode.shown(line))
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.appSystem(size: 18))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .frame(height: 36)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
    }
}

/// The quoted parent at the top of a reply bubble: its author and first
/// line. Tapping it scrolls the chat to the parent, when it is loaded.
struct GroupReplyQuote: View {
    let name: String
    let line: String
    let fromMe: Bool
    let onTap: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(fromMe ? Color.onAccent.opacity(0.8) : Color.havenPurple).frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(CleanMode.shown(name))
                    .font(.appSystem(size: 12, weight: .semibold))
                Text(CleanMode.shown(line))
                    .font(.appSystem(size: 12))
                    .lineLimit(2)
                    .opacity(0.85)
            }
            .foregroundColor(fromMe ? .onAccent : .secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(fromMe ? Color.black.opacity(0.15) : Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reply to \(name): \(line)")
        .accessibilityAddTraits(onTap == nil ? [] : .isButton)
    }
}

import SwiftUI

/// A group message held back by `GroupWebFold`: where its bubble would be, a
/// muted pill saying what it is and who sent it, and Reveal. No words, no
/// photos or videos, no avatar picture until Reveal. The pill is the thread
/// view's "from outside your web" row (`NoteDetailView.outsideWebButton`).
struct GroupFoldedRow: View {
    let fold: GroupWebFold.Fold
    let senderName: String
    let label: String
    let time: Date
    let containerWidth: CGFloat
    let onReveal: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Image(systemName: fold == .blocked ? "hand.raised.fill" : "person.fill")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.secondary.opacity(0.15)))
            VStack(alignment: .leading, spacing: 3) {
                Text(senderName)
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                Button(action: onReveal) {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                        Text(label)
                            .font(.appSystem(size: 13, weight: .semibold))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Text("Reveal")
                            .font(.appSystem(size: 13, weight: .bold))
                            .foregroundColor(.accentText)
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.12)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(label). Reveal")
                .accessibilityIdentifier("group.foldedMessage")
                Text(time.formatted(.relative(presentation: .numeric)))
                    .font(.appSystem(size: 11))
                    .foregroundColor(.secondary.opacity(0.7))
                    .padding(.horizontal, 6)
            }
            .frame(maxWidth: containerWidth * 0.75, alignment: .leading)
            Spacer(minLength: 40)
        }
    }
}

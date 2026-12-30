import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Over a composer's buttons while its text holds a post's code without
/// `nostr:`: Show the post puts `nostr:` in front of it, Keep as a link leaves
/// it and puts the bar away. No choice is a link too, and nothing here holds
/// up Post or Send. One code at a time, named when there are several. For
/// posts, replies and messages; the same bar and words in every app.
/// Web twin: `components/PlainRefBar.jsx`.
struct PlainRefBar: ViewModifier {
    @Binding var text: String
    /// False while the post or message is going out.
    let isShown: Bool
    /// The codes to leave as links, while they are in the text.
    @State private var kept: [String] = []

    func body(content: Content) -> some View {
        let open = isShown ? PlainPostCodes.codes(in: text).filter { !kept.contains($0) } : []
        VStack(spacing: 0) {
            if let code = open.first {
                bar(code, named: open.count > 1)
            }
            content
        }
        .onChange(of: text) { _, new in
            guard !kept.isEmpty else { return }
            let codes = PlainPostCodes.codes(in: new)
            kept.removeAll { !codes.contains($0) }
        }
    }

    private func bar(_ code: String, named: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if named {
                Text(PlainPostLinks.label(code))
                    .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                button("Show the post") { show(code) }
                button("Keep as a link") { kept.append(code) }
            }
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link \(PlainPostLinks.label(code))")
        .accessibilityIdentifier("plainRefBar")
    }

    private func button(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(.accentText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Capsule().fill(Color.havenPurple.opacity(0.1)))
                .overlay(Capsule().stroke(Color.havenPurple.opacity(0.35), lineWidth: 1))
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The cursor stays where it was in the words. The iPhone and iPad boxes
    /// and the post editor see to that when the text changes
    /// (`ComposeTextView.caret`). A Mac message box is a `TextField`, which
    /// would move it, so there the change goes in as if typed (undo too).
    private func show(_ code: String) {
        #if os(macOS)
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable, editor.string == text {
            let old = editor.string
            let cursor = PlainPostCodes.selection(editor.selectedRange(), showing: code, in: old)
            for range in PlainPostCodes.ranges(of: code, in: old).reversed() {
                editor.insertText("nostr:" + code, replacementRange: range)
            }
            editor.setSelectedRange(cursor)
            return
        }
        #endif
        text = PlainPostCodes.showing(code, in: text)
    }
}

extension View {
    func plainRefBar(text: Binding<String>, isShown: Bool = true) -> some View {
        modifier(PlainRefBar(text: text, isShown: isShown))
    }
}

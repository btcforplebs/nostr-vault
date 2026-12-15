import Foundation

/// Size and scroll rules for the DM and group message box. Plain numbers, so
/// MediaLogicTests can check them on the Mac (the view itself is iOS only).
/// The chat box's last measured height and what it was measured for.
struct ChatBoxMeasure {
    var text: String
    let width: CGFloat
    let lineHeight: CGFloat
    let maxLines: Int
    let height: CGFloat
    /// The text already filled `maxLines`, so adding to its end can't change the box.
    let atCap: Bool

    /// The height without measuring again, or nil when it must be measured:
    /// the same text, or (box already full) text that only grew at its end.
    func height(text new: String, width: CGFloat, lineHeight: CGFloat, maxLines: Int) -> CGFloat? {
        guard width == self.width, lineHeight == self.lineHeight, maxLines == self.maxLines else { return nil }
        if new == text { return height }
        if atCap, new.utf16.count >= text.utf16.count, new.hasPrefix(text) { return height }
        return nil
    }
}

enum ChatBoxSizing {
    /// One line at least, `maxLines` at most.
    static func height(fitted: CGFloat, lineHeight: CGFloat, maxLines: Int) -> CGFloat {
        min(max(fitted, lineHeight), lineHeight * CGFloat(max(maxLines, 1)))
    }

    /// The scroll position that keeps the caret (`caretMinY...caretMaxY`, in
    /// content coordinates) inside a box `visibleHeight` tall. Moves only as
    /// far as needed, and is 0 while the whole text fits.
    static func offsetY(current: CGFloat, caretMinY: CGFloat, caretMaxY: CGFloat,
                        visibleHeight: CGFloat, contentHeight: CGFloat) -> CGFloat {
        guard visibleHeight > 0 else { return 0 }
        // The caret can sit on a new empty last line before contentSize
        // catches up, so it counts as content too.
        let maxOffset = max(0, max(contentHeight, caretMaxY) - visibleHeight)
        var y = current
        if caretMaxY > y + visibleHeight { y = caretMaxY - visibleHeight }
        if caretMinY < y { y = caretMinY }
        return min(max(y, 0), maxOffset)
    }
}

#if os(iOS)
import SwiftUI
import UIKit

/// The DM and group message box on iPhone and iPad: a `UITextView` that also
/// takes a copied photo or video from the edit menu's Paste (the on-screen
/// keyboard's Paste). SwiftUI's `TextField` is a text-only view, so with only
/// a photo on the clipboard its Paste was missing or did nothing.
///
/// The clipboard's types decide (ComposePasteRule: media with no text or link
/// beside it), so pasting words is never taken away and reading the types
/// raises no paste prompt. `onPasteMedia` reads the photo itself, as the
/// + menu's Paste Photo does. iPad ⌘V still goes through PastesClipboardImage.
///
/// Grows from one line to `maxLines`, then scrolls, like
/// `TextField(axis: .vertical).lineLimit(1...5)` did. Scrolling stays on the
/// whole time (switching it on late, in an async hop, left a long message
/// unscrollable with the caret below the box), the box is re-measured on
/// every edit, and the caret is kept in view as you type or move it.
struct ChatPasteTextView: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var fontSize: CGFloat = 15
    var maxLines: Int = 5
    var onPasteMedia: () -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChatPasteTextView
        /// True while the view applies the binding, so its own callbacks are
        /// not echoed back as edits.
        var applying = false
        /// The last measured box, so SwiftUI's repeated size asks within one
        /// keystroke don't each lay out the whole text again (TestFlight 125:
        /// DM typing lagged; sizeThatFits was a third of the main thread).
        /// One per proposed width: SwiftUI asks at more than one width per pass.
        var measured: [CGFloat: ChatBoxMeasure] = [:]
        var lastHeight: CGFloat?
        /// One caret check per run-loop turn: a keystroke fires both
        /// textViewDidChange and textViewDidChangeSelection.
        private var caretQueued = false
        init(_ parent: ChatPasteTextView) { self.parent = parent }

        func queueCaretCheck(_ textView: UITextView) {
            guard !caretQueued else { return }
            caretQueued = true
            DispatchQueue.main.async { [weak self, weak textView] in
                self?.caretQueued = false
                (textView as? PasteMediaTextView)?.keepCaretVisible()
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !applying else { return }
            (textView as? PasteMediaTextView)?.refreshPlaceholder()
            let now = textView.text ?? ""
            if parent.text != now { parent.text = now }
            // Ask SwiftUI for a new height now; the caret is put back in view
            // once the new height is laid out (PasteMediaTextView.layoutSubviews).
            textView.invalidateIntrinsicContentSize()
            queueCaretCheck(textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !applying else { return }
            queueCaretCheck(textView)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private var font: UIFont {
        let scale = CGFloat(ConfigService.shared.config.textSizeScale)
        return .systemFont(ofSize: AppTypeScale.floored(fontSize * scale, mac: false))
    }

    func makeUIView(context: Context) -> PasteMediaTextView {
        let view = PasteMediaTextView()
        view.delegate = context.coordinator
        view.isScrollEnabled = true
        view.alwaysBounceVertical = false
        view.backgroundColor = .clear
        view.font = font
        // The SwiftUI padding around the box sets the spacing, as for the
        // TextField it replaces.
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.allowsEditingTextAttributes = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = placeholder
        view.placeholder = placeholder
        view.onPasteMedia = onPasteMedia
        view.text = text
        view.refreshPlaceholder()
        return view
    }

    func updateUIView(_ view: PasteMediaTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        view.onPasteMedia = onPasteMedia
        let wanted = font
        if view.font != wanted { view.font = wanted }
        if view.text != text {
            // Cleared by Send, filled by an @Name pick, or given back after a
            // failed send: the caret follows the change instead of jumping.
            coordinator.applying = true
            let old = view.text ?? ""
            let caret = ComposeTextView.caret(after: old, becomes: text, from: view.selectedRange)
            view.text = text
            view.selectedRange = caret
            coordinator.applying = false
            view.refreshPlaceholder()
            view.invalidateIntrinsicContentSize()
            view.keepCaretVisible()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteMediaTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let line = (uiView.font ?? font).lineHeight
        let coordinator = context.coordinator
        // An unbounded width is SwiftUI probing how wide the box could be: the
        // whole text on one line would be measured on every keystroke for an
        // answer that is never drawn. Give the last real height instead.
        guard width.isFinite else {
            return CGSize(width: width, height: coordinator.lastHeight ?? line)
        }
        let text = uiView.text ?? ""
        if let known = coordinator.measured[width]?.height(text: text, width: width, lineHeight: line,
                                                           maxLines: maxLines) {
            coordinator.measured[width]?.text = text
            coordinator.lastHeight = known
            return CGSize(width: width, height: known)
        }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = ChatBoxSizing.height(fitted: fitted, lineHeight: line, maxLines: maxLines)
        if coordinator.measured.count > 4 { coordinator.measured.removeAll() }
        coordinator.measured[width] = ChatBoxMeasure(text: text, width: width, lineHeight: line, maxLines: maxLines,
                                              height: height, atCap: fitted >= line * CGFloat(max(maxLines, 1)))
        coordinator.lastHeight = height
        return CGSize(width: width, height: height)
    }
}

/// The `UITextView` behind ChatPasteTextView: Paste with a photo or video on
/// the clipboard hands it to `onPasteMedia`; anything else pastes as text.
final class PasteMediaTextView: UITextView {
    var onPasteMedia: (() -> Void)?
    var placeholder = "" { didSet { placeholderLabel.text = placeholder } }

    private lazy var placeholderLabel: UILabel = {
        let label = UILabel()
        label.textColor = .placeholderText
        label.isAccessibilityElement = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
        ])
        return label
    }()

    override var font: UIFont? {
        didSet { placeholderLabel.font = font }
    }

    func refreshPlaceholder() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }

    /// Scrolls just enough to show the caret; back to the top while the
    /// whole text fits, so a growing box never shows a half-scrolled line.
    func keepCaretVisible() {
        layoutIfNeeded()
        let visible = bounds.height
        guard visible > 0 else { return }
        var caretMinY: CGFloat = 0
        var caretMaxY: CGFloat = 0
        if isFirstResponder, let range = selectedTextRange {
            let caret = caretRect(for: range.end)
            if !caret.isNull, !caret.isInfinite {
                caretMinY = caret.minY
                caretMaxY = caret.maxY
            }
        }
        let y = ChatBoxSizing.offsetY(current: contentOffset.y, caretMinY: caretMinY, caretMaxY: caretMaxY,
                                      visibleHeight: visible, contentHeight: contentSize.height)
        if abs(y - contentOffset.y) > 0.5 {
            setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
        }
    }

    private var lastLaidOutHeight: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        // The box just grew or shrank to SwiftUI's new height.
        if abs(bounds.height - lastLaidOutHeight) > 0.5 {
            lastLaidOutHeight = bounds.height
            keepCaretVisible()
        }
    }

    /// Types only: no paste prompt.
    private var clipboardHoldsMedia: Bool {
        ComposePasteRule.pastesMedia(types: UIPasteboard.general.types)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), onPasteMedia != nil, clipboardHoldsMedia { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if let onPasteMedia, clipboardHoldsMedia {
            onPasteMedia()
            return
        }
        super.paste(sender)
    }
}
#endif

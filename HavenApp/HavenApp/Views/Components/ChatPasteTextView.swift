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
/// `TextField(axis: .vertical).lineLimit(1...5)` did.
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
        init(_ parent: ChatPasteTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            guard !applying else { return }
            (textView as? PasteMediaTextView)?.refreshPlaceholder()
            let now = textView.text ?? ""
            if parent.text != now { parent.text = now }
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
        view.isScrollEnabled = false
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
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteMediaTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let line = (uiView.font ?? font).lineHeight
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = ChatPasteTextView.boxHeight(fitted: fitted, lineHeight: line, maxLines: maxLines)
        let scrolls = fitted > height + 0.5
        if uiView.isScrollEnabled != scrolls {
            DispatchQueue.main.async { uiView.isScrollEnabled = scrolls }
        }
        return CGSize(width: width, height: height)
    }

    /// One line at least, `maxLines` at most.
    static func boxHeight(fitted: CGFloat, lineHeight: CGFloat, maxLines: Int) -> CGFloat {
        min(max(fitted, lineHeight), lineHeight * CGFloat(maxLines))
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

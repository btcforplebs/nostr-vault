import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The note editor. SwiftUI's `TextEditor` does not say where the caret is,
/// and a photo's link goes in at the caret, so the editor is the platform
/// text view (`UITextView`, `NSTextView`) reporting its selection.
///
/// It grows with its text inside the composer's scroll view, as `TextEditor`
/// did. When the app changes the text itself (a mention filled in, a link
/// written in) the caret follows the change instead of jumping to the end.
struct ComposeTextView {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var isFocused: Bool
    var fontSize: CGFloat
    var minHeight: CGFloat
    /// The note is going out: typing is refused until it has gone or failed,
    /// since words typed now would be in neither the post nor a draft. Links
    /// the app writes in still go through.
    var isLocked = false
    /// ⌘V with a photo or video on the clipboard (ComposePasteRule): the
    /// composer attaches it. Mac only; iOS binds ⌘V in PastesClipboardImage.
    var onPasteMedia: (() -> Void)? = nil
    /// Photo or video files pasted from Finder or dropped on the text, one
    /// provider each. Mac only; without it the text view types their paths.
    var onMediaFiles: (([NSItemProvider]) -> Void)? = nil

    final class Coordinator: NSObject {
        var parent: ComposeTextView
        /// True while the view itself is applying the binding, so its own
        /// delegate callbacks are not echoed back as edits.
        var applying = false
        /// The current focus request has been carried out (UIKit), so a
        /// later update does not take focus again after the owner let go.
        var focusApplied = false
        /// Focus changes the text view made itself (the system ending or
        /// restoring editing, e.g. iPad Home and back) that have not reached
        /// the binding yet. While any are in flight `isFocused` is stale, so
        /// an update must not resign or take focus on it.
        var ownFocusReports = 0
        init(_ parent: ComposeTextView) { self.parent = parent }

        func report(text: String, selection: NSRange) {
            guard !applying else { return }
            if parent.text != text { parent.text = text }
            if parent.selection != selection {
                let binding = parent.$selection
                // Selection callbacks can arrive mid view update.
                DispatchQueue.main.async { binding.wrappedValue = selection }
            }
        }

        func reportFocus(_ focused: Bool) {
            ownFocusReports += 1
            let binding = parent.$isFocused
            DispatchQueue.main.async { [weak self] in
                if binding.wrappedValue != focused { binding.wrappedValue = focused }
                self?.ownFocusReports -= 1
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// The caret after `old` became `new` from outside the editor, clamped.
    static func caret(after old: String, becomes new: String, from range: NSRange) -> NSRange {
        if let kept = PlainPostCodes.selection(range, after: old, becomes: new) { return kept }
        let caret = ComposerPlacement.followCaret(range.location + range.length, old: old, new: new)
        return NSRange(location: max(0, min(caret, new.utf16.count)), length: 0)
    }
}

#if canImport(UIKit)
extension ComposeTextView: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.font = .systemFont(ofSize: fontSize)
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 5
        view.allowsEditingTextAttributes = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = "Post content"
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if view.font?.pointSize != fontSize { view.font = .systemFont(ofSize: fontSize) }
        if view.text != text {
            coordinator.applying = true
            let old = view.text ?? ""
            let caret = Self.caret(after: old, becomes: text, from: view.selectedRange)
            view.text = text
            view.selectedRange = caret
            coordinator.applying = false
            let binding = $selection
            DispatchQueue.main.async { binding.wrappedValue = caret }
        }
        // Focus is taken once per request. Hiding the keyboard reports the
        // lost focus a turn later, and the dock coming back re-runs this in
        // between: still `isFocused`, it pulled the keyboard straight back.
        // The view's own focus change is still on its way to `isFocused`:
        // resigning on the stale value took the keyboard the system had just
        // given back, and the two fought over it (iPad, Home and back).
        if coordinator.ownFocusReports > 0 { return }
        if isFocused {
            if !coordinator.focusApplied, view.window != nil {
                coordinator.focusApplied = true
                if !view.isFirstResponder {
                    DispatchQueue.main.async { view.becomeFirstResponder() }
                }
            }
        } else {
            coordinator.focusApplied = false
            if view.isFirstResponder {
                DispatchQueue.main.async { view.resignFirstResponder() }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(minHeight, fitted.height))
    }
}

extension ComposeTextView.Coordinator: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        !parent.isLocked
    }

    func textViewDidChange(_ textView: UITextView) {
        report(text: textView.text ?? "", selection: textView.selectedRange)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        report(text: textView.text ?? "", selection: textView.selectedRange)
    }

    func textViewDidBeginEditing(_ textView: UITextView) { reportFocus(true) }
    func textViewDidEndEditing(_ textView: UITextView) { reportFocus(false) }
}
#else
/// The Mac editor, catching ⌘V and a drop that carry a photo or video. A
/// plain text view types a file's path, the Mac's user name in it.
final class ComposeNSTextView: NSTextView {
    var onPasteMedia: (() -> Void)?
    var onMediaFiles: (([NSItemProvider]) -> Void)?

    /// The photo and video files on `board`; empty when it holds anything else.
    private func mediaFiles(_ board: NSPasteboard) -> [URL] {
        let files = (board.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return ComposePasteRule.attaches(files: files) ? files : []
    }

    private func attach(_ files: [URL]) -> Bool {
        guard let onMediaFiles, !files.isEmpty else { return false }
        onMediaFiles(files.compactMap { NSItemProvider(contentsOf: $0) })
        return true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attach(mediaFiles(sender.draggingPasteboard)) || super.performDragOperation(sender)
    }

    override func paste(_ sender: Any?) {
        if attach(mediaFiles(.general)) { return }
        let types = NSPasteboard.general.types?.map(\.rawValue) ?? []
        if let onPasteMedia, ComposePasteRule.pastesMedia(types: types) {
            onPasteMedia()
            return
        }
        super.paste(sender)
    }
}

extension ComposeTextView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSTextView {
        let view = ComposeNSTextView()
        view.onPasteMedia = onPasteMedia
        view.onMediaFiles = onMediaFiles
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: fontSize)
        view.textContainerInset = NSSize(width: 0, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.setAccessibilityLabel("Post content")
        view.string = text
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        (view as? ComposeNSTextView)?.onPasteMedia = onPasteMedia
        (view as? ComposeNSTextView)?.onMediaFiles = onMediaFiles
        if view.font?.pointSize != fontSize { view.font = .systemFont(ofSize: fontSize) }
        if view.string != text {
            coordinator.applying = true
            let old = view.string
            let caret = Self.caret(after: old, becomes: text, from: view.selectedRange())
            view.string = text
            view.setSelectedRange(caret)
            coordinator.applying = false
            let binding = $selection
            DispatchQueue.main.async { binding.wrappedValue = caret }
        }
        if isFocused, let window = view.window, window.firstResponder !== view {
            DispatchQueue.main.async { window.makeFirstResponder(view) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        // A measuring pass may propose no width or an endless one (a box
        // above the editor that opens or folds): measure at 460 then.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 460
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        // Measured, then put back: the width the text wraps at is the view's
        // own (widthTracksTextView). Left at a measured width, a pass with an
        // endless width kept the text on one line past the edge.
        let kept = container.containerSize
        container.containerSize = NSSize(width: width - nsView.textContainerInset.width * 2, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + nsView.textContainerInset.height * 2
        container.containerSize = kept
        return CGSize(width: width, height: max(minHeight, ceil(height)))
    }
}

extension ComposeTextView.Coordinator: NSTextViewDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        !parent.isLocked
    }

    func textDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        report(text: view.string, selection: view.selectedRange())
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        report(text: view.string, selection: view.selectedRange())
    }

    func textDidBeginEditing(_ notification: Notification) { reportFocus(true) }
    func textDidEndEditing(_ notification: Notification) { reportFocus(false) }
}
#endif

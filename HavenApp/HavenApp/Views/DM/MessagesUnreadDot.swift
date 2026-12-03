import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The red unread dot inside the Messages menu. System menus render a
/// SwiftUI image as a template (one tint), so the dot is drawn as an
/// original-colour platform image instead.
enum MessagesUnreadDot {
    static let menuImage: Image = {
        let side: CGFloat = 12
        let dot: CGFloat = 9
        let inset = (side - dot) / 2
        #if os(iOS)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            UIColor.systemRed.setFill()
            UIBezierPath(ovalIn: CGRect(x: inset, y: inset, width: dot, height: dot)).fill()
        }.withRenderingMode(.alwaysOriginal)
        return Image(uiImage: image)
        #else
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: inset, y: inset, width: dot, height: dot)).fill()
            return true
        }
        image.isTemplate = false
        return Image(nsImage: image)
        #endif
    }()
}

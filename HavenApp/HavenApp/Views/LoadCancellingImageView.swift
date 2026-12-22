#if os(iOS)
import UIKit

/// The image view behind iOS `AnimatedImage`. It owns the running load so
/// the load stops when the row leaves the screen, and it drops an animated
/// image's frames while off screen: a lazy feed keeps rows it has scrolled
/// past, and each GIF row held every decoded frame until then.
final class LoadCancellingImageView: UIImageView {
    var loadTask: Task<Void, Never>?
    /// Starts the load again; set by `AnimatedImage`.
    var reload: (() -> Void)?
    private var needsReload = false

    func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            let isAnimated = (image?.images?.count ?? 0) > 1
            let stillLoading = image == nil && loadTask != nil
            if isAnimated || stillLoading {
                cancelLoad()
                image = nil
                needsReload = true
            }
        } else if needsReload {
            needsReload = false
            reload?()
        }
    }
}
#endif

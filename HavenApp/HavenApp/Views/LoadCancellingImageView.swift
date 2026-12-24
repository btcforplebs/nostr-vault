#if os(iOS)
import Combine
import UIKit

/// The image view behind iOS `AnimatedImage`. It owns the running load so
/// the load stops when the row leaves the screen, and it drops an animated
/// image's frames while off screen: a lazy feed keeps rows it has scrolled
/// past, and each GIF row held every decoded frame until then.
/// While the device saves power it shows a GIF's first frame (PowerSaveRule).
final class LoadCancellingImageView: UIImageView {
    var loadTask: Task<Void, Never>?
    /// Starts the load again; set by `AnimatedImage`.
    var reload: (() -> Void)?
    private var needsReload = false
    /// A GIF held on its first frame to save power: it plays once that ends.
    private var heldStill = false
    private var powerWatch: AnyCancellable?

    func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    /// Whether to decode a GIF's frames for this load.
    func playsNow(wanted: Bool) -> Bool {
        let plays = PowerSaveRule.playsGIF(wanted: wanted, saving: PowerSaveMode.shared.isOn)
        heldStill = wanted && !plays
        if wanted, powerWatch == nil {
            powerWatch = PowerSaveMode.shared.$isOn.dropFirst().sink { [weak self] saving in
                self?.powerSaveChanged(saving)
            }
        }
        return plays
    }

    /// Shows a finished load. Power saving may have come on while it ran.
    func show(_ loaded: UIImage) {
        image = loaded
        if PowerSaveMode.shared.isOn { holdStill() }
    }

    private func holdStill() {
        guard let frames = image?.images, frames.count > 1 else { return }
        // Cleared first: UIImageView ignores being handed a frame of the
        // image it is playing, and played on.
        image = nil
        image = frames[0]
        heldStill = true
    }

    func powerSaveChanged(_ saving: Bool) {
        if saving {
            holdStill()
        } else if heldStill {
            heldStill = false
            // `isOn` has its new value on the next turn. Off screen, it
            // loads when it is back.
            needsReload = true
            DispatchQueue.main.async { [weak self] in self?.reloadIfOnScreen() }
        }
    }

    private func reloadIfOnScreen() {
        guard window != nil, needsReload else { return }
        needsReload = false
        reload?()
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
        } else {
            reloadIfOnScreen()
        }
    }
}
#endif

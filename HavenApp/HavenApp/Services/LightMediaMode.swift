import Foundation
import Combine
import Network

/// Whether feed media is in light mode now (LightMediaRule): the guide is
/// running below 5, or the link is in Low Data Mode. Media views read
/// `isOn`; the download queues follow it.
@MainActor
final class LightMediaMode: ObservableObject {
    static let shared = LightMediaMode()

    @Published private(set) var isOn = false

    private var lowDataMode = false
    private let pathMonitor = NWPathMonitor()
    private var cancellables = Set<AnyCancellable>()

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let constrained = path.isConstrained
            Task { @MainActor [weak self] in
                self?.lowDataMode = constrained
                self?.update()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.haven.light-media-monitor"))
        let guide = FillYourVaultCoordinator.shared
        guide.$phase.map { _ in () }
            .merge(with: guide.$meter.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &cancellables)
        update()
    }

    private func update() {
        let guide = FillYourVaultCoordinator.shared
        let on = LightMediaRule.isOn(guidePhase: guide.phase, follows: guide.meter.count, lowDataMode: lowDataMode)
        if on != isOn { isOn = on }
        let slots = LightMediaRule.downloadSlots(light: on)
        let media = MediaCacheService.shared
        if media.downloadQueue.maxConcurrentOperationCount != slots.photos {
            media.downloadQueue.maxConcurrentOperationCount = slots.photos
        }
        if media.videoDownloadQueue.maxConcurrentOperationCount != slots.videos {
            media.videoDownloadQueue.maxConcurrentOperationCount = slots.videos
        }
    }
}

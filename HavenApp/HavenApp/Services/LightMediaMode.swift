import Foundation
import Combine
import Network

/// Whether feed media is in light mode now (LightMediaRule): the guide is
/// running below 5, or Low data is on. Media views read `isOn`; the download
/// queues follow it. `lowData` alone is the user's Low data (Settings › Feed ›
/// Low Data: Auto follows the system's Low Data Mode, or On / Off), which the
/// media engine's size rules read (MediaPolicy).
@MainActor
final class LightMediaMode: ObservableObject {
    static let shared = LightMediaMode()

    @Published private(set) var isOn = false
    /// Low data is on: the switch says On, or Auto on a constrained link.
    @Published private(set) var lowData = false

    private var constrained = false
    private let pathMonitor = NWPathMonitor()
    private var cancellables = Set<AnyCancellable>()

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let constrained = path.isConstrained
            Task { @MainActor [weak self] in
                self?.constrained = constrained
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
        ConfigService.shared.$config
            .map(\.lowDataMode)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        update()
    }

    private func update() {
        let guide = FillYourVaultCoordinator.shared
        let mode = MediaPolicy.LowDataMode.normalized(ConfigService.shared.config.lowDataMode)
        let low = MediaPolicy.lowDataOn(mode: mode, constrained: constrained)
        if low != lowData { lowData = low }
        LowDataNow.set(low)
        let on = LightMediaRule.isOn(guidePhase: guide.phase, follows: guide.meter.count, lowDataMode: low)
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

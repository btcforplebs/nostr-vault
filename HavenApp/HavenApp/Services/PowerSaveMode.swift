import Combine
import Foundation

/// Whether the device is saving power now (PowerSaveRule). GIFs, the globe
/// and 3D objects follow it, and change the moment the switch does.
@MainActor
final class PowerSaveMode: ObservableObject {
    static let shared = PowerSaveMode()

    @Published private(set) var isOn = PowerSaveMode.read()
    private var watch: AnyCancellable?

    private init() {
        // The system posts this off the main thread.
        watch = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    let on = Self.read()
                    if let self, self.isOn != on { self.isOn = on }
                }
            }
    }

    nonisolated private static func read() -> Bool {
        PowerSaveRule.saves(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

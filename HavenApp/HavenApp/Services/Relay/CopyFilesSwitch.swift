import Combine
import Foundation
import Network

/// Tells the engine which files a catch-up may move besides the ones this
/// device fetches itself (SetCopyFilesC, haven-go copyv2_files.go): whether
/// your other devices may put theirs here, and whether this one hands its own
/// over. The engine does neither until it is told. Kept current with the
/// switches on Your devices and the network. Android's twin: CopyFilesSwitch.kt.
@MainActor
final class CopyFilesSwitch {
    static let shared = CopyFilesSwitch()

    /// Whether this device is on Wi-Fi (or a wire) now, for Only on Wi-Fi.
    private let path = NWPathMonitor()
    private var onWiFi = false
    private var watchers: Set<AnyCancellable> = []
    /// What the engine was last told.
    private var told: YourDevicesLogic.CopyFiles?

    private init() {}

    /// What may move right now.
    var allowed: YourDevicesLogic.CopyFiles {
        let config = ConfigService.shared.config
        #if os(iOS)
        return YourDevicesLogic.copyFiles(isDesktop: false, mobileVault: FipsMeshService.shared.isSparePhone,
                                          stored: config.keepFullCopy, wifiOnly: config.fullCopyWifiOnly, onWiFi: onWiFi)
        #else
        return YourDevicesLogic.copyFiles(isDesktop: true, mobileVault: false,
                                          stored: config.keepFullCopy, wifiOnly: config.fullCopyWifiOnly, onWiFi: onWiFi)
        #endif
    }

    /// Before the relay starts: the engine keeps what it is told over a restart.
    func start() {
        guard watchers.isEmpty else { return }
        #if os(iOS)
        path.pathUpdateHandler = { [weak self] p in
            let wifi = p.status == .satisfied && (p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet))
            Task { @MainActor in
                self?.onWiFi = wifi
                self?.tell()
            }
        }
        path.start(queue: DispatchQueue(label: "com.haven.mesh-copy.path"))
        let mesh = FipsMeshService.shared
        let spare = Publishers.MergeMany(mesh.$kioskActive.map { _ in () }.eraseToAnyPublisher(),
                                         mesh.$starting.map { _ in () }.eraseToAnyPublisher(),
                                         mesh.$sharingWhileOpen.map { _ in () }.eraseToAnyPublisher(),
                                         mesh.$copyShareUntil.map { _ in () }.eraseToAnyPublisher())
        let switches = ConfigService.shared.$config
            .map { [$0.keepFullCopy, $0.fullCopyWifiOnly] }
            .removeDuplicates()
            .map { _ in () }
        // After the new value is in: a @Published fires before it.
        spare.merge(with: switches)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.tell() }
            .store(in: &watchers)
        #endif
        RelayProcessManager.shared.$isRunning
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.tell(again: true) }
            .store(in: &watchers)
        tell()
    }

    private func tell(again: Bool = false) {
        let now = allowed
        guard again || now != told else { return }
        told = now
        SetCopyFilesC(now.take ? 1 : 0, now.give ? 1 : 0)
        MeshDiagnostics.log("Mesh copy: files from other devices \(now.take ? "on" : "off"), to them \(now.give ? "on" : "off")")
    }
}

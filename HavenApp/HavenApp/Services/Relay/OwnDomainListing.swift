#if os(macOS)
import Foundation

/// Keeps the owner's relay list (10002) and DM inbox (10050) on this Mac's
/// address when it is changed: the new one goes in and the old one comes out,
/// in one signed edit per list. A list that didn't go out keeps its old
/// addresses here for "Try again" while the app is open.
@MainActor
final class OwnDomainListing: ObservableObject {
    static let shared = OwnDomainListing()

    @Published private(set) var isWorking = false
    /// Why a list still has the old address.
    @Published private(set) var notice: String?

    private var takeOff: [String] = []
    private var again = false

    func setAddress(_ typed: String) {
        let service = ConfigService.shared
        let old = service.config.sanitizedRelayURL
        let wasLocal = service.config.isLocal
        let change = OwnDomainChange.from(service.config, to: typed)
        service.config.relayURL = typed
        service.config.publicOnWeb = change.publicOnWeb
        guard change.updatesLists else { return }
        if !wasLocal { takeOff.append(old) }
        update()
    }

    func update() {
        guard !isWorking else { again = true; return }
        isWorking = true
        notice = nil
        Task {
            repeat {
                again = false
                await updateOnce()
            } while again
            isWorking = false
        }
    }

    private func updateOnce() async {
        let config = ConfigService.shared.config
        let old = takeOff
        let thisMac = config.thisMacVault(meshNpub: MacFipsMeshService.shared.ownNpub,
                                          name: Host.current().localizedName ?? "This Mac")
        let new = config.listsOwnDomain && thisMac.httpsURL != nil ? thisMac : nil
        guard new != nil || !old.isEmpty else { return }
        var lines: [String] = []
        for list in [DesktopVaultList.relays, .inbox] {
            let outcome = await DesktopVaultListEdit.replaceWeb(old, with: new, list: list,
                                                                vaults: config.vaultsWithThisMac(thisMac))
            if let line = outcome.message, !lines.contains(line) { lines.append(line) }
        }
        if lines.isEmpty { takeOff.removeAll { old.contains($0) } }
        notice = lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
#endif

import Foundation

/// The one "Your devices" page (RESEARCH NV_V35_DEVICES_DASHBOARD_FLOW §2):
/// one list where a linked device and a desktop Vault are the same thing, one
/// wording for "connected", and the plain kind names of §4. Pure, so
/// MediaLogicTests checks it. Android twin: `ui/screens/devices/DevicesRules.kt`.
enum DevicesPageLogic {
    /// What a device is, in the page's words (§4.1). The engine's roles stay
    /// as they are; this is only what the page says.
    enum Kind: Equatable {
        case computer
        case homeBox
        case phone
        case sparePhone
        case browser

        var label: String {
            switch self {
            case .computer: return "Computer"
            case .homeBox: return "Home box"
            case .phone: return "Phone or tablet"
            case .sparePhone: return "Spare phone"
            case .browser: return "Browser"
            }
        }

        var icon: String {
            switch self {
            case .computer: return "desktopcomputer"
            case .homeBox: return "server.rack"
            case .phone: return "iphone"
            case .sparePhone: return "iphone.gen2"
            case .browser: return "globe"
            }
        }

        /// One line under the name on the device's page.
        var blurb: String {
            switch self {
            case .computer, .homeBox: return "Keeps everything, always on. Copies both ways."
            case .phone: return "Another phone or tablet of yours."
            case .sparePhone: return "An old phone on a charger. Keeps your new posts and sends them on."
            case .browser: return "Gets your new notes while Nostr Vault is open."
            }
        }

        /// Has a copy to show ("Copied 5 min ago", Copy now).
        var copies: Bool { self != .browser }
    }

    static func kind(role: MeshDeviceRole, vaultKind: DesktopVaultKind?) -> Kind {
        switch role {
        case .mac: return vaultKind == .box ? .homeBox : .computer
        case .phone: return .phone
        case .homeVault: return .sparePhone
        case .browser: return .browser
        }
    }

    static func kind(vaultKind: DesktopVaultKind) -> Kind {
        vaultKind == .box ? .homeBox : .computer
    }

    /// One row of the page: a linked device, a desktop Vault, or both when
    /// the Vault is that device (same mesh address).
    struct Entry: Equatable, Identifiable {
        var device: MeshDevice?
        var vault: DesktopVault?

        /// The mesh address when there is one, so a row keeps its id when a
        /// web address is added; a web-only Vault goes by its own id.
        var id: String { device?.npub ?? vault?.meshNpub ?? "vault:" + (vault?.id ?? "") }

        var meshNpub: String? { device?.npub ?? vault?.meshNpub }

        /// What the copy and the send lanes call it: the mesh address, or an
        /// Archy vault's own name (ArchyPeer).
        var peer: String? { meshNpub ?? vault?.archy?.peer }

        var name: String {
            if let device, !device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return device.displayName }
            if let vault { return vault.displayName }
            return device.map { DevicesPageLogic.kind(role: $0.role, vaultKind: nil).label } ?? "Device"
        }

        var kind: Kind {
            if let device { return DevicesPageLogic.kind(role: device.role, vaultKind: vault?.kind) }
            return DevicesPageLogic.kind(vaultKind: vault?.kind ?? .mac)
        }
    }

    /// Computers first, in the Vaults' order (it sets their order in the
    /// public lists, §2.4), then everything else in the order it was added.
    /// A linked computer with no Vault follows the Vaults.
    static func entries(devices: [MeshDevice], vaults: [DesktopVault]) -> [Entry] {
        let ordered = vaults.sorted { $0.order < $1.order }
        var out: [Entry] = ordered.map { vault in
            Entry(device: vault.meshNpub.flatMap { npub in devices.first { $0.npub == npub } }, vault: vault)
        }
        let taken = Set(out.compactMap(\.meshNpub))
        let rest = devices.filter { !taken.contains($0.npub) }
        out += rest.filter { $0.role == .mac }.map { Entry(device: $0, vault: nil) }
        out += rest.filter { $0.role != .mac }.map { Entry(device: $0, vault: nil) }
        return out
    }

    /// The Vaults' new order after a drag on the page, or nil when the drag
    /// moved no Vault past another (only Vault rows set an order).
    static func vaultOrder(after moved: [Entry], before: [Entry]) -> [String]? {
        let next = moved.compactMap { $0.vault?.id }
        return next == before.compactMap({ $0.vault?.id }) ? nil : next
    }

    // MARK: Status: one wording (§2.2)

    struct Status: Equatable {
        let text: String
        let on: Bool
    }

    /// "Connected", "Copying… 40%", "Last seen 2 h ago", or "Not connected"
    /// when it has never been seen. `connected` nil: the link is off, so
    /// only an advert can say when it was last on.
    static func status(connected: Bool?, copyingPercent: Int?, copying: Bool, lastSeen: Int?, now: Int) -> Status {
        if copying {
            return Status(text: copyingPercent.map { "Copying… \($0)%" } ?? "Copying…", on: true)
        }
        if connected == true { return Status(text: "Connected", on: true) }
        if let lastSeen, lastSeen > 0 {
            let ago = MyDevicesStatus.agoText(Date(timeIntervalSince1970: TimeInterval(lastSeen)),
                                              now: Date(timeIntervalSince1970: TimeInterval(now)))
            return Status(text: "Last seen " + ago, on: false)
        }
        return Status(text: "Not connected", on: false)
    }

    /// The row's second line: the kind and the one fact that matters for it
    /// (a computer's last copy, what waits for the spare phone).
    static func detail(_ kind: Kind, copiedAt: Int?, waiting: Int?, now: Int) -> String {
        switch kind {
        case .computer, .homeBox:
            guard let copiedAt, copiedAt > 0 else { return kind.label }
            let ago = MyDevicesStatus.agoText(Date(timeIntervalSince1970: TimeInterval(copiedAt)),
                                              now: Date(timeIntervalSince1970: TimeInterval(now)))
            return "\(kind.label) · copied \(ago)"
        case .sparePhone:
            guard let waiting else { return kind.label }
            return "\(kind.label) · \(waiting) waiting"
        case .phone, .browser:
            return kind.label
        }
    }

    /// The copy line on a device's page: "Up to date · copied 5 min ago".
    static func copyLine(_ row: MeshSyncStatus.Row?) -> String? {
        guard let row else { return nil }
        let last = row.lastLine.replacingOccurrences(of: "Last synced", with: "copied")
            .replacingOccurrences(of: "Never synced", with: "not copied yet")
        let state = row.stateLine.replacingOccurrences(of: "Syncing", with: "Copying")
            .replacingOccurrences(of: "Waiting to sync", with: "Waiting to copy")
            .replacingOccurrences(of: "The last sync didn't finish.", with: "The last copy didn't finish.")
        return "\(state) · \(last)"
    }

    /// A phone that copies from this one, not this one from it: what its page
    /// says, before Copy now and after its answer.
    enum Asked: Equatable { case no, asking, asked, notCopying, unreachable }

    static func askLine(_ asked: Asked, name: String) -> String {
        switch asked {
        case .no: return "\(name) copies from this device on its own every 15 minutes, while Nostr Vault is open on both."
        case .asking: return "Asking \(name)…"
        case .asked: return "\(name) is copying now."
        case .notCopying: return "\(name) hasn't finished its first copy from this device. Open Nostr Vault on it."
        case .unreachable: return "Couldn't reach \(name). Make sure it's on and Nostr Vault is open."
        }
    }

    /// The line under More options › Connect to my devices, in plain words.
    static func linkLine(enabled: Bool, running: Bool, starting: Bool, connected: Int, total: Int, blocked: Bool) -> String {
        guard enabled else { return "Off: your devices can't reach this one" }
        if starting && !running { return "Starting…" }
        guard total > 0 else { return "On · no devices yet" }
        guard running else { return "On · starts when needed" }
        if blocked { return "On · this network blocks the connection" }
        return "On · \(connected) of \(total) connected"
    }

    /// What Remove says it will do, per kind.
    static func removeFooter(_ kind: Kind) -> String {
        switch kind {
        case .computer, .homeBox: return "This device stops copying with it. Anything already on it stays there."
        case .sparePhone: return "New posts stop going to it. Anything already on it stays there."
        case .browser: return "Your notes stop going to the page. Anything already on it stays there."
        case .phone: return "It leaves your list. Anything already on it stays there."
        }
    }
}

/// Logen's three open questions (§6) answered with Tidy's defaults, in one
/// place so a different answer is one line.
enum DevicesPageDefaults {
    /// Q1: what Nostr Vault calls the FIPS Node app.
    static let helperAppName = "Vault Link"
    /// Q2: the link switch lives in More options and turns on by itself
    /// with the first device.
    static let linkSwitchInMoreOptions = true
    /// Q3: the "Get Vault Link" card is built but hidden.
    static let showHelperCard = false
}

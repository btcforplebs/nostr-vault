import Foundation

/// Words the Desktop Vaults screens share.
enum DesktopVaultText {
    static func icon(_ kind: DesktopVaultKind) -> String {
        switch kind {
        case .mac: return "desktopcomputer"
        case .linux: return "server.rack"
        case .box: return "shippingbox"
        }
    }

    static func kindLabel(_ kind: DesktopVaultKind) -> String {
        switch kind {
        case .mac: return "Mac"
        case .linux: return "Linux computer"
        case .box: return "Home box"
        }
    }

    /// §2.2 rule 1: what an HTTPS-only Vault holds.
    static let webOnlyNote = "Over the web it holds your public posts, photos and messages. Drafts and private files need it added with two scans."
}

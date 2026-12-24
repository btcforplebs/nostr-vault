import Foundation

/// One site the reader saved in the in-app browser: a name they chose and
/// the exact address. Only `.fips` sites (any port) and http(s) pages can be
/// one. Android: ui/screens/browser/SavedSite.kt.
struct SavedSite: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    /// As `address(for:)` writes it: `http://<npub>.fips:<port>/…` or http(s).
    let address: String

    init(id: UUID = UUID(), name: String, address: String) {
        self.id = id
        self.name = name
        self.address = address
    }

    var url: URL? { URL(string: address) }

    /// Read over the mesh, not the internet.
    var isMesh: Bool { FipsURL.isFipsHost(url?.host) }

    // MARK: - Address

    static let maxAddressLength = 8192

    /// The address `url` is saved under, or nil when it can't be saved: any
    /// other scheme, a `.fips` name that isn't an npub, or no host. A name
    /// and password in the URL are left out, so none is kept on disk.
    static func address(for url: URL) -> String? {
        let page: URL
        switch FipsURL.route(url, inApp: true) {
        case .mesh(let viewer):
            guard let site = FipsURL.siteURL(forViewer: viewer) else { return nil }
            page = site
        case .web(let web): page = web
        case .refusedFips, .system: return nil
        }
        guard var parts = URLComponents(url: page, resolvingAgainstBaseURL: false),
              let host = parts.encodedHost, !host.isEmpty else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.encodedHost = host.lowercased()
        parts.user = nil
        parts.password = nil
        if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard let text = parts.url?.absoluteString, text.count <= maxAddressLength else { return nil }
        return text
    }

    /// The address as the list shows it. It starts with the host, so a long
    /// path is what gets cut off, and an npub is shortened to keep the port
    /// in view. A plain http web page keeps its `http://`.
    var shownAddress: String {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return address }
        if let npub = FipsURL.npub(inFipsHost: url.host) {
            let rest = address.dropFirst("http://\(npub).fips".count)
            return "\(npub.prefix(10))…\(npub.suffix(6)).fips" + (rest == "/" ? "" : rest)
        }
        let shown = parts.scheme == "https" ? String(address.dropFirst("https://".count)) : address
        return parts.percentEncodedPath == "/" && parts.query == nil && parts.fragment == nil
            ? String(shown.dropLast()) : shown
    }

    // MARK: - Name

    static let maxNameLength = 100

    /// One line of readable text. The page picks its own title, so line
    /// breaks, control characters and marks that turn text around go.
    static func cleanName(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(maxNameLength * 8) {
            switch scalar.value {
            case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C: continue
            default: scalars.append(CharacterSet.controlCharacters.contains(scalar)
                && scalar.properties.generalCategory == .control ? " " : scalar)
            }
        }
        let words = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let name = String(words.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        let seen = name.unicodeScalars.contains { !$0.properties.isDefaultIgnorableCodePoint }
        return seen ? name : ""
    }

    /// What the name field starts with: the page's title, else its host.
    /// The browser's own pages ("Can't reach this site") are not a title.
    static func suggestedName(title: String?, address: String) -> String {
        let title = cleanName(title ?? "")
        if !title.isEmpty, !FipsSchemeHandler.ownTitles.contains(title) { return title }
        return fallbackName(address: address)
    }

    static func fallbackName(address: String) -> String {
        guard let host = URL(string: address)?.host else { return address }
        if let npub = FipsURL.npub(inFipsHost: host) { return "\(npub.prefix(10))…\(npub.suffix(6)).fips" }
        return host
    }
}

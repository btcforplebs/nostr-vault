import Foundation

/// Reads a `.fips` link's preview, once, because the reader tapped its card.
/// Nothing here runs by itself: a visit shows the site's owner this device's
/// FIPS address, so a card asks for a tap first (`FipsPreviewStore.load`).
///
/// The way there is the mesh browser's way through FIPS Node, and no other
/// (`FipsSchemeHandler`): FIPS Node has proved itself, its DNS answered the
/// name with the address the npub itself derives, and the request goes to that
/// address with the site's name in `Host`. Nostr Vault's built-in node is
/// never started for a preview. `PrivateHostGuard` keeps refusing `.fips` for
/// every other link.
///
/// Only an npub's own site on port 80 is read. A redirect and the picture
/// must stay on that same site. No cookies, no sign-in, no proxy.
/// Android twin: the `.fips` card beside LinkPreviewCard.kt.
struct FipsLinkPreview: Sendable {
    enum Page: Equatable {
        /// `picture` is on the same site, or nil.
        case found(LinkPreviewMetadata, picture: URL?)
        /// The site answered, with nothing a card could show.
        case noPreview
        case unreachable
        /// FIPS Node can't carry it now, in the browser's words ("Turn on FIPS Node").
        case nodeOff(String)
    }

    /// "Load Link Previews". Asked before every request.
    var enabled: @Sendable () -> Bool
    /// Why FIPS Node can't carry a request now, or nil when it can. Asked
    /// before every request: it can be turned off meanwhile.
    var nodeBlock: @Sendable () async -> String?
    /// The system's IPv6 answers for an npub's `.fips` name.
    var lookUp: @Sendable (String) async -> [String] = { await MeshPortRoute.lookUp(npub: $0) }
    /// The request for a viewer URL at the site's address. Tests point it at a local server.
    var request: @Sendable (URL, String) -> URLRequest? = {
        FipsSchemeHandler.portRequest(for: $0, address: $1, method: "GET")
    }

    /// The same limits as any other link's preview (`LinkPreviewService`, `PeerCheckedImageFetch`).
    static let maxPageBytes = 50_000
    static let maxPictureBytes = 5_000_000
    var quietTimeout: TimeInterval = 10
    var requestDeadline: TimeInterval = 15
    /// The page, or the picture, with every redirect and every ask again.
    var wholeDeadline: TimeInterval { requestDeadline * 2 }
    static let maxRedirects = 5
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// The viewer URL of a `.fips` link that can have a preview: a real npub's
    /// site, on port 80. Nil for every other link.
    static func site(for url: URL) -> URL? {
        guard FipsURL.isFipsHost(url.host), let viewer = FipsURL.viewerURL(forSite: url),
              FipsURL.port(inViewer: viewer) == FipsURL.meshPort, let npub = FipsURL.npub(inViewer: viewer),
              FipsNodeRouteLogic.fipsAddress(npub: npub) != nil,
              var parts = URLComponents(url: viewer, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        return parts.url
    }

    /// What the card says while FIPS Node can't carry a request: the mesh
    /// browser's own words, and "Turn on FIPS Node" when it isn't installed
    /// (the built-in node is no way for a preview). Nil when it can.
    @MainActor
    static func block(for presence: FipsNodePresence) async -> String? {
        switch await MeshPageRoute.onPhone(paired: false, port: FipsURL.meshPort, node: { presence }, appOpen: { true }) {
        case .fipsNode: return nil
        case .blocked(let why): return FipsSchemeHandler.MeshPage(why).title
        case .builtIn: return FipsSchemeHandler.MeshPage.turnOnNode.title
        }
    }

    func page(for url: URL) async -> Page {
        guard let site = Self.site(for: url) else { return .unreachable }
        switch await read(site, accept: "text/html", limit: Self.maxPageBytes, keepsPrefix: true) {
        case .blocked(let why): return .nodeOff(why)
        case .noAnswer: return .unreachable
        case .leftSite: return .noPreview
        case .answer(let reply, let from):
            guard (200..<300).contains(reply.status), reply.contentType.lowercased().contains("text/html"),
                  let html = Self.text(reply.data), let source = FipsURL.siteURL(forViewer: from),
                  let tags = LinkPreviewTags.parse(html, sourceURL: source),
                  let title = tags.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
            else { return .noPreview }
            let picture = tags.imageURL.flatMap(Self.site(for:)).flatMap { FipsURL.sameSite($0, site) ? $0 : nil }
            // No `imageURL`: nothing that draws this may load a picture by itself.
            return .found(LinkPreviewMetadata(url: url, title: title, description: tags.description,
                                              imageURL: nil, siteName: tags.siteName), picture: picture)
        }
    }

    /// The bytes of a picture `page(for:)` named, or nil.
    func picture(at viewer: URL) async -> Data? {
        guard case .answer(let reply, _) = await read(viewer, accept: "image/*,*/*;q=0.8",
                                                      limit: Self.maxPictureBytes, keepsPrefix: false),
              (200..<300).contains(reply.status), !reply.data.isEmpty else { return nil }
        return reply.data
    }

    // MARK: - One read, with its redirects

    private enum Read {
        case answer(FipsPreviewFetch.Reply, from: URL)
        case blocked(String)
        case noAnswer
        /// It redirects to another site, or over and over.
        case leftSite
    }

    private func read(_ site: URL, accept: String, limit: Int, keepsPrefix: Bool) async -> Read {
        guard let npub = FipsURL.npub(inViewer: site) else { return .noAnswer }
        let start = Date()
        var target = site
        var redirects = 0
        while !Task.isCancelled {
            guard enabled() else { return .noAnswer }
            if let why = await nodeBlock() { return .blocked(why) }
            let address = MeshPortRoute.verifiedAddress(npub: npub, answers: await lookUp(npub))
            let left = wholeDeadline - Date().timeIntervalSince(start)
            guard left > 0, !Task.isCancelled, enabled() else { return .noAnswer }
            var reply: FipsPreviewFetch.Reply?
            if let address, var ask = request(target, address) {
                ask.timeoutInterval = quietTimeout
                ask.httpShouldHandleCookies = false
                ask.setValue(accept, forHTTPHeaderField: "Accept")
                ask.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                reply = await FipsPreviewFetch.get(ask, limit: limit, keepsPrefix: keepsPrefix,
                                                   deadline: min(requestDeadline, left))
            }
            guard let reply else {
                // The first ask of a site often resets while the mesh finds
                // the way (`MeshSiteRetry`): ask again for a while.
                guard Date().timeIntervalSince(start) + MeshSiteRetry.pause < requestDeadline else { return .noAnswer }
                try? await Task.sleep(nanoseconds: UInt64(MeshSiteRetry.pause * 1_000_000_000))
                continue
            }
            guard (300...399).contains(reply.status), let location = reply.location else {
                return .answer(reply, from: target)
            }
            redirects += 1
            guard redirects <= Self.maxRedirects, let next = FipsURL.redirectTarget(location, from: target),
                  FipsURL.sameSite(next, site) else { return .leftSite }
            target = next
        }
        return .noAnswer
    }

    /// The page as text. The cut at `maxPageBytes` can fall inside a letter.
    static func text(_ data: Data) -> String? {
        for cut in 0...min(3, data.count) {
            if let text = String(data: data.dropLast(cut), encoding: .utf8) { return text }
        }
        return String(data: data, encoding: .isoLatin1)
    }
}

/// One GET that follows no redirect, keeps no cookie or cache, and stops at
/// its byte limit.
final class FipsPreviewFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Reply: Equatable {
        var status: Int
        var contentType = ""
        var location: String?
        var data = Data()
    }

    private let limit: Int
    /// Over the limit: a page keeps what it has, a picture is nothing.
    private let keepsPrefix: Bool
    private let lock = NSLock()
    private var reply: Reply?
    /// The answer is complete as it is: the cancel that ends it is no error.
    private var enough = false
    private var continuation: CheckedContinuation<Reply?, Never>?

    private init(limit: Int, keepsPrefix: Bool) {
        self.limit = limit
        self.keepsPrefix = keepsPrefix
    }

    /// Nil when no whole answer came: no connection, a reset, a timeout, or cancelled.
    static func get(_ request: URLRequest, limit: Int, keepsPrefix: Bool, deadline: TimeInterval) async -> Reply? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval
        config.timeoutIntervalForResource = deadline
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        let fetch = FipsPreviewFetch(limit: limit, keepsPrefix: keepsPrefix)
        let session = URLSession(configuration: config, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                fetch.lock.withLock { fetch.continuation = continuation }
                // A task cancelled before this still ends, with an error.
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let goesOn = lock.withLock { () -> Bool in
            reply = Reply(status: http.statusCode, contentType: type, location: http.value(forHTTPHeaderField: "Location"))
            // The status or the type already says there is nothing to read.
            let wanted = (200..<300).contains(http.statusCode)
                && (keepsPrefix ? type.lowercased().contains("text/html") : http.expectedContentLength <= Int64(limit))
            enough = !wanted
            return wanted
        }
        completionHandler(goesOn ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let full = lock.withLock { () -> Bool in
            guard !enough, let have = reply?.data.count else { return true }
            let room = limit - have
            if chunk.count > room {
                enough = true
                if keepsPrefix { reply?.data.append(chunk.prefix(room)) } else { reply?.data = Data() }
                return true
            }
            reply?.data.append(chunk)
            return false
        }
        if full { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (answer, waiting) = lock.withLock { () -> (Reply?, CheckedContinuation<Reply?, Never>?) in
            defer { continuation = nil }
            return (error == nil || enough ? reply : nil, continuation)
        }
        waiting?.resume(returning: answer)
    }
}

import Foundation
import WebKit

/// Serves `nvfips://<npub>/<path>` for the in-app browser: every request,
/// the page and its subresources, is read over the mesh with the site's own
/// name in `Host`, and streamed back as it arrives. `MeshPageRoute` picks the
/// way, live in FipsSchemeHandler+Live:
/// - FIPS Node's tunnel, any port, from the site's own fd address
///   (`MeshPortRoute`);
/// - the built-in node's door, one per npub and port (`NvFipsIngressPort`;
///   read-anyone through the seeds, mesh key only). The port is the page's
///   own, checked against the page on screen, so a page opens no other. On iPhone only for My Devices, or
///   when FIPS Node isn't installed; one that is off is said on the page.
///
/// The door path never touches DNS; the tunnel path runs only after FIPS
/// Node proved itself (`FipsNodeLink`). Each page is capped in bytes, each request in
/// time. A mesh that is up but has no tree parent yet is waited for (with
/// "Waiting for the mesh…" in the bar) and then reported on the page as
/// "mesh not ready", instead of a run of silent resets.
@MainActor
final class FipsSchemeHandler: NSObject, WKURLSchemeHandler {
    /// One ask for the door to an npub's port. Live: FipsMeshService / MacFipsMeshService.
    typealias Ingress = @MainActor (String, Int) async -> MeshSiteIngress
    /// How this npub's pages on this port are read now. Live: `liveRoute`.
    /// Asked before every try and never kept: FIPS Node can be installed or
    /// turned off while a page loads.
    typealias Route = @MainActor (String, Int) async -> MeshPageRoute
    /// The system's IPv6 answers for an npub's `.fips` name. Live: `MeshPortRoute.lookUp`.
    typealias Lookup = (String) async -> [String]

    /// All of one page's responses together, so a site can't fill memory.
    static let pageByteCap = 48 << 20
    /// A quiet site gives up like a slow server, but only after the mesh
    /// could have found it (MeshSiteRetry).
    static let requestTimeout = MeshSiteRetry.requestTimeout
    /// How long a page waits for the engine to find its tree parent.
    static let treeWait: TimeInterval = 45
    private static let treePoll: UInt64 = 3_000_000_000
    private static let maxRedirects = 5

    private let ingress: Ingress
    /// "Waiting for the mesh…" while a page waits for the tree; nil when done.
    var onStatus: ((String?) -> Void)?
    /// A FIPS Node with another key answered: the reader may trust the new one.
    var onOtherNode: (() -> Void)?

    private var loads: [ObjectIdentifier: MeshLoad] = [:]
    /// The door of each site (npub and port) read so far.
    private var bases: [Site: URL] = [:]
    private struct Site: Hashable {
        let npub: String
        let port: Int
    }
    /// Each npub's fd address, once FIPS Node's DNS has answered it.
    private var addresses: [String: String] = [:]
    private let lookUp: Lookup
    private var pageBytes = 0

    private let route: Route
    /// The request through FIPS Node. Tests point it at a local server.
    var tunnelRequest: (URL, String, String) -> URLRequest? = {
        FipsSchemeHandler.portRequest(for: $0, address: $1, method: $2)
    }

    init(ingress: @escaping Ingress, route: @escaping Route,
         lookUp: @escaping Lookup = { await MeshPortRoute.lookUp(npub: $0) }) {
        self.ingress = ingress
        self.route = route
        self.lookUp = lookUp
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let load = MeshLoad(task: task)
        loads[ObjectIdentifier(task)] = load
        Task { await run(load) }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        loads.removeValue(forKey: ObjectIdentifier(task))?.stop()
    }

    // MARK: - One request

    private func run(_ load: MeshLoad) async {
        guard let url = load.task.request.url, let npub = FipsURL.npub(inViewer: url) else {
            return finish(load, page: .refused)
        }
        // Only a mesh page reads its own site (npub and port): an internet
        // page that embeds `nvfips://` must not start the engine or dial npubs
        // by itself, and a site must not read another port of its node.
        guard let main = load.task.request.mainDocumentURL, FipsURL.sameSite(main, url) else {
            return fail(load, URLError(.noPermissionsToReadFile))
        }
        let site = Site(npub: npub, port: FipsURL.port(inViewer: url))
        let isMain = main == url
        if isMain { pageBytes = 0 }
        let method = load.task.request.httpMethod?.uppercased() ?? "GET"
        guard method == "GET" || method == "HEAD" else {
            // Reading only: a form post has nowhere honest to go.
            return finish(load, status: 405, html: Self.page(.readOnly, url: url))
        }

        // "Still reaching this site…" lasts until the page is answered.
        defer { if isMain { onStatus?(nil) } }
        var target = url
        var redirects = 0
        // A cold route resets the first asks: ask again until MeshSiteRetry.window.
        let firstAsk = Date()
        while redirects <= Self.maxRedirects {
            let way = await route(npub, site.port)
            guard load.isActive else { return }
            if case .blocked(let why) = way {
                if isMain, why == .otherFipsNode { onOtherNode?() }
                return isMain ? finish(load, page: MeshPage(why)) : fail(load, URLError(.cannotConnectToHost))
            }
            var request: URLRequest
            if way == .fipsNode {
                // FIPS Node's tunnel, to the site's fd address.
                guard let address = await address(for: npub) else {
                    guard load.isActive else { return }
                    if MeshSiteRetry.shouldRetry(startedAt: firstAsk, now: Date()) {
                        if isMain { onStatus?("Still reaching this site…") }
                        try? await Task.sleep(nanoseconds: UInt64(MeshSiteRetry.pause * 1_000_000_000))
                        guard load.isActive else { return }
                        continue
                    }
                    return isMain ? finish(load, page: .unreachable) : fail(load, URLError(.cannotFindHost))
                }
                guard load.isActive else { return }
                guard let portRequest = tunnelRequest(target, address, method) else {
                    return finish(load, page: .refused)
                }
                request = portRequest
            } else {
                let base: URL
                switch await door(for: site, load: load, isMain: isMain) {
                case .open(let url): base = url
                case .moved: continue
                case .ended: return
                }
                guard let doorRequest = Self.request(for: target, base: base, doorPort: site.port, method: method) else {
                    return finish(load, page: .refused)
                }
                request = doorRequest
            }
            // Another port: at most one connection, which URLSession alone won't promise.
            var once: MeshOnceDoor?
            if !MeshPageRules.mayRepeat(target) {
                guard let door = request.url.flatMap(MeshOnceDoor.init(target:)),
                      let through = await door.open(for: request) else {
                    return isMain ? finish(load, page: .failed) : fail(load, URLError(.cannotConnectToHost))
                }
                once = door
                request = through
            }
            defer { once?.close() }
            let reply = await load.fetch(request, pageBudget: Self.pageByteCap - pageBytes) { [weak self] count in
                self?.pageBytes += count
            }
            guard load.isActive else { return }
            switch reply {
            case .done:
                return finish(load)
            case .redirect(let location):
                guard let next = FipsURL.redirectTarget(location, from: target) else {
                    return finish(load, page: .refused)
                }
                if isMain {
                    // The page itself moves: let WebKit navigate, so the
                    // address bar and history follow. Another mesh site
                    // (npub or port) or the internet is a link to tap, which
                    // the navigation rules then ask about.
                    let html: String
                    if FipsURL.sameSite(next, url) {
                        html = Self.redirectPage(to: next)
                    } else if FipsURL.npub(inViewer: next) != nil {
                        html = Self.otherSitePage(to: next)
                    } else {
                        html = Self.leavePage(to: next)
                    }
                    return finish(load, status: 200, html: html)
                }
                // The answer reaches the page as its own (`url`), so another
                // port on the same node is refused like another npub.
                guard FipsURL.sameSite(next, url) else {
                    return fail(load, URLError(.redirectToNonExistentLocation))
                }
                target = next
                redirects += 1
            case .unreachable, .neverLeft:
                // The door may be stale (the tree moved): ask afresh next time.
                bases[site] = nil
                addresses[npub] = nil
                // Shut the door before asking what it sent: a connection
                // still opening could send during the pause.
                var sent = await once?.finish() ?? false
                // `once` connects to the engine's door at once, so to it the
                // request is always sent. The door knows whether it left.
                if case .neverLeft = reply { sent = false }
                guard load.isActive else { return }
                if MeshPageRules.mayAskAgain(target, sent: sent),
                   MeshSiteRetry.shouldRetry(startedAt: firstAsk, now: Date()) {
                    if isMain { onStatus?("Still reaching this site…") }
                    try? await Task.sleep(nanoseconds: UInt64(MeshSiteRetry.pause * 1_000_000_000))
                    guard load.isActive else { return }
                    continue
                }
                return isMain ? finish(load, page: .unreachable)
                    : fail(load, URLError(.cannotConnectToHost))
            case .tooBig:
                return isMain ? finish(load, page: .tooBig) : fail(load, URLError(.dataLengthExceedsMaximum))
            case .failedMidway(let error):
                return fail(load, error)
            }
        }
        fail(load, URLError(.httpTooManyRedirects))
    }

    private enum Door {
        case open(URL)
        /// The built-in node isn't the way any more: ask for the route again.
        case moved
        /// The page was answered (an error page) or the load stopped.
        case ended
    }

    /// The door to `site`, waiting out a mesh that has no tree parent yet.
    private func door(for site: Site, load: MeshLoad, isMain: Bool) async -> Door {
        if let base = bases[site] { return .open(base) }
        func moved() async -> Bool { await route(site.npub, site.port) != .builtIn }
        let deadline = Date().addingTimeInterval(Self.treeWait)
        var reply = await ingress(site.npub, site.port)
        var waited = false
        while reply.isWaiting, load.isActive, Date() < deadline {
            waited = true
            onStatus?("Waiting for the mesh…")
            try? await Task.sleep(nanoseconds: Self.treePoll)
            guard load.isActive else { break }
            if await moved() { return .moved }
            reply = await ingress(site.npub, site.port)
        }
        // A page still being retried keeps its own line (run's defer clears it).
        if waited { onStatus?(nil) }
        guard load.isActive else { return .ended }
        // Opening the door can take a while by itself.
        if await moved() { return .moved }
        guard load.isActive else { return .ended }
        if let base = reply.url {
            bases[site] = base
            return .open(base)
        }
        let page = MeshPage(reply)
        if isMain { finish(load, page: page) } else { fail(load, URLError(.notConnectedToInternet)) }
        return .ended
    }

    /// The npub's fd address, looked up through FIPS Node's DNS (which also
    /// tells the node the key to route to) and checked against the address
    /// the npub derives. Nil when the lookup failed or answered anything else.
    private func address(for npub: String) async -> String? {
        if let known = addresses[npub] { return known }
        let answers = await lookUp(npub)
        guard let address = MeshPortRoute.verifiedAddress(npub: npub, answers: answers) else {
            // print reaches relay.log, the file pulled off a device.
            print("FipsSchemeHandler: \(npub.prefix(12))….fips lookup gave \(answers.count) answer(s), none its own fd address")
            return nil
        }
        addresses[npub] = address
        return address
    }

    nonisolated static func request(for viewer: URL, base: URL, doorPort: Int = FipsURL.meshPort, method: String) -> URLRequest? {
        guard let door = FipsURL.ingressURL(base: base, doorPort: doorPort, forViewer: viewer),
              let host = FipsURL.hostHeader(forViewer: viewer) else { return nil }
        var request = URLRequest(url: door, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        request.httpMethod = method
        // The site's own name, as a browser on a FIPS daemon sends it; the
        // door passes Host through (fips-v2 stack.rs `check_head`).
        request.setValue(host, forHTTPHeaderField: "Host")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        // Only to the engine's own door, which takes it out again.
        if !MeshPageRules.mayRepeat(viewer), !FipsNodeRouteLogic.isFipsNodeBase(base) {
            request.setValue(UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                             forHTTPHeaderField: MeshSiteIngress.attemptHeader)
        }
        return request
    }

    /// A request through FIPS Node: to the site's fd address on its port,
    /// with the site's own name (and port) in `Host`, as a browser sends it.
    nonisolated static func portRequest(for viewer: URL, address: String, method: String) -> URLRequest? {
        guard let url = MeshPortRoute.requestURL(forViewer: viewer, address: address),
              let host = FipsURL.hostHeader(forViewer: viewer) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        request.httpMethod = method
        request.setValue(host, forHTTPHeaderField: "Host")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return request
    }

    // MARK: - Answers

    private func finish(_ load: MeshLoad) {
        guard loads.removeValue(forKey: ObjectIdentifier(load.task)) != nil else { return }
        load.task.didFinish()
    }

    private func finish(_ load: MeshLoad, page: MeshPage) {
        finish(load, status: 200, html: Self.page(page, url: load.task.request.url))
    }

    private func finish(_ load: MeshLoad, status: Int, html: String) {
        guard loads.removeValue(forKey: ObjectIdentifier(load.task)) != nil,
              let url = load.task.request.url else { return }
        let body = Data(html.utf8)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Length": "\(body.count)",
            "Cache-Control": "no-store",
        ])!
        load.task.didReceive(response)
        load.task.didReceive(body)
        load.task.didFinish()
    }

    private func fail(_ load: MeshLoad, _ error: Error) {
        guard loads.removeValue(forKey: ObjectIdentifier(load.task)) != nil else { return }
        load.task.didFailWithError(error)
    }

    // MARK: - Pages the browser writes

    /// Titles of the pages below, which are never a site's own.
    nonisolated static let ownTitles = Set(MeshPage.allCases.map(\.title) + ["Leaves the mesh", "Another mesh site"])

    enum MeshPage: Equatable, CaseIterable {
        case meshOff, engineOff, noSeeds, notReady, failed, unreachable, refused, tooBig, readOnly
        case turnOnNode, nodeStarting, updateNode, otherNode, typeAddress

        init(_ why: MeshPageBlock) {
            switch why {
            case .turnOnFipsNode: self = .turnOnNode
            case .fipsNodeStarting: self = .nodeStarting
            case .updateFipsNode: self = .updateNode
            case .otherFipsNode: self = .otherNode
            case .appNotOpen: self = .failed
            }
        }

        init(_ reply: MeshSiteIngress) {
            switch reply {
            case .meshOff: self = .meshOff
            case .engineOff: self = .engineOff
            case .noSeeds: self = .noSeeds
            case .notReady: self = .notReady
            case .failed, .ready: self = .failed
            }
        }

        var title: String {
            switch self {
            case .meshOff: return "The mesh is off"
            case .engineOff: return "The mesh isn't running"
            case .noSeeds: return "No middle server"
            case .notReady: return "Mesh not ready"
            case .failed: return "The mesh didn't open"
            case .unreachable: return "Can't reach this site"
            case .refused: return "This address can't open here"
            case .tooBig: return "This page is too big"
            case .readOnly: return "Reading only"
            case .turnOnNode: return "Turn on FIPS Node"
            case .nodeStarting: return "FIPS Node is starting"
            case .updateNode: return "Update FIPS Node"
            case .otherNode: return "This isn't your FIPS Node"
            case .typeAddress: return "Type this address to open it"
            }
        }

        var detail: String {
            switch self {
            case .meshOff:
                return "Turn it on in Settings → Mesh to open .fips sites."
            case .engineOff:
                return "The mesh didn't start on this Mac. Turn it off and on again in Settings → Mesh, then try again."
            case .noSeeds:
                return "The middle server is set to None, so this device has no way to reach sites outside your own devices. Choose a middle server in Settings → Mesh → Advanced."
            case .notReady:
                return "The mesh is still finding its way onto the network. Try again in a moment."
            case .failed:
                return "Something stopped the mesh from opening a connection. Try again in a moment."
            case .unreachable:
                return "The site didn't answer over the mesh. It may be offline, or not on the same mesh as this device."
            case .refused:
                return "Only addresses in the form npub….fips open here, on any port. They are read over the mesh and never go to the internet."
            case .tooBig:
                return "It went past what one page may load over the mesh."
            case .readOnly:
                return ".fips sites open for reading here; forms that send data can't be used."
            case .turnOnNode:
                return "FIPS Node is installed but off. Open the FIPS Node app, turn it on, then try again."
            case .nodeStarting:
                return "FIPS Node is on, but its connection isn't up yet. Try again in a moment."
            case .updateNode:
                return "This FIPS Node is too old for Nostr Vault to check. Update the FIPS Node app, then try again."
            case .otherNode:
                return "A different FIPS Node key answered than the one Nostr Vault knows. If you reset or reinstalled FIPS Node, try again and trust the new one."
            case .typeAddress:
                return "This is one of your own devices, on a port other than 80. Links can't open it. Type the address in the bar above."
            }
        }

        var retries: Bool { [.engineOff, .notReady, .failed, .unreachable,
                                   .turnOnNode, .nodeStarting, .updateNode, .otherNode].contains(self) }
    }

    nonisolated static func page(_ page: MeshPage, url: URL?) -> String {
        let shown = url.flatMap(FipsURL.siteURL(forViewer:))?.absoluteString ?? url?.absoluteString ?? ""
        let again = FipsURL.htmlEscaped(url?.absoluteString ?? "")
        let retry = page.retries ? #"<p><a class="b" href="\#(again)">Try again</a></p>"# : ""
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(FipsURL.htmlEscaped(page.title))</title>
        <style>
        :root{color-scheme:dark}
        body{font:17px -apple-system,system-ui,sans-serif;background:#111;color:#eee;margin:0;
        display:flex;min-height:100vh;align-items:center;justify-content:center;text-align:center}
        main{max-width:30em;padding:2em}
        h1{font-size:1.3em;margin:0 0 .6em}
        p{color:#aaa;line-height:1.45}
        code{color:#777;font-size:.8em;word-break:break-all}
        .b{display:inline-block;margin-top:.6em;padding:.55em 1.2em;border-radius:999px;background:#2a2a2e;color:#fff;text-decoration:none}
        </style></head><body><main>
        <h1>\(FipsURL.htmlEscaped(page.title))</h1>
        <p>\(FipsURL.htmlEscaped(page.detail))</p>
        \(retry)
        <p><code>\(FipsURL.htmlEscaped(shown))</code></p>
        </main></body></html>
        """
    }

    /// A mesh page that redirects to the internet: said, not followed. Its
    /// link is a tap like any other, so it asks before leaving the mesh.
    nonisolated static func leavePage(to url: URL) -> String {
        tapPage(title: "Leaves the mesh", heading: "This page sends you to \(url.host ?? url.absoluteString)",
                detail: "That's on the internet, not the mesh: the site would see your IP address.",
                button: "Open on the web", href: url, shown: url.absoluteString)
    }

    /// A mesh page that redirects to another mesh site (npub or port): said, not followed.
    nonisolated static func otherSitePage(to viewer: URL) -> String {
        let site = FipsURL.siteURL(forViewer: viewer)?.absoluteString ?? viewer.absoluteString
        return tapPage(title: "Another mesh site", heading: "This page sends you to another mesh site",
                       detail: "The site it opens will see this device's mesh key.",
                       button: "Open site", href: viewer, shown: site)
    }

    nonisolated private static func tapPage(title: String, heading: String, detail: String,
                                            button: String, href: URL, shown: String) -> String {
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(FipsURL.htmlEscaped(title))</title>
        <style>
        :root{color-scheme:dark}
        body{font:17px -apple-system,system-ui,sans-serif;background:#111;color:#eee;margin:0;
        display:flex;min-height:100vh;align-items:center;justify-content:center;text-align:center}
        main{max-width:30em;padding:2em}
        h1{font-size:1.3em;margin:0 0 .6em}
        p{color:#aaa;line-height:1.45}
        code{color:#777;font-size:.8em;word-break:break-all}
        .b{display:inline-block;margin-top:.6em;padding:.55em 1.2em;border-radius:999px;background:#2a2a2e;color:#fff;text-decoration:none}
        </style></head><body><main>
        <h1>\(FipsURL.htmlEscaped(heading))</h1>
        <p>\(FipsURL.htmlEscaped(detail))</p>
        <p><a class="b" href="\(FipsURL.htmlEscaped(href.absoluteString))">\(FipsURL.htmlEscaped(button))</a></p>
        <p><code>\(FipsURL.htmlEscaped(shown))</code></p>
        </main></body></html>
        """
    }

    nonisolated static func redirectPage(to url: URL) -> String {
        let target = FipsURL.htmlEscaped(url.absoluteString)
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="refresh" content="0;url=\(target)"></head>
        <body style="background:#111"></body></html>
        """
    }
}

/// One scheme task's fetch through the door, streamed into the task as it
/// arrives. Lives on the main thread with its handler: WebKit's task
/// methods may only be called there, and never after `stop`.
@MainActor
private final class MeshLoad: NSObject, URLSessionDataDelegate {
    enum Reply {
        case done
        case redirect(String)
        /// No byte came back: no route, a reset, a timeout.
        case unreachable
        /// The engine's door: no connection was made, the site has nothing.
        case neverLeft
        case tooBig
        /// It had begun answering, then broke.
        case failedMidway(Error)
    }

    let task: WKURLSchemeTask
    private(set) var isActive = true
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var continuation: CheckedContinuation<Reply, Never>?
    private var started = false
    private var budget = 0
    private var onBytes: ((Int) -> Void)?

    init(task: WKURLSchemeTask) {
        self.task = task
    }

    func stop() {
        isActive = false
        dataTask?.cancel()
        resume(.done)
    }

    func fetch(_ request: URLRequest, pageBudget: Int, onBytes: @escaping (Int) -> Void) async -> Reply {
        guard isActive else { return .done }
        guard pageBudget > 0 else { return .tooBig }
        budget = pageBudget
        started = false
        self.onBytes = onBytes
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = FipsSchemeHandler.requestTimeout
        config.timeoutIntervalForResource = 120
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        // Loopback only: no proxy may see the door's token.
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.session = session
        let dataTask = session.dataTask(with: request)
        self.dataTask = dataTask
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            dataTask.resume()
        }
    }

    private func resume(_ reply: Reply) {
        session?.invalidateAndCancel()
        session = nil
        dataTask = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: reply)
    }

    // MARK: URLSessionDataDelegate (on the main queue)

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // The Location is the site's: resolved against the door it would
        // lose the token. The handler maps it instead.
        completionHandler(nil)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        MainActor.assumeIsolated {
            guard isActive, let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                return
            }
            if let asked = dataTask.originalRequest, MeshSiteIngress.neverLeft(asked, http) {
                completionHandler(.cancel)
                resume(.neverLeft)
                return
            }
            if (300...399).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location") {
                completionHandler(.cancel)
                resume(.redirect(location))
                return
            }
            if http.expectedContentLength > Int64(budget) {
                completionHandler(.cancel)
                resume(.tooBig)
                return
            }
            started = true
            guard let url = task.request.url else { return completionHandler(.cancel) }
            task.didReceive(HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1",
                                            headerFields: Self.passedHeaders(http)) ?? http)
            completionHandler(.allow)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            guard isActive else { return }
            budget -= data.count
            onBytes?(data.count)
            guard budget >= 0 else {
                dataTask.cancel()
                resume(.failedMidway(URLError(.dataLengthExceedsMaximum)))
                return
            }
            task.didReceive(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task sessionTask: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            // A followed redirect cancels its own task, and that ending comes
            // in after the next request has begun: it must not end that one.
            guard session === self.session else { return }
            guard let error else { return resume(.done) }
            if (error as? URLError)?.code == .cancelled { return resume(.done) }
            resume(started ? .failedMidway(error) : .unreachable)
        }
    }

    /// The site's headers, minus what no longer holds once URLSession has
    /// decoded the body (length, encoding) or what WebKit must not obey on a
    /// page it can't verify the origin of in TLS terms (HSTS, Alt-Svc).
    nonisolated static func passedHeaders(_ response: HTTPURLResponse) -> [String: String] {
        let dropped: Set<String> = ["content-length", "content-encoding", "transfer-encoding", "connection",
                                    "keep-alive", "strict-transport-security", "alt-svc", "set-cookie"]
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String, let value = value as? String,
                  !dropped.contains(key.lowercased()) else { continue }
            headers[key] = value
        }
        return headers
    }
}

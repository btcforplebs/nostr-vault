import Foundation

/// Keeps asking a relay for older DMs, page by page, until it has nothing
/// more (`DMPageWalk`). Only then does its read count as finished.
extension DMService {
    /// One REQ of a DM read, and the walk it is a page of.
    struct ReadPage {
        let prefix: String
        /// Without `until`.
        let filter: [String: Any]
        var walk = DMPageWalk()
        var isFirst = true
    }

    /// Far more than any real inbox: only a relay that makes up messages
    /// without end gets here, and its read is then not marked as finished.
    private static let maxOlderPages = 400

    enum PageEnd { case last, asksOlder, gaveUp }

    /// EOSE for `subId`: asks for the page before it, if there may be one.
    func pageEnded(_ subId: String, client: WebSocketClient, auth: DMReadAuthLink) -> PageEnd {
        guard var page = auth.pages[subId] else { return .last }
        auth.pagesOnTheWay.remove(subId)
        let next = page.walk.ended()
        // A sign-in can send the first REQ again: it then starts afresh.
        auth.pages[subId] = page.isFirst ? ReadPage(prefix: page.prefix, filter: page.filter) : nil
        if !page.isFirst {
            auth.state.ended(subId: subId)
            client.send(text: "[\"CLOSE\",\"\(subId)\"]")
        }
        guard case .older(let until) = next, until >= (page.filter["since"] as? Int64 ?? 0) else { return .last }
        guard auth.olderPages < Self.maxOlderPages else { return .gaveUp }
        var filter = page.filter
        filter["until"] = until
        guard let older = sendReadREQ(prefix: page.prefix, filter: filter, client: client, auth: auth) else { return .gaveUp }
        page.isFirst = false
        auth.pages[older] = page
        auth.olderPages += 1
        auth.pagesOnTheWay.insert(older)
        auth.pageAskedAt = Date()
        readProgress.continues(subId, with: older)
        return .asksOlder
    }
}

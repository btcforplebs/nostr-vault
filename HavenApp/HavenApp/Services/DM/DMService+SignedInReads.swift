import Foundation
import Combine
#if os(iOS)
import UIKit
#endif

/// DM-read connections a remote signer signed in, reused by later fetches
/// (`DMSignedInReads`). Closed on an account switch, when the app goes to the
/// background and when the relay is no longer read.
extension DMService {
    /// A fetch is done with `client`: keep it when a remote signer signed it
    /// in, else close it.
    func endExternalRead(_ client: WebSocketClient, auth: DMReadAuthLink) {
        guard mayKeepSignedIn(client, auth: auth) else {
            client.disconnect()
            return
        }
        auth.endPages()
        // Its answered REQs would otherwise stay open on the relay.
        for subId in auth.state.endRead() { client.send(text: "[\"CLOSE\",\"\(subId)\"]") }
        let replaced = signedInReads.keep(auth, account: auth.account, url: auth.url)
        auth.kept = client
        if let old = replaced, old !== auth { closeSignedInRead(old) }
    }

    /// Only for a remote signer: a key in the app signs the next connection
    /// by itself.
    private func mayKeepSignedIn(_ client: WebSocketClient, auth: DMReadAuthLink) -> Bool {
        let policy = RelayAuthResponder.shared.currentPolicy
        // An account switch since the dial, even there and back: this
        // connection's frames are no longer read.
        return auth.state.isSignedIn && auth.generation == switchGeneration && client.connectionState == .connected
            && auth.account == loadedAccountPubkey
            && policy.account == auth.account && policy.canSign && !policy.signsSilently
            && !appIsInBackground
    }

    private var appIsInBackground: Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .background
        #else
        return false
        #endif
    }

    /// The kept connection to `url`, for one more read.
    func takeSignedInRead(url: String, account: String) -> (client: WebSocketClient, auth: DMReadAuthLink)? {
        guard let auth = signedInReads.take(account: account, url: url), let client = auth.kept else { return nil }
        auth.kept = nil
        guard mayKeepSignedIn(client, auth: auth) else {
            client.disconnect()
            return nil
        }
        auth.beginReuse()
        return (client, auth)
    }

    /// The socket of a kept connection died: the next fetch dials again.
    func signedInReadLost(_ client: WebSocketClient) {
        signedInReads.forget { auth in
            guard auth.kept === client else { return false }
            closeSignedInRead(auth)
            return true
        }
    }

    func closeSignedInReads() {
        signedInReads.removeAll().forEach(closeSignedInRead)
    }

    private func closeSignedInRead(_ auth: DMReadAuthLink) {
        auth.kept?.disconnect()
        auth.kept = nil
    }
}

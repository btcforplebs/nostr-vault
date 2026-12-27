import Foundation

/// The inbox's hint that a relay wants a sign-in before it hands out your
/// messages. Only for an account whose signer is asked on a tap: with the key
/// in the app the read signs in by itself, and a read-only account can't.
extension DMService {
    func signInAsked(by url: String) {
        guard RelayAuthResponder.shared.currentPolicy.canSign,
              !relaysAskingSignIn.contains(where: { RelayStatusBook.key($0) == RelayStatusBook.key(url) }) else { return }
        relaysAskingSignIn.append(url)
    }

    func signInSettled(_ url: String) {
        let key = RelayStatusBook.key(url)
        guard relaysAskingSignIn.contains(where: { RelayStatusBook.key($0) == key }) else { return }
        relaysAskingSignIn.removeAll { RelayStatusBook.key($0) == key }
    }

    /// The hint's button: what "Sign in now" on each relay's page does. The
    /// hint comes back if the signer doesn't sign.
    func signInToAskingRelays() {
        let urls = relaysAskingSignIn
        relaysAskingSignIn = []
        for url in urls { RelayAuthResponder.shared.signInNow(url) }
    }
}

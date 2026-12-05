import Foundation

/// A notification tap's wait for its line in the Vault (up to ~10 s, then
/// the note opens instead). It holds only while the person stays where the
/// tap landed: same page, same account, nothing else opened. Otherwise the
/// note reopened ~10 s later over whatever they had moved on to (V-A6).
struct VaultFocusWait<Page: Equatable> {
    let page: Page
    let account: String

    init(page: Page, account: String) {
        self.page = page
        self.account = account.lowercased()
    }

    func holds(page now: Page, account active: String, openedSomething: Bool) -> Bool {
        now == page && active.lowercased() == account && !openedSomething
    }
}

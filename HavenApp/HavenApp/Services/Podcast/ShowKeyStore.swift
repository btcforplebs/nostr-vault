import Foundation
import Security

/// Raw show nsecs in the Keychain (F4 design §2b, Tron S2/S6).
///
/// - Service `com.havenapp.showkeys`, account = `<owner>:<show>` hex
///   (`ShowKeyRules.keychainAccount`): every call names its owner, so one
///   account never lists, signs or backs up another's shows (Tron S3 #3091),
///   `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: never synced to
///   iCloud, never restored onto another phone from a device backup.
/// - iOS: the app's private group (`CredentialStore.privateGroup`), which
///   the widget and share extension don't carry. The migration moves any
///   item found elsewhere (`CredentialStore.migratedServices`).
/// - Mac: there is no private group and the app doesn't use the data
///   protection keychain, so these sit in the login keychain like the NIP-49
///   passwords. `ThisDeviceOnly` is not what protects them there; the login
///   keychain's own lock is.
///
/// A stored key is never overwritten with a different one, and nothing
/// here deletes a key except `delete(show:owner:afterExport:)`, which needs a
/// finished export first. Removing a show from the owner's list, switching
/// accounts and `CredentialStore.deleteAll` leave these alone (Tron S6).
/// Android twin: `data/podcast/ShowKeyStore.kt` in `nostrvault_credentials`.
enum ShowKeyStore {
    static var service: String { ShowKeyRules.keychainService }

    enum SaveResult: Equatable {
        case saved
        /// Already held, same key.
        case alreadyHeld
        /// A different key is held for this pubkey: refused, kept the old one.
        case conflict
        case failed(OSStatus)
    }

    static func save(nsec: String, show: String, owner: String,
                     in keychain: CredentialKeychain = SystemKeychain(),
                     privateGroup: String? = CredentialStore.privateGroup) -> SaveResult {
        let account = ShowKeyRules.keychainAccount(owner: owner, show: show)
        let data = Data(nsec.utf8)
        if let held = read(account, in: keychain, privateGroup: privateGroup) {
            return held == nsec ? .alreadyHeld : .conflict
        }
        var status = keychain.add(service: service, account: account, data: data,
                                  group: privateGroup, accessible: CredentialStore.accessible)
        if status == errSecMissingEntitlement, privateGroup != nil {
            // A build without the private group entitled: the default group
            // beats losing a key that may exist nowhere else.
            status = keychain.add(service: service, account: account, data: data,
                                  group: nil, accessible: CredentialStore.accessible)
        }
        return status == errSecSuccess ? .saved : .failed(status)
    }

    static func nsec(show: String, owner: String, in keychain: CredentialKeychain = SystemKeychain(),
                     privateGroup: String? = CredentialStore.privateGroup) -> String? {
        read(ShowKeyRules.keychainAccount(owner: owner, show: show), in: keychain, privateGroup: privateGroup)
    }

    /// Hex pubkeys of `owner`'s show keys on this device. Another account's
    /// keys stay in the Keychain but aren't listed.
    static func shows(owner: String, in keychain: CredentialKeychain = SystemKeychain()) -> [String] {
        Array(Set(keychain.items(service: service).compactMap {
            ShowKeyRules.show(fromAccount: $0.account, owner: owner)
        })).sorted()
    }

    /// The only way a show key leaves this device's Keychain: an explicit
    /// step after the user exported it (ncryptsec). `exported` false refuses.
    @discardableResult
    static func delete(show: String, owner: String, afterExport exported: Bool,
                       in keychain: CredentialKeychain = SystemKeychain()) -> Bool {
        guard exported else { return false }
        let status = keychain.delete(service: service, account: ShowKeyRules.keychainAccount(owner: owner, show: show),
                                     group: nil)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func read(_ account: String, in keychain: CredentialKeychain, privateGroup: String?) -> String? {
        var got = (data: nil as Data?, status: errSecItemNotFound)
        if let privateGroup { got = keychain.read(service: service, account: account, group: privateGroup) }
        if got.data == nil { got = keychain.read(service: service, account: account, group: nil) }
        return got.data.flatMap { String(data: $0, encoding: .utf8) }
    }
}

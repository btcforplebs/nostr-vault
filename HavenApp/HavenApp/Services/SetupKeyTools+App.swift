import Foundation

extension SetupKeyTools {
    static var app: SetupKeyTools {
        SetupKeyTools(
            password: { CredentialStore.lookUpOwnerPassword() },
            storePassword: { ConfigService.shared.storeOwnerPassword($0) },
            deletePassword: { NIP49Service.deletePasswordFromKeychain() },
            open: { try? $0.getDecryptedHexKey(password: $1) },
            encrypt: { try NIP49Service.encrypt(nsec: $0, password: $1) },
            publicKey: { hex in
                guard let pk = withCStrings([hex], { p in GetPublicKeyC(p[0]) }) else { return nil }
                defer { free(pk) }
                return String(cString: pk)
            },
            addCopy: { try ConfigService.shared.setupKeyCopies.add(npub: $0, ncryptsec: $1) },
            keepCopyPassword: { CredentialStore.store($0, account: $1) && CredentialStore.get(account: $1) == $0 },
            newPassword: { ConfigService.randomPassword() })
    }
}

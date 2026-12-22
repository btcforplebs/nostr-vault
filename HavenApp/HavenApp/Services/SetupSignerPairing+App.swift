import Foundation

extension ConfigService: SignerPairingStore {}

extension SetupSignerPairing {
    static var app: SetupSignerPairing {
        SetupSignerPairing(
            store: ConfigService.shared,
            connect: { try await NIP46Service.shared.connect(adoptSignerAccount: true) },
            closeLate: { host in
                let config = ConfigService.shared.config
                if config.activeSigningMode() != "nip46" {
                    // Nothing signs with a signer now, so nothing is connected.
                    NIP46Service.shared.disconnect()
                    NIP46Service.dropSession(signerKey: host)
                } else if config.nip46SignerPubkey != host {
                    // A newer sign-in is using another signer: leave that one.
                    NIP46Service.dropSession(signerKey: host)
                }
            })
    }
}

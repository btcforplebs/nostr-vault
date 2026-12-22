import Foundation

extension ConfigService: SignerPairingStore {}

extension SetupSignerPairing {
    static var app: SetupSignerPairing {
        SetupSignerPairing(
            store: ConfigService.shared,
            connect: {
                // Any connect still out is a try this one replaced. Waiting
                // for it, as connect() does for a link with a secret, would
                // stall this one and then let it spend this link's secret.
                NIP46Service.shared.connectTask = nil
                return try await NIP46Service.shared.connect(adoptSignerAccount: true)
            },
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

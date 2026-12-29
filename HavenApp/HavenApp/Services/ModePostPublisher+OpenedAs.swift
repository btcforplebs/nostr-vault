import Foundation

extension ModePostPublisher {
    /// Throws once another account is active than the one a form was opened
    /// as. Asked before anything is uploaded: an upload is signed by the
    /// active account too, so it would tie the two together.
    static func checkStill(_ lock: PostingAccount.Lock) throws {
        let config = ConfigService.shared.config
        guard PostingAccount.isStill(lock, active: config.activeAccountNpub, owner: config.ownerNpub) else {
            throw PublishError.accountChanged
        }
    }
}

import Foundation

/// The engine's store answer (QueryVaultC), taken over as it is: the C
/// string the engine allocated becomes the Data, and is freed when the Data
/// goes. No second buffer of the answer's size is made, so a read that lands
/// while memory is short has no copy to fail (LogePhone 132, 2026-12-17:
/// `Data(bytes:count:)` of a store answer trapped when its allocation
/// failed, during the Vault's other-account reads after a pill tap).
enum VaultStoreBytes {
    /// `ptr` must be a NUL-terminated string from `malloc` (C.CString); the
    /// returned Data owns it: the caller must not free it.
    static func take(_ ptr: UnsafeMutablePointer<CChar>) -> Data {
        Data(bytesNoCopy: UnsafeMutableRawPointer(ptr), count: strlen(ptr), deallocator: .free)
    }
}

import Foundation

/// The app's snapshot store, one folder per signed-in account. Kept out of
/// `Models/ProfileNotesSnapshot.swift` so the MediaLogic tests can build
/// that file without `ConfigService`.
extension ProfileNotesSnapshot.Store {
    static let shared = ProfileNotesSnapshot.Store(root: defaultRoot) {
        // Read and saved from the profile page, on the main thread.
        MainActor.assumeIsolated { ConfigService.shared.activeAccountHexPubkey }
    }
}

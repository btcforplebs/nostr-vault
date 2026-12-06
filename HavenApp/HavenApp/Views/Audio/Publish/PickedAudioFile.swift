import Foundation

/// A file from the picker, copied into our temp folder: the picker's link
/// is only good while scoped, and uploads run after that.
enum PickedAudioFile {
    static func copy(_ picked: URL, prefix: String) -> URL? {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString).\(picked.pathExtension)")
        do { try FileManager.default.copyItem(at: picked, to: local) } catch { return nil }
        return local
    }

    static func title(_ picked: URL) -> String { picked.deletingPathExtension().lastPathComponent }

    static func uploadMessage(_ error: Error) -> String {
        switch error as? AudioPublishService.PublishError {
        case .notAudio?: return "That file type can't be published."
        case .noServer?: return "You have no public media server. Add one in Settings."
        default: return "No public server took the file. Try again."
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

/// When the vault last did the things that keep it complete and safe. The
/// Vault Dashboard shows these as "last ran" lines; nothing else stored them.
/// Device-wide: there is one vault per device, whichever account is active.
enum VaultHistory {
    private static let defaults = UserDefaults.standard
    private static let notesImportKey = "haven.vault.lastNotesImport"
    private static let notesBackupKey = "haven.vault.lastNotesBackup"
    private static let mediaBackupKey = "haven.vault.lastMediaBackup"
    private static let mediaImportKey = "haven.vault.lastMediaImport"
    private static let mediaImportStartKey = "haven.vault.lastMediaImportStart"
    private static let serverCopyKey = "haven.vault.lastServerCopy"

    static var lastNotesImport: Date? {
        get { defaults.object(forKey: notesImportKey) as? Date }
        set { defaults.set(newValue, forKey: notesImportKey) }
    }

    /// The last JSONL backup file made, from the dashboard or Settings › Backup.
    static var lastNotesBackup: Date? {
        get { defaults.object(forKey: notesBackupKey) as? Date }
        set { defaults.set(newValue, forKey: notesBackupKey) }
    }

    static var lastMediaBackup: Date? {
        get { defaults.object(forKey: mediaBackupKey) as? Date }
        set { defaults.set(newValue, forKey: mediaBackupKey) }
    }

    static var lastMediaImport: Date? {
        get { defaults.object(forKey: mediaImportKey) as? Date }
        set { defaults.set(newValue, forKey: mediaImportKey) }
    }

    /// When the last media import started, written before it begins, so a
    /// relaunch mid-run doesn't start another Auto-Mirror (`AutoMirrorSchedule`).
    static var lastMediaImportStart: Date? {
        get { defaults.object(forKey: mediaImportStartKey) as? Date }
        set { defaults.set(newValue, forKey: mediaImportStartKey) }
    }

    /// The last Copy to servers (Media servers page) that finished.
    static var lastServerCopy: Date? {
        get { defaults.object(forKey: serverCopyKey) as? Date }
        set { defaults.set(newValue, forKey: serverCopyKey) }
    }
}

/// Makes the two backup files, notes (JSONL) and media (Blossom), and hands
/// them to a save panel on macOS or the share sheet on iOS. Shared by the
/// Vault Dashboard and the relay dashboard so both record the backup time.
@MainActor
final class VaultExporter: ObservableObject {
    enum Kind {
        case notes, media

        var noun: String { self == .notes ? "Notes" : "Media" }
        var fileStem: String { self == .notes ? "haven-backup" : "blossom-backup" }
        var panelTitle: String { self == .notes ? "Save JSONL Backup" : "Save Media Backup" }
    }

    @Published private(set) var running: Kind?
    @Published private(set) var statusMessage = ""
    @Published private(set) var statusIsError = false
    @Published var shareURL: URL?
    #if os(iOS)
    /// What the share sheet was opened for.
    private var sharing: Kind?
    #endif

    var isBusy: Bool { running != nil }

    func export(_ kind: Kind, relayManager: RelayProcessManager, config: HavenConfig) {
        guard running == nil else { return }
        running = kind
        setStatus("Preparing \(kind.noun.lowercased()) backup…")

        let tempPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("\(kind.fileStem)-\(Date().timeIntervalSince1970).zip")
        let finish: @Sendable (Bool) -> Void = { [weak self] success in
            Task { @MainActor in self?.finish(kind, success: success, tempPath: tempPath) }
        }
        switch kind {
        case .notes:
            relayManager.runBackupExport(config: config, outputPath: tempPath, completion: finish)
        case .media:
            relayManager.runBlossomExportWithExtensions(config: config, outputPath: tempPath, completion: finish)
        }
    }

    private func finish(_ kind: Kind, success: Bool, tempPath: String) {
        running = nil
        guard success else {
            setStatus("\(kind.noun) backup failed", isError: true)
            clearStatusLater()
            return
        }
        #if os(macOS)
        let panel = NSSavePanel()
        panel.title = kind.panelTitle
        panel.nameFieldStringValue = "\(kind.fileStem).zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let destURL = panel.url {
            do {
                // The old backup goes only once the new one is complete.
                try BackupFileReplace.move(URL(fileURLWithPath: tempPath), to: destURL)
                recordMade(kind)
                setStatus("Saved to \(destURL.lastPathComponent)")
            } catch {
                setStatus("Failed to save: \(error.localizedDescription)", isError: true)
            }
        } else {
            setStatus("Export cancelled")
            try? FileManager.default.removeItem(atPath: tempPath)
        }
        clearStatusLater()
        #else
        sharing = kind
        shareURL = URL(fileURLWithPath: tempPath)
        setStatus("Ready to share")
        #endif
    }

    /// "Last made" only once the file is really saved or shared: a save that
    /// failed or was cancelled leaves no backup.
    private func recordMade(_ kind: Kind) {
        switch kind {
        case .notes: VaultHistory.lastNotesBackup = Date()
        case .media: VaultHistory.lastMediaBackup = Date()
        }
    }

    #if os(iOS)
    /// The share sheet's own answer; it can come just after `shareClosed`.
    func shareEnded(completed: Bool, error: Error?) {
        guard completed, error == nil, let kind = sharing else { return }
        sharing = nil
        recordMade(kind)
        setStatus("\(kind.noun) backup shared")
        clearStatusLater()
    }
    #endif

    /// The share sheet closed (shared or not): the zip in tmp/ is no longer
    /// needed, and a media backup is as big as the vault.
    func shareClosed() {
        if let url = shareURL { try? FileManager.default.removeItem(at: url) }
        shareURL = nil
    }

    private func setStatus(_ message: String, isError: Bool = false) {
        withAnimation(Motion.fade) {
            statusMessage = message
            statusIsError = isError
        }
    }

    private func clearStatusLater() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.setStatus("")
        }
    }
}

#if os(iOS)
/// The share sheet for a backup file, which says whether it was shared.
struct BackupShareSheet: UIViewControllerRepresentable {
    let file: URL
    let ended: (_ completed: Bool, _ error: Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, error in ended(completed, error) }
        return sheet
    }

    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
#endif

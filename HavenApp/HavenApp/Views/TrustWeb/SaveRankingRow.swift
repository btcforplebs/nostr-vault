import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// "Save ranking for the web": the active account's ranking as a file the
/// web app can add. Drawn only while this device holds one that checks out.
/// iPhone and iPad share it; the Mac asks where to save it.
struct SaveRankingRow: View {
    static let title = "Save ranking for the web"
    static let note = "Add the file in the web app to open Hops 3 to 5 there. Keep it private: it shows how people in your network score."

    @EnvironmentObject private var configService: ConfigService
    @ObservedObject private var reach = DiscoveryReachStore.shared
    @State private var busy = false
    @State private var status: String?
    #if os(iOS)
    @State private var sharing: ViewerShareFile?
    #endif

    var body: some View {
        if let copy = reach.copy, copy.account == configService.activeAccountHexPubkey { row }
    }

    #if os(iOS)
    private var row: some View {
        VStack(spacing: 0) {
            DashboardDivider()
            DashboardRow(icon: "square.and.arrow.up", title: Self.title, detail: status ?? Self.note, state: .info) { button }
        }
        .sheet(item: $sharing) { file in
            ShareSheet(activityItems: [file.url])
                .presentationDetents([.medium, .large])
                .onDisappear { RankFile.discard(file.url) }
        }
        .onChange(of: configService.activeAccountHexPubkey) { status = nil }
    }
    #else
    private var row: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 8) {
                Text(Self.title)
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                button
            }
            Text(status ?? Self.note)
                .font(.appSystem(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: configService.activeAccountHexPubkey) { status = nil }
    }
    #endif

    private var button: some View {
        RowButton(title: "Save", isLoading: busy, action: save)
            .disabled(busy)
            .accessibilityLabel(Self.title)
            .accessibilityHint("Keep the file private")
    }

    private func save() {
        let me = configService.activeAccountHexPubkey, dir = configService.relayDataDir
        busy = true
        status = nil
        Task {
            // Read again: the ranking may have changed since the row was drawn.
            let file = await Task.detached(priority: .userInitiated) { RankFile.prepare(account: me, in: dir) }.value
            busy = false
            guard let file else {
                status = "Couldn't read your ranking, so nothing was saved. Try again."
                return
            }
            // Only ever the active account's.
            guard me == configService.activeAccountHexPubkey else { return RankFile.discard(file) }
            #if os(iOS)
            sharing = ViewerShareFile(url: file)
            #else
            ask(file)
            #endif
        }
    }

    #if os(macOS)
    private func ask(_ file: URL) {
        defer { RankFile.discard(file) }
        let panel = NSSavePanel()
        panel.title = Self.title
        panel.message = "Keep this file private: it shows how people in your network score."
        panel.nameFieldStringValue = file.lastPathComponent
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let to = panel.url else { return }
        do {
            try BackupFileReplace.move(file, to: to)
            status = "Saved to \(to.lastPathComponent). Keep it private."
        } catch {
            status = "Couldn't save the file: \(error.localizedDescription)"
        }
    }
    #endif
}

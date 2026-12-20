#if os(iOS)
import SwiftUI
import UIKit

/// "Host your site" on the iPhone's Mesh page: serves the account's nsite
/// (published from the Mac) from this phone at
/// `http://<FIPS Node npub>.fips:8080/` (`NsitePhoneHost`).
struct NsitePhoneHostSection: View {
    @ObservedObject private var host = NsitePhoneHost.shared
    @State private var copied = false

    var body: some View {
        Section {
            switch host.phase {
            case .loading:
                ProgressView("Looking for your site…")
            case .noSite:
                Text("No site yet. Host one from Nostr Vault on your Mac; it comes to this phone with the rest of your Vault.")
                    .font(.appCaption).foregroundStyle(.secondary)
            case let .ready(files, onPhone):
                Text(NsiteHostLogic.phoneFilesLine(onPhone: onPhone, total: files))
                    .font(.appCaption).foregroundStyle(.secondary)
                Button("Host on this phone") { host.host() }
                Text("Serves it to anyone on the FIPS mesh at this phone's node address while Nostr Vault is open. The screen stays on, so keep the phone on a charger.")
                    .font(.appCaption).foregroundStyle(.secondary)
            case .working(let step):
                ProgressView(step)
            case let .hosting(link, files, onPhone):
                Label("Hosting on the mesh", systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.green)
                Text(link).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                Button(copied ? "Copied" : "Copy link") {
                    UIPasteboard.general.string = link
                    copied = true
                }
                Button("Stop hosting", role: .destructive) { host.stopHosting() }
                Text(NsiteHostLogic.phoneFilesLine(onPhone: onPhone, total: files) + " It stays up while Nostr Vault is open.")
                    .font(.appCaption).foregroundStyle(.secondary)
            case .paused:
                Text("Paused while Nostr Vault was closed. It starts again when you come back.")
                    .font(.appCaption).foregroundStyle(.secondary)
                Button("Stop hosting", role: .destructive) { host.stopHosting() }
            case .failed(let why):
                Text(why).foregroundStyle(.red)
                Button("Try again") { host.load() }
            }
        } header: {
            Text("Host your site")
        }
        .onAppear { host.load() }
        .onChange(of: host.phase) { _ in copied = false }
    }
}
#endif

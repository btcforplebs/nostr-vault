#if os(iOS)
import SwiftUI
import UIKit

/// "Host your sites" on the iPhone's Mesh page: serves the account's sites
/// (published from the Mac) from this phone, each at
/// `http://<FIPS Node npub>.fips:<port>/` (`NsitePhoneHost`).
struct NsitePhoneHostSection: View {
    @ObservedObject private var host = NsitePhoneHost.shared

    var body: some View {
        Section {
            if host.shown.isEmpty {
                if host.loaded {
                    Text("No site yet. Host one from Nostr Vault on your Mac; it comes to this phone with the rest of your Vault.")
                        .font(.appCaption).foregroundStyle(.secondary)
                } else {
                    ProgressView("Looking for your sites…")
                }
            }
            ForEach(host.shown) { NsitePhoneHostRow(site: $0, host: host) }
            if let problem = host.problem { Text(problem).foregroundStyle(.red) }
            if !host.book.sites.isEmpty {
                Toggle("Start my sites when Nostr Vault opens",
                       isOn: Binding(get: { host.book.startWithApp }, set: { host.setStartWithApp($0) }))
            }
        } header: {
            Text("Host your sites")
        } footer: {
            if !host.shown.isEmpty {
                Text("A site that is on is open to anyone on the FIPS mesh who has the link, while Nostr Vault is open. The screen stays on, so keep the phone on a charger. Links from this phone are its own, not your Mac's.")
            }
        }
        .onAppear { host.load() }
    }
}

private struct NsitePhoneHostRow: View {
    let site: NsiteSite
    @ObservedObject var host: NsitePhoneHost
    @State private var copied = false

    private var on: Bool { host.wanted.contains(site.key) }
    private var link: String? {
        if case let .hosting(link) = host.states[site.key] { return link }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { on }, set: { host.setOn(site.key, $0) })) {
                Text(site.name).font(.appBody)
                Text(NsiteHostLogic.detailLine(site)).font(.appCaption).foregroundStyle(.secondary)
            }
            if on, host.paused {
                Text("Paused while Nostr Vault was closed. It starts again when you come back.")
                    .font(.appCaption).foregroundStyle(.secondary)
            } else {
                NsiteStateLine(state: host.states[site.key])
            }
            if let line = host.filesLine(site) {
                Text(line).font(.appCaption).foregroundStyle(.secondary)
            }
            if let coming = host.coming[site.key] {
                Text(NsiteHostLogic.comingLine(here: coming.here, total: coming.total))
                    .font(.appCaption).foregroundStyle(.secondary)
            }
            if let link {
                Button(copied ? "Copied" : "Copy link") {
                    UIPasteboard.general.string = link
                    copied = true
                }
                .buttonStyle(.borderless)
            }
        }
        .onChange(of: link) { _ in copied = false }
    }
}
#endif

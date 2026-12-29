#if os(macOS)
import SwiftUI

/// "Host your sites" on the Mac's Mesh page: the sites this Mac serves, each
/// at `http://<FIPS Node npub>.fips:<port>/` (`NsiteHost`).
struct NsiteHostSection: View {
    @ObservedObject private var host = NsiteHost.shared
    @State private var renaming: NsiteSite?
    @State private var removing: NsiteSite?
    @State private var newName = ""

    var body: some View {
        Section {
            ForEach(host.shown) { site in
                NsiteHostRow(site: site, host: host,
                             onRename: { newName = site.name; renaming = site },
                             onRemove: { removing = site })
            }
            draftRows
            if let problem = host.problem { Text(problem).foregroundStyle(.red) }
            if !host.book.sites.isEmpty {
                Toggle("Start my sites when Nostr Vault opens",
                       isOn: Binding(get: { host.book.startWithApp }, set: { host.setStartWithApp($0) }))
            }
        } header: {
            Text("Host your sites")
        } footer: {
            Text("A site is a folder with index.html at the top, or a .zip of one. You preview it first. Hosting saves it to your Vault, publishes its file list to your relays, and opens it to anyone on the FIPS mesh who has the link, while Nostr Vault is open.")
        }
        .onAppear { host.appeared() }
        .sheet(isPresented: Binding(get: { if case .previewing = host.draft { return true }; return false },
                                    set: { if !$0, case .previewing = host.draft { host.cancel() } })) {
            if case let .previewing(preview) = host.draft {
                NsitePreviewSheet(preview: preview, mayHost: host.mayHost, nameProblem: host.nameProblem,
                                  tooFarAheadLine: host.tooFarAheadLine(name:),
                                  onHost: { host.publish(name: $0) }, onCancel: { host.cancel() })
            }
        }
        .alert("Rename site", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { site in
            TextField("Name", text: $newName)
            Button("Rename") { host.rename(site.key, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The link stays the same. Visitors' apps see the new name after your next update.")
        }
        .confirmationDialog("Remove this site?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { site in
            Button("Remove \(site.name)", role: .destructive) { host.remove(site.key) }
        } message: { site in
            Text(host.deletesEverywhere(site)
                 ? "It stops on all your devices once they sync, and your remote signer asks you to sign the delete. Its files stay in your Vault."
                 : "Its link on this Mac stops working. Only its own account, with its remote signer, can remove it from your other devices.")
        }
    }

    @ViewBuilder private var draftRows: some View {
        switch host.draft {
        case .preparing: ProgressView("Opening the site…").controlSize(.small)
        case .working(let step): ProgressView(step).controlSize(.small)
        case .failed(let why): Text(why).foregroundStyle(.red); addButtons
        case .none, .previewing: addButtons
        }
    }

    @ViewBuilder private var addButtons: some View {
        HStack {
            Button("Add a site…") { host.pick() }.disabled(!host.mayHost)
            if host.removedRoot { Button("Put back your first site") { host.putBackRoot() } }
        }
        if !host.mayHost, !host.unreadable {
            Text(NsiteHostLogic.needsRemoteSignerLine).font(.appCaption).foregroundStyle(.secondary)
        }
    }
}

private struct NsiteHostRow: View {
    let site: NsiteSite
    @ObservedObject var host: NsiteHost
    let onRename: () -> Void
    let onRemove: () -> Void
    @State private var copied = false

    private var link: String? {
        if case let .hosting(link) = host.states[site.key] { return link }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { host.wanted.contains(site.key) }, set: { host.setOn(site.key, $0) })) {
                Text(site.name).font(.appBody)
                Text(NsiteHostLogic.detailLine(site)).font(.appCaption).foregroundStyle(.secondary)
            }
            NsiteStateLine(state: host.states[site.key])
            if host.deleting.contains(site.key) { ProgressView("Waiting for your remote signer…").controlSize(.small) }
            if let missing = host.missing[site.key] { Text(missing).font(.appCaption).foregroundStyle(.orange) }
            HStack {
                Button("Update…") { host.pick(updating: site.key) }
                    .disabled(!host.mayHost || !host.isYours(site) || busy)
                if let link {
                    Button(copied ? "Copied" : "Copy link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                        copied = true
                    }
                }
                Menu("More") {
                    Button("Rename…", action: onRename)
                    Button("Remove…", role: .destructive, action: onRemove)
                }
                .fixedSize()
                .disabled(busy || host.deleting.contains(site.key))
            }
            if !host.isYours(site) {
                Text("From another account. Switch to it to update this site.").font(.appCaption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: link) { _ in copied = false }
    }

    /// One add or update at a time.
    private var busy: Bool {
        switch host.draft {
        case .preparing, .working: return true
        default: return false
        }
    }
}
#endif

#if os(macOS) || os(iOS)
import SwiftUI

/// What a site is doing now, with its link while it is up.
struct NsiteStateLine: View {
    let state: NsiteRunner.State?

    var body: some View {
        switch state {
        case .hosting(let link):
            Label("Hosting on the mesh", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green)
            Text(link).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
        case .starting: ProgressView("Starting…").controlSize(.small)
        case .down(let why): Text(why).font(.appCaption).foregroundStyle(.red)
        case nil: EmptyView()
        }
    }
}
#endif

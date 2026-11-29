import SwiftUI

/// Settings > Relays, simple view (the default): your relays with one switch
/// each (My posts and Mentions together), your message relays, the
/// warnings, Add, and Use recommended relays. The grid is under Advanced.
/// Words: RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §2, approved by Logen
/// 2026-11-29, the same on every platform. Shares RelayMatrixView's draft:
/// nothing is written or published until Save. Twin of Android
/// `RelaysSimpleScreen.kt`.
///
/// Relays page (A-O10): a top "N of M relays online" row, and each row has a
/// status dot, a grey status line and a "Signed in" badge from
/// `RelayStatusRecorder`; tapping a row (not its switch) opens its page.
struct RelaysSimpleView: View {
    let rows: [RelayDraft.Row]
    /// The device's own message inboxes (the Vault's), always on.
    let ownInboxes: [String]
    let problems: [RelayMatrix.Problem]
    let result: (String) -> RelayProbe.Result?
    let setPosts: (String, Bool) -> Void
    let setMessages: (String, Bool) -> Void
    let add: () -> Void
    let useRecommended: () -> Void
    /// Tapping a row (not its switch): that relay's page, `RelayStatusPage`.
    let open: (String) -> Void
    @Binding var advanced: Bool
    /// The published lists are still being checked: nothing is editable.
    var locked = false

    @State private var confirmingReset = false
    @ObservedObject private var recorder = RelayStatusRecorder.shared

    /// Yours only: what Save publishes. Relays of this device only are
    /// under Advanced. A switch turned off keeps its row until Save.
    private var yours: [RelayDraft.Row] {
        rows.filter { !$0.removed && $0.entry.section == .yours }
    }

    private func line(_ url: String, on: Bool) -> RelayStatusLine.Line {
        RelayStatusLine.line(recorder.statuses[RelayStatusBook.key(url)], probe: result(url).statusProbe, on: on)
    }

    /// "N of M relays online": every relay switched on in Your relays or
    /// Messages, once each.
    private var summary: (text: String, dot: RelayStatusLine.Dot)? {
        var online: [String: Bool] = [:]
        for row in yours where row.has(.write) || row.has(.read) || row.has(.dms) {
            online[RelayStatusBook.key(row.url)] = line(row.url, on: true).online
        }
        return RelayStatusLine.summary(online)
    }

    var body: some View {
        if let summary {
            Section {
                HStack(spacing: 10) {
                    RelayStatusDot(dot: summary.dot, size: 10)
                    Text(summary.text).font(.appBody.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
            }
        }

        Section {
            Text("Relays carry your posts and messages. Nostr Vault picks good ones for you.")
                .font(.appCaption)
                .foregroundColor(.secondary)
        }
        .listRowBackground(Color.clear)

        if !problems.isEmpty {
            Section {
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(problem.title).font(.appBody)
                            if !problem.detail.isEmpty {
                                Text(problem.detail).font(.appCaption).foregroundColor(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: problem.isBroken ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(problem.isBroken ? .red : .orange)
                    }
                }
            }
        }

        Section {
            ForEach(yours) { row in
                relayRow(row.url, on: row.has(.write) || row.has(.read)) { setPosts(row.url, $0) }
            }
            if yours.isEmpty {
                Text("None.").font(.appCaption).foregroundColor(.secondary)
            }
            Button("Add a relay", action: add)
                .foregroundColor(.accentText)
                .disabled(locked)
        } header: {
            Text("Your relays")
        } footer: {
            Text("Your posts go here, and people reach you here. Other apps find you through this list.")
        }

        Section {
            ForEach(ownInboxes.filter { !$0.isEmpty }, id: \.self) { inbox in
                HStack(spacing: 10) {
                    Button { open(inbox) } label: {
                        HStack(spacing: 10) {
                            rowLabel(inbox, line: line(inbox, on: true), tags: false)
                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Image(systemName: "lock.fill").foregroundColor(.secondary).accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue("Always on")
            }
            ForEach(yours) { row in
                relayRow(row.url, on: row.has(.dms)) { setMessages(row.url, $0) }
            }
        } header: {
            Text("Messages")
        } footer: {
            Text("Where private messages arrive. Two is safer than one.")
        }

        Section {
            Button("Use recommended relays") { confirmingReset = true }
                .foregroundColor(.accentText)
                .disabled(locked)
                .confirmationDialog("Use recommended relays", isPresented: $confirmingReset, titleVisibility: .hidden) {
                    Button("Use recommended relays", action: useRecommended)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Replace your relays with the recommended set? Relays you added are turned off, not deleted.")
                }
            Toggle("Advanced", isOn: $advanced)
        }
    }

    private func relayRow(_ url: String, on: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 10) {
            Button { open(url) } label: {
                HStack(spacing: 10) {
                    rowLabel(url, line: line(url, on: on), tags: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.appCaption.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens this relay's page")
            Toggle(RelayMatrix.label(url), isOn: Binding(get: { on }, set: set))
                .labelsHidden()
                .disabled(locked)
        }
    }

    /// Dot, host, tags and the grey status line under it.
    private func rowLabel(_ url: String, line: RelayStatusLine.Line, tags: Bool) -> some View {
        HStack(spacing: 10) {
            RelayStatusDot(dot: line.dot)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(RelayMatrix.label(url))
                        .font(.appBody)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if line.signedIn { RelayTag(text: "Signed in", tint: .havenOnline) }
                }
                if tags, RelayMatrix.isRecommended(url) {
                    RelayTag(text: "Recommended", tint: .havenPurple)
                }
                Text(line.text)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

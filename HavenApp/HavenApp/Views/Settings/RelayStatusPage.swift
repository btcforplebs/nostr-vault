import SwiftUI

/// One relay's page, opened by tapping a row on Settings › Relays (Relays
/// page plan A-O10, RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3): Status,
/// Sign-in, Jobs and a Log of what this app run saw, then Never connect and
/// Remove relay. Job switches edit the Relays page's draft, so they wait
/// for its Save. "Sign in now" answers the relay's waiting challenge
/// (`RelayAuthResponder`, A-O9). Twin of Android's
/// `RelayStatusScreen.kt` (D-O10).
struct RelayStatusPage: View {
    let url: String
    @ObservedObject var probe: RelayProbe
    /// The relay's jobs in the draft; nil when it isn't one of your rows.
    let jobs: () -> Set<RelayMatrix.Job>?
    let set: (RelayMatrix.Job, Bool) -> Void
    let block: () -> Void
    let remove: () -> Void

    @ObservedObject private var recorder = RelayStatusRecorder.shared
    @Environment(\.dismiss) private var dismiss
    @State private var current: Set<RelayMatrix.Job>?

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var status: RelayStatusBook.RelayStatus? { recorder.statuses[RelayStatusBook.key(url)] }
    private var result: RelayProbe.Result? { probe.result(for: url) }

    var body: some View {
        let status = self.status
        let line = RelayStatusLine.line(status, probe: result.statusProbe)
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        RelayStatusDot(dot: line.dot, size: 10)
                        Text(url).font(.appCaption).foregroundColor(.secondary).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if RelayMatrix.isRecommended(url) { RelayTag(text: "Recommended", tint: .havenPurple) }
                        if line.signedIn { RelayTag(text: "Signed in", tint: .havenOnline) }
                    }
                }

                Section("Status") {
                    LabeledContent("Status", value: line.online ? "Online" : line.dot == .yellow ? "Connecting" : "Not answering")
                    LabeledContent("Speed from this device", value: speed(status))
                    if let since = status?.connectedSince {
                        LabeledContent("Connected since", value: Self.clock.string(from: since))
                    } else if let error = status?.lastError {
                        LabeledContent("Last error", value: error)
                    } else if case .unreachable(let why) = result {
                        LabeledContent("Last error", value: why)
                    }
                }

                Section {
                    LabeledContent("Sign-in", value: RelayStatusLine.signInText(status))
                    // A-O9: a bunker account is never prompted on its own (the
                    // feed, the post and the DM read); a declined signer isn't
                    // asked again until this tap.
                    if status?.signIn == .asked, RelayAuthResponder.shared.canSignInNow(url) {
                        Button("Sign in now") { RelayAuthResponder.shared.signInNow(url) }
                            .tint(.havenPurple)
                    }
                } header: {
                    Text("Sign-in")
                } footer: {
                    Text("Some relays, often paid ones, ask you to prove who you are before they let you read or post.")
                }

                if let current {
                    Section {
                        ForEach([RelayMatrix.Job.write, .read, .dms]) { job in toggle(job, on: current.contains(job)) }
                    } header: {
                        Text("Jobs")
                    } footer: {
                        Text("Changes wait for Save on the Relays page.")
                    }
                }

                RelayLogList(url: url, status: status, checking: result == .probing) {
                    probe.probe([url], force: true)
                }

                if current != nil {
                    Section {
                        if RelayMatrix.isPublicRelay(HavenConfig.normalizedRelayURL(url)) {
                            Button(action: block) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Never connect").font(.appBody).foregroundColor(.red)
                                    Text("Remove it and block it everywhere in the app")
                                        .font(.appCaption).foregroundColor(.secondary)
                                }
                            }
                        }
                        Button("Remove relay", role: .destructive, action: remove)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .groupedFormStyleCompat()
            .navigationTitle(RelayMatrix.label(url))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                current = jobs()
                if result == nil { probe.probe([url]) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private func speed(_ status: RelayStatusBook.RelayStatus?) -> String {
        switch result {
        case .answered(let ms)?: return "\(ms) ms"
        case .unreachable?: return "Not answering"
        case .probing?: return "Checking…"
        case nil: return status?.speedMs.map { "\($0) ms" } ?? "–"
        }
    }

    private func toggle(_ job: RelayMatrix.Job, on: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { on },
            set: { value in
                set(job, value)
                current = jobs()
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.appBody)
                Text(job.detail).font(.appCaption).foregroundColor(.secondary)
            }
        }
        .tint(.havenPurple)
    }
}

/// A relay's status dot: green online, yellow connecting or slow, red not
/// answering, grey off or not known yet.
struct RelayStatusDot: View {
    let dot: RelayStatusLine.Dot
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch dot {
        case .green: return .havenOnline
        case .yellow: return .orange
        case .red: return .red
        case .grey: return .secondary.opacity(0.4)
        }
    }
}

extension Optional where Wrapped == RelayProbe.Result {
    /// The speed check as `RelayStatusLine` reads it.
    var statusProbe: RelayStatusLine.Probe? {
        switch self {
        case .answered(let ms)?: return .init(ms: ms)
        case .unreachable(let why)?: return .init(why: why)
        case .probing?: return .init(checking: true)
        case nil: return nil
        }
    }
}

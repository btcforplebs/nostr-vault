import SwiftUI

/// Settings › About › Send feedback: five optional questions that go to the
/// Nostr Vault account as one private message, only when Send is tapped.
struct SendFeedbackView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var sender = FeedbackSender()
    @State private var form = FeedbackForm(device: Self.deviceLine)
    @State private var leaving: DiscardQuestion?

    /// Once it is on its way the words are in Messages, so closing loses nothing.
    private var changed: Bool { form.isAnswered && sender.progress != .sending && sender.progress != .sent }
    private var isSigning: Bool { sender.progress == .signing }

    var body: some View {
        NavigationStack {
            Group {
                if sender.progress == .sent { sentPage } else { questions }
            }
            .navigationTitle("Send feedback")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if sender.progress == .sent {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(sender.progress == .sending ? "Close" : "Cancel") {
                            $leaving.leave(changed: changed) { dismiss() }
                        }
                        .disabled(isSigning)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") {
                            if let message = form.message { sender.send(message) }
                        }
                        .fontWeight(.bold)
                        .disabled(!form.isAnswered || sender.progress.isBusy)
                    }
                }
            }
        }
        .asksBeforeClosing($leaving, title: "Discard your feedback?", changed: changed, busy: isSigning) { dismiss() }
        .holdsMacPage(changed: changed, busy: isSigning) { go in leaving = DiscardQuestion { dismiss(); go() } }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 620, idealHeight: 720)
        #endif
    }

    private var questions: some View {
        Form {
            Section {
                Text("Answer any of these. It goes to Nostr Vault as a private message from your account, and a copy stays in your Messages.")
                    .font(.appSubheadline)
                    .foregroundColor(.secondary)
            }
            ForEach(FeedbackForm.Question.allCases) { question in
                Section(question.rawValue) {
                    TextField("", text: answer(question), prompt: Text("Optional"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...8)
                        .multilineTextAlignment(.leading)
                        .accessibilityLabel(question.rawValue)
                }
            }
            Section {
                Toggle(isOn: $form.addsDevice) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add app version and device")
                        Text(form.device)
                            .font(.appCaption)
                            .foregroundColor(.secondary)
                    }
                }
            } footer: {
                Text("Nothing else is added.")
            }
        }
        .disabled(sender.progress.isBusy)
        .warmFormBackground()
        .groupedFormStyleCompat()
        .safeAreaInset(edge: .top, spacing: 0) { statusLine }
    }

    /// Above the questions, where the keyboard can't cover it.
    @ViewBuilder
    private var statusLine: some View {
        switch sender.progress {
        case .signing, .sending:
            statusBar {
                ProgressView().controlSize(.small)
                Text("Sending…").foregroundColor(.secondary)
            }
        case .failed(let why):
            statusBar {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
                Text("Not sent. Your answers are still here. \(why)")
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .idle, .sent:
            EmptyView()
        }
    }

    private func statusBar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8, content: content)
            .font(.appSubheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color.warmFormPage)
            .accessibilityElement(children: .combine)
    }

    private var sentPage: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.appSystem(size: 44))
                .foregroundColor(.havenOnline)
                .accessibilityHidden(true)
            Text("Sent. Thank you!")
                .font(.appHeadline)
            Text("If Nostr Vault answers, you'll see it in Messages.")
                .font(.appSubheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.warmFormPage)
    }

    private func answer(_ question: FeedbackForm.Question) -> Binding<String> {
        Binding(get: { form.answers[question] ?? "" }, set: { form.answers[question] = $0 })
    }

    private static var deviceLine: String {
        let info = Bundle.main.infoDictionary
        #if os(macOS)
        let device = "Mac"
        #else
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
        return FeedbackForm.deviceLine(version: info?["CFBundleShortVersionString"] as? String ?? "?",
                                       build: info?["CFBundleVersion"] as? String ?? "?", device: device)
    }
}

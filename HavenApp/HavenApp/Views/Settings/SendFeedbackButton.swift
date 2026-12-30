import SwiftUI

/// "Send feedback" in Settings › About: opens SendFeedbackView.
struct SendFeedbackButton: View {
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            Label("Send feedback", systemImage: "envelope")
        }
        // Bordered, so only the button itself takes the tap in a list row.
        .buttonStyle(.bordered)
        .sheet(isPresented: $isOpen) { SendFeedbackView() }
    }
}

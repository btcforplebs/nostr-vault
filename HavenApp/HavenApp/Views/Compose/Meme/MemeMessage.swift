import SwiftUI

/// A centred icon, a line of text and an optional button: the editor's and
/// picker's loading-failed and nothing-found states.
struct MemeMessage<Action: View>: View {
    let icon: String
    let text: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: icon)
                .font(.appSystem(size: 40, weight: .thin))
                .foregroundColor(.accentText.opacity(0.6))
            Text(text)
                .font(.appSystem(size: 14, weight: .medium))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            action()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension MemeMessage where Action == EmptyView {
    init(icon: String, text: String) {
        self.init(icon: icon, text: text) { EmptyView() }
    }
}

import SwiftUI

// MARK: - Search bar

/// The Vault's search field, also the WoT page's (`SearchView`). It opens out of the magnifying glass at the top
/// right: a circle on the trailing edge that widens into the bar, then the
/// field fades in. The ✕ where the icon was (or Escape on the Mac) folds it
/// back into the circle before `onClose` runs, so the icon is what's left when it goes.
///
/// Laid out at full width from the start; only the glass and its mask move,
/// as in `ChromeMorphCapsule`, so nothing around it relayouts mid-animation.
struct VaultSearchBar: View {
    @Binding var text: String
    /// The field's placeholder. The WoT page's global search uses this bar
    /// too, with its own words.
    var prompt: LocalizedStringKey = "Search your Vault"
    /// Each change puts the cursor back in the field.
    var focusRequest = 0
    var onSubmit: () -> Void = {}
    /// Runs once the bar has folded back into the icon.
    let onClose: () -> Void

    /// 0 is the icon's circle on the trailing edge, 1 the full bar.
    @State private var progress: CGFloat = 0
    @State private var size: CGSize = .zero
    @FocusState private var focused: Bool

    private static let height: CGFloat = 40

    var body: some View {
        let width: CGFloat? = size == .zero ? nil : Self.height + (size.width - Self.height) * progress
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .font(.appSystem(size: 16))
                    .focused($focused)
                    .submitLabel(.search)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit(onSubmit)
                    .accessibilityLabel(Text(prompt))

                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.appSystem(size: 16))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .opacity(progress)

            // Where the toolbar's magnifying glass was: the bar grows out of
            // it, and open, the same spot is the ✕ that folds it back.
            Button(action: close) {
                ZStack {
                    Image(systemName: "magnifyingglass")
                        .opacity(1 - progress)
                    Image(systemName: "xmark")
                        .opacity(progress)
                }
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(.accentText)
                .frame(width: Self.height, height: Self.height)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close search")
        }
        .padding(.leading, 16)
        .frame(height: Self.height)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .mask(alignment: .trailing) { Capsule().frame(width: width) }
        .background(alignment: .trailing) {
            // Solid, not clear glass: on the black Vault the glass was
            // invisible until the bar was nearly open, so the growth from
            // the icon never read.
            Capsule()
                .fill(Color.platformTertiaryGroupedBackground)
                .overlay(Capsule().stroke(Color.platformSeparator, lineWidth: 0.8))
                .frame(width: width)
        }
        .onAppear(perform: open)
        .onChange(of: focusRequest) { _, _ in focused = true }
        #if os(macOS)
        .onExitCommand(perform: close)
        #endif
    }

    private func open() {
        withAnimation(Motion.moving(Motion.expand)) { progress = 1 }
        // Focus once the field is mostly in: focusing at once raises the
        // keyboard over a bar that is still a circle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { focused = true }
    }

    private func close() {
        focused = false
        withAnimation(Motion.moving(Motion.expand)) {
            progress = 0
        } completion: {
            onClose()
        }
    }
}

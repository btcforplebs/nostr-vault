import SwiftUI

/// The magnifier on the Classic diVines page. Folded it is one round button;
/// open, it is a field that runs a NIP-50 search of the vine archive on
/// submit. Clearing or closing it goes back to browsing the archive.
struct ReelsClassicSearchBar: View {
    @ObservedObject private var service = ReelsFeedService.shared
    @State private var isOpen = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isOpen || service.classicQuery != nil {
                field
            } else {
                Spacer(minLength: 0)
                Button {
                    withAnimation(Motion.control) { isOpen = true }
                    focused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.appSystem(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                        .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search classic vines")
                .accessibilityIdentifier("reels.classic.search")
            }
        }
        .onAppear { text = service.classicQuery ?? "" }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.8))
            TextField("Search classic vines", text: $text)
                .textFieldStyle(.plain)
                .foregroundColor(.white)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { service.searchClassic(text) }
                .accessibilityIdentifier("reels.classic.searchField")
            if !text.isEmpty {
                Button {
                    text = ""
                    service.searchClassic(nil)
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
            Button("Close") {
                text = ""
                focused = false
                service.searchClassic(nil)
                withAnimation(Motion.control) { isOpen = false }
            }
            .buttonStyle(.plain)
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(.white)
        }
        .font(.appSystem(size: 15))
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1))
    }
}

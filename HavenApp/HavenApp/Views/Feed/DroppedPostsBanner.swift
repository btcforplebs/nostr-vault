import SwiftUI

/// At the top of the feed after the vault gave up on a post of yours: no
/// relay took it for 7 days (`DroppedPosts`). One tap says which one.
struct DroppedPostsBanner: View {
    let account: String
    @ObservedObject private var store = DroppedPostsStore.shared
    @State private var showing = false

    var body: some View {
        let posts = store.dropped.posts(of: account)
        if let line = DroppedPosts.line(posts) {
            Button { showing = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(line)
                        .font(.appSystem(size: 13))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right")
                        .font(.appSystem(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Color.orange.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.35), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows which one")
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .sheet(isPresented: $showing) { DroppedPostsSheet(posts: posts) }
        }
    }
}

/// The posts, with their words to copy. Closing keeps the banner; Got it
/// takes it away.
struct DroppedPostsSheet: View {
    let posts: [DroppedPost]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(posts) { post in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(post.text)
                                    .font(.appSubheadline)
                                    .lineLimit(6)
                                Text("Written \(post.date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.appCaption)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                            Button { PlatformClipboard.copy(post.text) } label: {
                                Image(systemName: "doc.on.doc")
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Copy the text")
                        }
                    }
                } footer: {
                    Text("None of your relays could be reached for 7 days, so your vault stopped trying. The post is still in your vault, but other people can't see it. To send it, post it again.")
                }
            }
            .navigationTitle("Never sent")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Got it") {
                        dismiss()
                        DroppedPostsStore.shared.seen(posts)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}

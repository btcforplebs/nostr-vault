import SwiftUI

/// At the top of the feed while a post waits for its photo or video to reach
/// a public media server (`MediaPostQueue`): how many, and one tap to see them.
struct WaitingPostsBanner: View {
    @ObservedObject private var queue = MediaPostQueue.shared
    @State private var showing = false

    var body: some View {
        if let line = WaitingPosts.line(queue.posts) {
            Button { showing = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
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
            .accessibilityHint("Shows the posts that are waiting")
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .sheet(isPresented: $showing) { WaitingPostsSheet() }
        }
    }
}

extension View {
    /// The waiting line above a screen that stands in for the feed's list.
    func waitingPostsOnTop() -> some View {
        VStack(spacing: 0) {
            WaitingPostsBanner()
            frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The waiting posts: what each one waits for, and a way to send it now or
/// drop it. Settings → Media Servers lists the same ones.
struct WaitingPostsSheet: View {
    @ObservedObject private var queue = MediaPostQueue.shared
    @Environment(\.dismiss) private var dismiss
    /// The post whose Discard is waiting for a yes.
    @State private var discarding: QueuedMediaPost?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(queue.posts) { post in
                        row(post)
                    }
                    Button("Try sending now") { queue.sendNow() }
                } footer: {
                    Text(WaitingPosts.footer(queue.posts))
                }
            }
            .navigationTitle("Waiting to send")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
        .confirmationDialog("Discard this post?", isPresented: Binding(
            get: { discarding != nil },
            set: { if !$0 { discarding = nil } }
        ), titleVisibility: .visible, presenting: discarding) { post in
            Button("Discard", role: .destructive) { queue.discard(id: post.id) }
            Button("Keep", role: .cancel) { }
        } message: { _ in
            Text("It won't be posted.")
        }
        .onChange(of: queue.posts.isEmpty) { _, empty in if empty { dismiss() } }
    }

    private func row(_ post: QueuedMediaPost) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(WaitingPosts.title(post))
                    .font(.appSubheadline)
                    .lineLimit(2)
                Text(post.waitingLine)
                    .font(.appCaption)
                    .foregroundColor(post.needsUser ? .orange : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(role: .destructive) { discarding = post } label: {
                Image(systemName: "trash")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Discard this post")
        }
    }
}

import SwiftUI
import Combine

extension NoteDetailView {
    // MARK: - Rich Engagement Computations

    private var groupedReactions: [ReactionGrouping.Group] {
        if configService.config.zapsOnlyMode { return [] }
        let reactions = insideReactions.map { (content: $0.content, pubkey: $0.pubkey, createdAt: $0.created_at, tags: $0.tags) }
        return ReactionGrouping.groups(tagged: reactions)
    }

    struct ZapDetail: Hashable {
        let id: String
        let zapperPubkey: String
        let amountSats: Int64
        let comment: String
        let receipt: NostrEvent

        static func == (a: ZapDetail, b: ZapDetail) -> Bool {
            ZapReceiptCheck.Key(a.receipt) == ZapReceiptCheck.Key(b.receipt) && a.comment == b.comment
        }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// Who a zap on the note being read may pay.
    var zapRecipients: Set<String> { ZapReceiptCheck.recipients(author: focusedNote.pubkey, tags: focusedNote.tags) }

    /// Who zapped this note, biggest first, through the one gate: a blocked
    /// payer's zap goes, and one from outside your web keeps its amount but
    /// not its comment (`WebGate.zapShow`). The payer is the zap request's
    /// signer, judged only when that request verifies.
    var parsedZaps: [ZapDetail] {
        var list: [ZapDetail] = []
        let gate = feedService.feedGate
        for zap in detailedZaps {
            guard let descJson = zap.tags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
                  let descData = descJson.data(using: .utf8),
                  let zapReq = try? JSONSerialization.jsonObject(with: descData) as? [String: Any],
                  let senderPubkey = zapReq["pubkey"] as? String else { continue }
            let subject = WebGate.Subject.zap(requestSigner: senderPubkey,
                                              verified: NostrEventVerifier.isValid(json: descJson),
                                              receiptId: zap.id, comment: zapReq["content"] as? String ?? "",
                                              related: [senderPubkey])
            let show = WebGate.zapShow(WebGate.judge(subject, in: gate))
            if show == .hidden { continue }

            // The request's `amount` tag is optional (NIP-57); the paid invoice is not.
            let amountSats = Int64(LiveChat.zapAmountSats(receiptTags: zap.tags,
                                                             requestTags: zapReq["tags"] as? [[String]] ?? []))
            let comment = show == .whole ? zapReq["content"] as? String ?? "" : ""
            list.append(ZapDetail(id: zap.id, zapperPubkey: senderPubkey, amountSats: amountSats, comment: comment, receipt: zap))
        }
        return list.sorted { $0.amountSats > $1.amountSats }
    }

    /// Likes and reposts from inside your web only (Logen 11-27): the counts,
    /// the pills and the lists they open. Blocked people and people outside
    /// your web are left out, as on profile rows.
    var insideReactions: [NostrEvent] { Self.inside(detailedReactions, gate: feedService.feedGate) }
    var insideReposts: [NostrEvent] { Self.inside(detailedReposts, gate: feedService.feedGate) }

    private static func inside(_ events: [NostrEvent], gate: WebGate.Web) -> [NostrEvent] {
        events.filter { WebGate.isInside($0.pubkey, in: gate) }
    }

    var reactorsMapped: [(pubkey: String, emoji: String)] {
        insideReactions.map { (pubkey: $0.pubkey, emoji: ($0.content == "+" || $0.content.isEmpty) ? "❤️" : $0.content) }
    }

    var repostersMapped: [String] {
        Array(Set(insideReposts.map { $0.pubkey }))
    }

    // MARK: - Engagement Panel View

    @ViewBuilder
    var engagementDetailSection: some View {
        // Once: reading them checks every zap request's signature.
        let zaps = parsedZaps
        // Thin separator between note content and engagement
        Rectangle()
            .fill(Color.havenPurple.opacity(0.15))
            .frame(height: 0.5)
            .padding(.top, 10)

        // Compact inline engagement row
        HStack(spacing: 12) {
            // Reactions — tappable pill list
            if !groupedReactions.isEmpty {
                Button {
                    showingReactorsSheet = true
                } label: {
                    HStack(spacing: 4) {
                        ForEach(groupedReactions.prefix(4), id: \.key) { group in
                            HStack(spacing: 2) {
                                ReactionGlyph(group.emoji, custom: group.custom, fontSize: 12)
                                Text("\(group.count)")
                                    .font(.appSystem(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }
                        if groupedReactions.count > 4 {
                            Text("+\(groupedReactions.count - 4)")
                                .font(.appSystem(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.ink.opacity(0.05))
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }

            // Zaps — compact
            if !zaps.isEmpty {
                Button {
                    showingZappersSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.appSystem(size: 10, weight: .bold))
                            .foregroundColor(.orange)
                        Text(Self.compactZapText(zaps))
                            .font(.appSystem(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                        ZapNotCheckedLabel(receipts: zaps.map(\.receipt), recipients: zapRecipients)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.ink.opacity(0.05))
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .checksZapReceipts(zaps.map(\.receipt), recipients: zapRecipients)
            }

            // Reposts — compact
            if !insideReposts.isEmpty {
                Button {
                    showingRepostersSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.appSystem(size: 10, weight: .bold))
                            .foregroundColor(.green)
                        Text("\(repostersMapped.count)")
                            .font(.appSystem(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.ink.opacity(0.05))
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(.top, 8)
    }

    private static func compactZapText(_ zaps: [ZapDetail]) -> String {
        let totalZappedSats = zaps.reduce(Int64(0)) { $0 + $1.amountSats }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let totalStr = formatter.string(from: NSNumber(value: totalZappedSats)) ?? "\(totalZappedSats)"
        return "\(zaps.count) · \(totalStr)"
    }
}

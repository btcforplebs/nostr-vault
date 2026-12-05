import Foundation

/// Follow right on the topic-feed row while the Fill your feed meter is up
/// (first-run reports 2026-12-03, Apple-10 / Android break 4): the only way
/// used to be the small profile card, opened by a tap on a name. One tap
/// here; the card stays for "look first". Once followed the pill reads
/// "Following" and does nothing, so a second tap can never unfollow.
/// Android: GuideFollowPills.kt (same rules, same words).
enum GuideFollowPills {
    /// Pills under one thread card at most, so a busy thread stays a row.
    static let maxPerRow = 3

    /// Who gets a pill: each author once, in order, never you.
    static func authors(_ pubkeys: [String], self own: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for pk in pubkeys where !pk.isEmpty && pk != own && seen.insert(pk).inserted {
            out.append(pk)
            if out.count == maxPerRow { break }
        }
        return out
    }

    static func label(_ name: String, following: Bool) -> String {
        following ? "✓ Following \(name)" : "+ Follow \(name)"
    }

    static func accessibilityLabel(_ name: String, following: Bool) -> String {
        following ? "Following \(name)" : "Follow \(name)"
    }
}

/// The order of the small profile card's parts. Follow sits right under the
/// fixed-height header, above everything that arrives late (bio, following
/// count, posts), so nothing loading can push it out from under a tap: the
/// card used to grow above Follow while the profile and contact list came in.
enum FeedProfileCardLayout {
    enum Slot: Hashable {
        case header, follow, about, followingCount, fullProfile, posts
    }

    /// Avatar + name + NIP-05, one fixed height whether or not the profile
    /// has loaded (the name can take 2 lines once it arrives).
    static let headerHeight: Double = 72

    /// Parts that can appear or change size after the card opens.
    static let loadsLate: Set<Slot> = [.about, .followingCount, .posts]

    static func slots(pinsFullProfile: Bool) -> [Slot] {
        var out: [Slot] = [.header, .follow]
        if !pinsFullProfile { out.append(.fullProfile) }
        out += [.about, .followingCount, .posts]
        return out
    }
}

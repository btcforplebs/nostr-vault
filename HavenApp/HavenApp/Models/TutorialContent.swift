import Foundation

/// One card of a tutorial: what it says, and which part of the screen it
/// points at. `anchor` matches a `.tutorialAnchor(_:)` somewhere in the UI;
/// when that view isn't on screen the card shows without an arrow rather
/// than pointing at nothing.
struct TutorialStep: Equatable {
    let anchor: String?
    let title: String
    let body: String
}

extension TutorialID {
    /// Shown in Settings → Tutorials.
    var title: String {
        switch self {
        case .fillYourVault: return "Fill Your Feed"
        case .feeds: return "Your Feeds"
        case .wot: return "Your Web of Trust"
        case .vault: return "Your Vault"
        case .walletConnect: return "Wallet Connect"
        case .pocketRelay: return "Your Vault at Work"
        case .importTour: return "How Your Vault Works"
        }
    }

    var summary: String {
        switch self {
        case .fillYourVault: return "Follow your first people and build your web of trust."
        case .feeds: return "What each feed shows and how to pick yours."
        case .wot: return "The people you follow, how anyone reaches you, and keeping it fresh."
        case .vault: return "Everything you've posted, kept on this device."
        case .walletConnect: return "Link a wallet so you can send zaps."
        case .pocketRelay: return "What your vault keeps, and how it differs from public relays."
        case .importTour: return "Your own copy, your vault, and public relays."
        }
    }

    var symbolName: String {
        switch self {
        case .fillYourVault: return "person.2.badge.plus"
        case .feeds: return "rectangle.stack"
        case .wot: return "globe"
        case .vault: return "lock.shield"
        case .walletConnect: return "bolt.fill"
        case .pocketRelay: return "antenna.radiowaves.left.and.right"
        case .importTour: return "tray.and.arrow.down"
        }
    }

    /// The cards, in order. Empty for Fill your vault, which draws its own
    /// guide, and for tutorials whose page isn't wired up yet.
    var steps: [TutorialStep] {
        switch self {
        case .feeds:
            // Its anchor is the iPhone/iPad feed picker; the Mac has none yet.
            #if os(iOS)
            return TutorialContent.feeds
            #else
            return []
            #endif
        case .wot:
            // Its anchors are the WoT tab's globe, magnifier, layer menu and flip.
            #if os(iOS)
            return TutorialContent.wot
            #else
            return []
            #endif
        case .vault:
            // Its anchors are the iPhone/iPad Vault tab's pill and Vault button.
            #if os(iOS)
            return TutorialContent.vault
            #else
            return []
            #endif
        case .walletConnect:
            // Its anchors are on the iPhone/iPad wallet sheet.
            #if os(iOS)
            return TutorialContent.walletConnect
            #else
            return []
            #endif
        case .pocketRelay:
            // Its anchors are on the iPhone/iPad Vault Dashboard sheet.
            #if os(iOS)
            return TutorialContent.pocketRelay
            #else
            return []
            #endif
        case .importTour: return TutorialContent.importTour
        case .fillYourVault: return []
        }
    }

    /// Whether it can run in this build: the page tutorials once they have
    /// cards, Fill your vault once its guide (feat/fill-your-vault) is in.
    /// Settings lists only these, so Replay never starts a tutorial with
    /// nothing to draw.
    var isAvailable: Bool {
        self == .fillYourVault ? Self.fillYourVaultHasGuide : !steps.isEmpty
    }

    /// The tutorial a "Next" button on this one's last card starts: the
    /// first available page tutorial after it. Nil when none is built yet,
    /// so the last card just says Done. Fill your feed's last card hands
    /// over to Feeds, and Your Vault's to Vault in Your Pocket: its last
    /// card points at the Vault button that opens the dashboard.
    var next: TutorialID? {
        let order: [TutorialID] = [.fillYourVault, .feeds, .wot, .vault, .pocketRelay, .walletConnect]
        guard let index = order.firstIndex(of: self) else { return nil }
        return order[(index + 1)...].first { $0.isAvailable }
    }

    /// The guide is `FillYourFeedOverlay`.
    static let fillYourVaultHasGuide = true
}

enum TutorialContent {
    static let feedPicker = "feeds.picker"

    /// The pill of buttons at the top right of the feed.
    static let feedToolbar = "feeds.toolbar"

    /// Plan: PLANS/NOSTR_VAULT_REPLAYABLE_TUTORIALS.md, "1. Feeds". Kept to
    /// what each corner does and how trust works (Logen, nostr-vault
    /// Tutorial thread 2026-10-08): the picker lists the feeds itself.
    static let feeds: [TutorialStep] = [
        TutorialStep(
            anchor: feedPicker,
            title: "Pick your feed",
            body: "Tap here to switch feeds. Nostr has no algorithm, so you decide what you see."
        ),
        TutorialStep(
            anchor: feedToolbar,
            title: "Tune this feed",
            body: "These buttons change what this feed shows, like reposts and replies. Each feed has its own set."
        ),
        TutorialStep(
            anchor: feedToolbar,
            title: "Global and your web of trust",
            body: "Switch to Global and a shield shows up here. It keeps Global to your web of trust (people you follow and the people they follow), so spam stays out. Tap it to see everyone."
        ),
    ]

    /// The WoT tab's globe, its magnifier, its layer menu and the flip to
    /// Web of Relays.
    static let wotGlobe = "wot.globe"
    static let wotSearch = "wot.search"
    static let wotLayers = "wot.layers"
    static let wotFlip = "wot.flip"

    /// Tal's three stops (#451) in Tod's copy (nostr-vault Tutorial thread
    /// 2026-10-09): "people you follow", never "graph" or "hops". The list
    /// button is left out on purpose. On b21 the search sits behind the
    /// magnifier and Rebuild lives in the layer menu, so the cards point there.
    static let wot: [TutorialStep] = [
        TutorialStep(
            anchor: wotGlobe,
            title: "Your web of trust",
            body: "You're in the middle, and the people you follow sit around you. Tap a face to see how they reach you, then tap Their web to turn the globe to the people they follow."
        ),
        TutorialStep(
            anchor: wotSearch,
            title: "Find someone",
            body: "Tap here and type any name to see how that person reaches you, either through someone you follow or \"Not in your web\". It's a quick way to know whether to trust an account."
        ),
        TutorialStep(
            anchor: wotLayers,
            title: "Layers and rebuild",
            body: "Tap here to light up one part of your web, like only the people you follow. Rebuild your web sits at the bottom: it re-reads who you follow and loads pictures, and can take a few minutes."
        ),
        TutorialStep(
            anchor: wotFlip,
            title: "Web of Relays",
            body: "Tap here to flip to your relays: where your notes come in from, and where your posts go out. Tap the same spot to flip back."
        ),
    ]

    /// The Vault tab's dropdown pill and its floating Vault button. Both
    /// halves carry them; the one showing takes the card.
    static let vaultModes = "vault.modes"
    static let vaultRelay = "vault.relay"

    /// Plan: PLANS/NOSTR_VAULT_REPLAYABLE_TUTORIALS.md, "2. Your vault".
    /// Two cards since the Vault tab (Tod's copy, Nostr-Vault Marketing
    /// 2026-10-09): the pill is a dropdown now, and the button hands off to
    /// Vault in Your Pocket on the dashboard.
    static let vault: [TutorialStep] = [
        TutorialStep(
            anchor: vaultModes,
            title: "Your vault",
            body: "Everything you post, like, zap and save, kept right here on your phone. Tap here to choose what you see."
        ),
        TutorialStep(
            anchor: vaultRelay,
            title: "A real relay",
            body: "Your vault is a real Nostr relay, running on this phone. Tap Vault to watch it work."
        ),
    ]

    /// The wallet's "No Wallet Connected" card and its Connect button.
    static let walletEmpty = "wallet.empty"
    static let walletConnectButton = "wallet.connect"

    /// Plan: PLANS/NOSTR_VAULT_REPLAYABLE_TUTORIALS.md, "3. Wallet Connect".
    /// Only shown with no wallet linked: its cards point at the empty card.
    /// Zeus set-up with its real button names (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md
    /// §5, Logen 2026-12-13); ends at Connected, no test zap (Logen 2026-12-11).
    /// Same 6 cards on Android and web (TutorialWordingParityTest), except
    /// "Keep Zeus listening": each platform's card has only its own steps.
    static let walletConnect: [TutorialStep] = [
        TutorialStep(
            anchor: walletEmpty,
            title: "Zaps need a wallet",
            body: "Nostr Vault sends zaps from a wallet app you choose. We suggest Zeus: it's free, and it grows with you, from a simple ecash wallet to your own node."
        ),
        TutorialStep(
            anchor: walletEmpty,
            title: "Set up Zeus",
            body: "Open Zeus and create a wallet. Write down your recovery words and keep them somewhere safe."
        ),
        TutorialStep(
            anchor: walletEmpty,
            title: "Add some sats",
            body: "Receive at least 1,000 sats in Zeus. The budget you give Nostr Vault can't be more than what's in Zeus."
        ),
        TutorialStep(
            anchor: walletEmpty,
            title: "Make the connection",
            body: "In Zeus, open Menu › Tools › Nostr Wallet Connect service › +. Name it Nostr Vault, choose Wallet Access, set Budget 1000, Budget Renewal Daily and Connection expiration Never. Tap Create Connection, then the copy icon."
        ),
        TutorialStep(
            anchor: walletEmpty,
            title: "Keep Zeus listening",
            body: "Zeus stays reachable in the background by playing a quiet sound and showing a Live Activity on the Lock Screen. Don't swipe it away, and open it once after a restart."
        ),
        TutorialStep(
            anchor: walletConnectButton,
            title: "Paste it here",
            body: "Tap Paste link from Zeus. Nostr Vault says Connected within a few seconds."
        ),
    ]

    /// The Vault Dashboard's status card, the address in it, and the
    /// activity card under it.
    static let relayStatus = "relay.status"
    static let relayAddress = "relay.address"
    static let relayActivity = "relay.activity"

    /// Plan: PLANS/NOSTR_VAULT_REPLAYABLE_TUTORIALS.md, "4. Pocket relay vs
    /// public relay", kept short like the others. Wording is Tod's "vault
    /// in your pocket" copy (nostr-vault Tutorial thread 2026-10-09): a
    /// personal relay and Blossom server, not a "pocket relay".
    static let pocketRelay: [TutorialStep] = [
        TutorialStep(
            anchor: relayStatus,
            title: "Your vault, on this phone",
            body: "Your vault runs on this phone. It keeps a full copy of your notes and media."
        ),
        TutorialStep(
            anchor: relayActivity,
            title: "It sends your posts out",
            body: "When you post, your vault keeps a copy and sends it on to the public relays you picked. Watch it happen here."
        ),
        TutorialStep(
            anchor: relayAddress,
            title: "Personal vs public",
            body: "Public relays are shared servers that anyone can post to. Your vault is personal: only you can use it, from this phone and your own devices in Vault Mesh. Want it always on? Set up a mobile or desktop vault, a computer, box or spare phone that stays on. That part is optional."
        ),
    ]

    /// Shown while "I use Nostr" imports (Tory's draft, nostr-vault Tutorial
    /// thread 2026-10-07). No anchors: in setup they're the screen's own
    /// cards, and a replay from Settings shows them low and centred. The
    /// last "Ready" card with real counts belongs to the setup screen only.
    /// Vault wording as in `pocketRelay` above.
    static let importTour: [TutorialStep] = [
        TutorialStep(
            anchor: nil,
            title: "Your notes, your copy",
            body: "Your notes sit on relays you don't own, and any of those relays can delete them. Importing saves your own copy on this device."
        ),
        TutorialStep(
            anchor: nil,
            title: "A vault on your phone",
            body: "Nostr Vault keeps your vault on your phone, with all your notes and media. It sends your posts out to the relays you pick. Only you can use it: this phone, and your own devices in Vault Mesh."
        ),
        TutorialStep(
            anchor: nil,
            title: "Personal vs public relays",
            body: "Public relays are shared servers that everyone posts to. Your vault is personal and belongs to you alone. You post to it, and it sends your posts out to the public relays."
        ),
        TutorialStep(
            anchor: nil,
            title: "Want it always on?",
            body: "Set up a mobile or desktop vault: a computer, box or spare phone that stays on and keeps a copy of your vault. This is optional: your vault works fine on its own."
        ),
        TutorialStep(
            anchor: nil,
            title: "Your feed, your rules",
            body: "No algorithm picks for you. Your feeds are filtered through the people you follow, so spam stays out."
        ),
    ]
}

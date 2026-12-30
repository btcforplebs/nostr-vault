package com.nostrvault.tutorials

/** One card: what it says and which `Modifier.tutorialAnchor` it points at
 *  (iOS `TutorialStep`). When that anchor isn't on screen the card shows
 *  without a pointer. The wording matches iOS `TutorialContent.swift`. */
data class TutorialStep(val anchor: String?, val title: String, val body: String)

/** Shown in Settings → Tutorials. */
val TutorialID.title: String
    get() = when (this) {
        TutorialID.FILL_YOUR_VAULT -> "Fill Your Feed"
        TutorialID.FEEDS -> "Your Feeds"
        TutorialID.WOT -> "Your Web of Trust"
        TutorialID.VAULT -> "Your Vault"
        TutorialID.WALLET_CONNECT -> "Wallet Connect"
        TutorialID.POCKET_RELAY -> "Your Vault at Work"
        TutorialID.IMPORT_TOUR -> "How Your Vault Works"
    }

val TutorialID.summary: String
    get() = when (this) {
        TutorialID.FILL_YOUR_VAULT -> "Follow your first people and build your web of trust."
        TutorialID.FEEDS -> "What each feed shows and how to pick yours."
        TutorialID.WOT -> "The people you follow, how anyone reaches you, and keeping it fresh."
        TutorialID.VAULT -> "Everything you've posted, kept on this device."
        TutorialID.WALLET_CONNECT -> "Link a wallet so you can send zaps."
        TutorialID.POCKET_RELAY -> "What your vault keeps, and how it differs from public relays."
        TutorialID.IMPORT_TOUR -> "Your own copy, your vault, and public relays."
    }

/** The cards, in order. Empty for Fill your vault, which draws its own guide. */
val TutorialID.steps: List<TutorialStep>
    get() = when (this) {
        TutorialID.FEEDS -> TutorialContent.feeds
        TutorialID.WOT -> TutorialContent.wot
        TutorialID.VAULT -> TutorialContent.vault
        TutorialID.WALLET_CONNECT -> TutorialContent.walletConnect
        TutorialID.POCKET_RELAY -> TutorialContent.pocketRelay
        TutorialID.IMPORT_TOUR -> TutorialContent.importTour
        TutorialID.FILL_YOUR_VAULT -> emptyList()
    }

/** Whether it can run in this build. Settings lists only these, so Replay
 *  never starts a tutorial with nothing to draw. */
val TutorialID.isAvailable: Boolean
    get() = if (this == TutorialID.FILL_YOUR_VAULT) TutorialContent.FILL_YOUR_VAULT_HAS_GUIDE else steps.isNotEmpty()

/** The tutorial a "Next" button on this one's last card starts: the first
 *  available page tutorial after it, in iOS order. Null when there is none,
 *  so the last card just says Done. Fill your feed's last card hands over to
 *  Feeds. Passing over Wallet Connect once a wallet is linked is the
 *  runner's job (iOS `TutorialCenter.next(after:)`), not this list's. */
val TutorialID.next: TutorialID?
    get() {
        val index = TutorialContent.ORDER.indexOf(this)
        if (index < 0) return null
        return TutorialContent.ORDER.drop(index + 1).firstOrNull { it.isAvailable }
    }

object TutorialContent {
    /** The guide is `FillYourFeedOverlay`. */
    const val FILL_YOUR_VAULT_HAS_GUIDE = true

    /** The order the "Next: …" chain walks. The import tour isn't in it.
     *  Your Vault hands over to Vault in Your Pocket: its last card points
     *  at the Vault button that opens the dashboard. */
    val ORDER = listOf(
        TutorialID.FILL_YOUR_VAULT,
        TutorialID.FEEDS,
        TutorialID.WOT,
        TutorialID.VAULT,
        TutorialID.POCKET_RELAY,
        TutorialID.WALLET_CONNECT,
    )

    const val FEED_PICKER = "feeds.picker"

    /** The row of buttons at the top right of the feed. */
    const val FEED_TOOLBAR = "feeds.toolbar"

    /** Kept to what each corner does and how trust works: the picker lists
     *  the feeds itself. */
    val feeds = listOf(
        TutorialStep(
            FEED_PICKER, "Pick your feed",
            "Tap here to switch feeds. Nostr has no algorithm, so you decide what you see.",
        ),
        TutorialStep(
            FEED_TOOLBAR, "Tune this feed",
            "These buttons change what this feed shows, like reposts and replies. Each feed has its own set.",
        ),
        TutorialStep(
            FEED_TOOLBAR, "Global and your web of trust",
            "Switch to Global and a shield shows up here. It keeps Global to your web of trust (people you follow and the people they follow), so spam stays out. Tap it to see everyone.",
        ),
    )

    /** The WoT tab's globe, its magnifier, its layer menu and its flip to
     *  Web of Relays. Tal's stops (#451) in Tod's copy (nostr-vault Tutorial thread
     *  2026-10-09): "people you follow", never "graph" or "hops". The list
     *  button is left out on purpose. Search sits behind the magnifier and
     *  Rebuild lives in the layer menu, so the cards point there. */
    const val WOT_GLOBE = "wot.globe"
    const val WOT_SEARCH = "wot.search"
    const val WOT_LAYERS = "wot.layers"
    const val WOT_FLIP = "wot.flip"

    val wot = listOf(
        TutorialStep(
            WOT_GLOBE, "Your web of trust",
            "You're in the middle, and the people you follow sit around you. Tap a face to see how they reach you, then tap Their web to turn the globe to the people they follow.",
        ),
        TutorialStep(
            WOT_SEARCH, "Find someone",
            "Tap here and type any name to see how that person reaches you, either through someone you follow or \"Not in your web\". It's a quick way to know whether to trust an account.",
        ),
        TutorialStep(
            WOT_LAYERS, "Layers and rebuild",
            "Tap here to light up one part of your web, like only the people you follow. Rebuild your web sits at the bottom: it re-reads who you follow and loads pictures, and can take a few minutes.",
        ),
        TutorialStep(
            WOT_FLIP, "Web of Relays",
            "Tap here to flip to your relays: where your notes come in from, and where your posts go out. Tap the same spot to flip back.",
        ),
    )

    /** The Vault tab's dropdown pill and its floating Vault button. Each
     *  half carries them. Two cards since the Vault tab (Tod's copy,
     *  Nostr-Vault Marketing 2026-10-09); the button hands off to Vault in
     *  Your Pocket on the dashboard. */
    const val VAULT_MODES = "vault.modes"
    const val VAULT_RELAY = "vault.relay"

    val vault = listOf(
        TutorialStep(
            VAULT_MODES, "Your vault",
            "Everything you post, like, zap and save, kept right here on your phone. Tap here to choose what you see.",
        ),
        TutorialStep(
            VAULT_RELAY, "A real relay",
            "Your vault is a real Nostr relay, running on this phone. Tap Vault to watch it work.",
        ),
    )

    /** The wallet's "No Wallet Connected" card and its Connect button. Only
     *  shown with no wallet linked: its cards point at the empty card. */
    const val WALLET_EMPTY = "wallet.empty"
    const val WALLET_CONNECT_BUTTON = "wallet.connect"

    /** Zeus' own button names (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §5), the
     *  same text as Apple's, byte for byte (Tory, nv-android 7fa0aca5), except
     *  "Keep Zeus listening": each platform's card has only its own steps.
     *  No forced test zap: it ends at Connected (Logen 2026-12-11). */
    val walletConnect = listOf(
        TutorialStep(
            WALLET_EMPTY, "Zaps need a wallet",
            "Nostr Vault sends zaps from a wallet app you choose. We suggest Zeus: it's free, and it grows with you, from a simple ecash wallet to your own node.",
        ),
        TutorialStep(
            WALLET_EMPTY, "Set up Zeus",
            "Open Zeus and create a wallet. Write down your recovery words and keep them somewhere safe.",
        ),
        TutorialStep(
            WALLET_EMPTY, "Add some sats",
            "Receive at least 1,000 sats in Zeus. The budget you give Nostr Vault can't be more than what's in Zeus.",
        ),
        TutorialStep(
            WALLET_EMPTY, "Make the connection",
            "In Zeus, open Menu › Tools › Nostr Wallet Connect service › +. Name it Nostr Vault, choose Wallet Access, set Budget 1000, Budget Renewal Daily and Connection expiration Never. Tap Create Connection, then the copy icon.",
        ),
        TutorialStep(
            WALLET_EMPTY, "Keep Zeus listening",
            "Turn on Persistent Mode in Zeus's Nostr Wallet Connect settings, then restart Zeus.",
        ),
        TutorialStep(
            WALLET_CONNECT_BUTTON, "Paste it here",
            "Tap Paste link from Zeus. Nostr Vault says Connected within a few seconds.",
        ),
    )

    /** The Vault Dashboard's status card, the address in it, and the
     *  activity card under it. Tod's "vault in your pocket" copy: a personal
     *  relay and Blossom server, not a "pocket relay". */
    const val RELAY_STATUS = "relay.status"
    const val RELAY_ADDRESS = "relay.address"
    const val RELAY_ACTIVITY = "relay.activity"

    val pocketRelay = listOf(
        TutorialStep(
            RELAY_STATUS, "Your vault, on this phone",
            "Your vault runs on this phone. It keeps a full copy of your notes and media.",
        ),
        TutorialStep(
            RELAY_ACTIVITY, "It sends your posts out",
            "When you post, your vault keeps a copy and sends it on to the public relays you picked. Watch it happen here.",
        ),
        TutorialStep(
            RELAY_ADDRESS, "Personal vs public",
            "Public relays are shared servers that anyone can post to. Your vault is personal: only you can use it, from this phone and your own devices in Vault Mesh. Want it always on? Set up a mobile or desktop vault, a computer, box or spare phone that stays on. That part is optional.",
        ),
    )

    /** Shown while "I already use Nostr" imports. No anchors: in setup
     *  they're the screen's own cards, and a replay from Settings shows them
     *  low and centred. The last "Ready" card with real counts belongs to the
     *  setup screen only. */
    val importTour = listOf(
        TutorialStep(
            null, "Your notes, your copy",
            "Your notes sit on relays you don't own, and any of those relays can delete them. Importing saves your own copy on this device.",
        ),
        TutorialStep(
            null, "A vault on your phone",
            "Nostr Vault keeps your vault on your phone, with all your notes and media. It sends your posts out to the relays you pick. Only you can use it: this phone, and your own devices in Vault Mesh.",
        ),
        TutorialStep(
            null, "Personal vs public relays",
            "Public relays are shared servers that everyone posts to. Your vault is personal and belongs to you alone. You post to it, and it sends your posts out to the public relays.",
        ),
        TutorialStep(
            null, "Want it always on?",
            "Set up a mobile or desktop vault: a computer, box or spare phone that stays on and keeps a copy of your vault. This is optional: your vault works fine on its own.",
        ),
        TutorialStep(
            null, "Your feed, your rules",
            "No algorithm picks for you. Your feeds are filtered through the people you follow, so spam stays out.",
        ),
    )
}

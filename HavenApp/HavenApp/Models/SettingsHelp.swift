import Foundation

/// The words behind each setting's (i) button.
///
/// Keys match `SettingsHelp.kt` on Android — change a string in one and change
/// it in the other, so the two apps never describe a setting differently.
/// Keep each entry to one or two plain sentences; anything longer belongs in
/// a guide, not under a switch.
enum SettingsHelp: String, CaseIterable {
    // Relay status card
    case relayStatus = "relay.status"

    // Account
    case accountAccounts = "account.accounts"
    case accountSigning = "account.signing"
    case accountRevealKey = "account.revealKey"
    case accountBlocked = "account.blocked"
    case accountFollowingBackup = "account.followingBackup"
    case walletNWC = "wallet.nwc"
    case walletDefaultZap = "wallet.defaultZap"
    case walletZapButtons = "wallet.zapButtons"
    case walletBitcoin = "wallet.bitcoin"
    case walletBuiltIn = "wallet.builtIn"
    case walletMints = "wallet.mints"

    // Feed & Display
    case feedReposts = "feed.reposts"
    case feedReplies = "feed.replies"
    case feedAutoLoad = "feed.autoLoad"
    case postSendDelay = "post.sendDelay"
    case feedRelays = "feed.relays"
    case feedSearchRelays = "feed.searchRelays"
    case displayTextSize = "display.textSize"
    case displayTabBarAnimation = "display.tabBarAnimation"
    case displayNewPostsPill = "display.newPostsPill"
    case displayThreadedLines = "display.threadedLines"
    case displayZapsOnly = "display.zapsOnly"
    case displayDefaultReaction = "display.defaultReaction"
    case mediaAutoplay = "media.autoplay"

    // Privacy
    case privacyVertex = "privacy.vertex"
    case privacyFanfares = "privacy.fanfares"

    // Notifications
    case notifyEnable = "notify.enable"
    case notifyFeedNotes = "notify.feedNotes"
    case notifyPerAccount = "notify.perAccount"

    // Sharing
    case shareDMRelays = "share.dmRelays"
    case shareBroadcast = "share.broadcast"
    case shareMediaServers = "share.mediaServers"
    case shareAutoMirror = "share.autoMirror"
    case shareFIPS = "share.fips"

    // Your Vault Relay
    case relaySync = "relay.sync"
    case relayDomain = "relay.domain"
    case relayPort = "relay.port"
    case relayWotDepth = "relay.wotDepth"
    case relayMinFollowers = "relay.minFollowers"
    case relayWotRefresh = "relay.wotRefresh"
    case relayImport = "relay.import"
    case relayBackup = "relay.backup"
    case relayAutoStart = "relay.autoStart"
    case relayExternal = "relay.external"

    // Advanced
    case advPow = "adv.pow"
    case advDatabase = "adv.database"
    case advLogLevel = "adv.logLevel"
    case advFactoryReset = "adv.factoryReset"

    /// Names the setting in the popover heading and the button's VoiceOver label.
    var title: String {
        switch self {
        case .relayStatus: return "Your Vault"
        case .accountAccounts: return "Accounts"
        case .accountSigning: return "Signing"
        case .accountRevealKey: return "Reveal Key"
        case .accountBlocked: return "Blocked"
        case .accountFollowingBackup: return "Following Backup"
        case .walletNWC: return "Wallet Connect"
        case .walletDefaultZap: return "Default amount"
        case .walletZapButtons: return "Zap buttons on posts"
        case .walletBitcoin: return "Bitcoin Address"
        case .walletBuiltIn: return "Built-in Wallet"
        case .walletMints: return "Mints"
        case .feedReposts: return "Reposts"
        case .feedReplies: return "Replies"
        case .feedAutoLoad: return "Auto-Load"
        case .postSendDelay: return "Send Delay"
        case .feedRelays: return "Feed Relays"
        case .feedSearchRelays: return "Search Relays"
        case .displayTextSize: return "Text Size"
        case .displayTabBarAnimation: return "Collapse Menu on Scroll"
        case .displayNewPostsPill: return "New Posts Pill"
        case .displayThreadedLines: return "Threaded View Lines"
        case .displayZapsOnly: return "Zaps Only"
        case .displayDefaultReaction: return "Default Reaction"
        case .mediaAutoplay: return "Autoplay Videos"
        case .privacyVertex: return "Follower Counts from Vertex"
        case .privacyFanfares: return "Check Fanfares Articles"
        case .notifyEnable: return "Notifications"
        case .notifyFeedNotes: return "New Notes"
        case .notifyPerAccount: return "Alerts per Account"
        case .shareDMRelays: return "DM Relays"
        case .shareBroadcast: return "Broadcast"
        case .shareMediaServers: return "Media Servers"
        case .shareAutoMirror: return "Auto-Mirror Media"
        case .shareFIPS: return "Mesh Address"
        case .relaySync: return "Sync"
        case .relayDomain: return "Domain"
        case .relayPort: return "Port"
        case .relayWotDepth: return "Follow Distance"
        case .relayMinFollowers: return "Minimum Followers"
        case .relayWotRefresh: return "Trust Refresh"
        case .relayImport: return "Import"
        case .relayBackup: return "Backup & Restore"
        case .relayAutoStart: return "Auto-Start"
        case .relayExternal: return "External Relay"
        case .advPow: return "Proof of Work"
        case .advDatabase: return "Database"
        case .advLogLevel: return "Log Level"
        case .advFactoryReset: return "Factory Reset"
        }
    }

    var text: String {
        switch self {
        case .relayStatus: return "The relay on this device stores your notes and media locally."
        case .accountAccounts: return "Add multiple accounts and switch between them anytime."
        case .accountSigning: return "Sign with a key on this device, or approve posts from a separate signer app."
        case .accountRevealKey: return "Shows your secret key after verifying it's you."
        case .accountBlocked: return "Hides blocked accounts from your feed. For your main account, also blocks them from posting to your relay."
        case .accountFollowingBackup: return "Saves snapshots of your follow list as it changes, and can restore an older one."
        case .walletNWC: return "Connects an outside wallet so you can send zaps."
        case .walletDefaultZap: return "Sets the sats amount used when you zap with one tap."
        case .walletZapButtons: return "Shows a zap button under posts, live streams and articles. Turns on by itself when you connect your first wallet."
        case .walletBitcoin: return "Generates a Bitcoin address from your Nostr key."
        case .walletBuiltIn: return "Keeps small amounts in the app, held by mints you pick."
        case .walletMints: return "A mint holds the sats in your built-in wallet. Spread them across more than one you trust."
        case .feedReposts: return "Show reposts in your feed."
        case .feedReplies: return "Show replies in your feed."
        case .feedAutoLoad: return "Adds new posts to your feed as they arrive, instead of waiting for you to tap."
        case .postSendDelay: return "How long posts, replies, reposts and deletes wait before going out, so you can undo or edit them. Off sends right away with no undo."
        case .feedRelays: return "Relays your feed pulls posts from. Separate from your own relay."
        case .feedSearchRelays: return "Relays used for global search on this device."
        case .displayTextSize: return "Adjusts how large text appears throughout the app."
        case .displayTabBarAnimation: return "Folds the menu and the top bar away as you scroll down, and brings them back as you scroll up. Turn it off to keep them full size."
        case .displayNewPostsPill: return "Shows a pill with the number of new posts waiting above your feed. Turned off, pull down to refresh to load them."
        case .displayThreadedLines: return "How many lines of text show in Threaded View. Replies show one line fewer than the post that starts the thread."
        case .displayZapsOnly: return "Hides likes and reactions, and turns off their notifications."
        case .displayDefaultReaction: return "Sets which emoji is used for one-tap reactions."
        case .mediaAutoplay: return "Plays videos automatically as you scroll."
        case .privacyVertex: return "When you open someone's profile, asks Vertex (vertexlab.io) how many followers they have. The request is signed by your key, so Vertex learns whose profiles you open."
        case .privacyFanfares: return "When a Fanfares article shows, asks Fanfares whether you have bought it. The request is signed by your key and names the article. Off, you check with a tap."
        case .notifyEnable: return "Turns on notifications, made on this device by your relay — no outside push server involved."
        case .notifyFeedNotes: return "Notifies you when new notes appear in your feed."
        case .notifyPerAccount: return "Choose which alerts (mentions, replies, DMs, zaps, reactions, reposts, new followers) each account gets."
        case .shareDMRelays: return "Relays your encrypted DMs are sent to and read from."
        case .shareBroadcast: return "Copies your notes to public relays so more people can find them."
        case .shareMediaServers: return "Extra servers that keep copies of your media."
        case .shareAutoMirror: return "Downloads your own media from those servers so it works offline."
        case .shareFIPS: return "Publishes an address so others can find your media directly."
        case .relaySync: return "Address of your relay on a Mac or server. Notes posted there appear here too."
        case .relayDomain: return "Public address for your relay. Leave blank to keep it local-only."
        case .relayPort: return "Network port your relay uses. Default is 3355."
        case .relayWotDepth: return "How far from you someone can be and still reach your inbox. 1 hop is the people you follow. 2 hops adds the people they follow. Lower is more private."
        case .relayMinFollowers: return "Minimum followers someone needs before they can reach your inbox."
        case .relayWotRefresh: return "How often your trust list is recalculated."
        case .relayImport: return "Pulls in your past notes and mentions from other relays, starting at a chosen date."
        case .relayBackup: return "Saves or restores your notes and media as a file. Briefly pauses the relay."
        case .relayAutoStart: return "Starts your relay automatically when the device turns on."
        case .relayExternal: return "Uses another app's relay instead of the built-in one. Pauses notifications and broadcasting."
        case .advPow: return "Adds extra computation to your posts to discourage spam. Slower to send, harder to spam."
        case .advDatabase: return "Shows which storage engine your relay uses. View only."
        case .advLogLevel: return "How much detail your relay writes to its logs. Takes effect after restart."
        case .advFactoryReset: return "Stops your relay and permanently deletes all its data and settings."
        }
    }
}

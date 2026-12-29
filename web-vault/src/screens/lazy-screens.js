// Every screen but the Feed, split out of the boot bundle (lazy.jsx). FeedScreen stays in it: it is the screen nearly
// every visit opens on, and so does the Guest app: the sign-in screen is what a visitor who isn't signed in lands on.
// Settings, the guest app (a signed-in visit only needs it after signing out) and the bring-over step are split out
// too; sign-out's question on the unlock screen loads Settings' resetBrowser on the click (main.jsx UnlockScreen).
import { h } from "preact"
import { SheetFailed, lazyScreen } from "./lazy.jsx"
import { Splash } from "../components/Loading.jsx"

export const ComposeScreen = lazyScreen("ComposeScreen", () => import("./ComposeScreen.jsx"))
export const ProfileScreen = lazyScreen("ProfileScreen", () => import("./ProfileScreen.jsx"))
export const PersonScreen = lazyScreen("PersonScreen", () => import("./PersonScreen.jsx"))
export const BoxDevicesPage = lazyScreen("BoxDevicesPage", () => import("./devices/box/BoxDevicesPage.jsx"))
export const NotificationsScreen = lazyScreen("NotificationsScreen", () => import("./NotificationsScreen.jsx"))
export const ThreadScreen = lazyScreen("ThreadScreen", () => import("./ThreadScreen.jsx"))
export const MessagesScreen = lazyScreen("MessagesScreen", () => import("./MessagesScreen.jsx"))
export const ConversationScreen = lazyScreen("ConversationScreen", () => import("./ConversationScreen.jsx"))
export const GroupChatScreen = lazyScreen("GroupChatScreen", () => import("./GroupChatScreen.jsx"))
// The copy-and-sign-out screen for an old key kept in this browser (signer/local.js): only that account ever loads it.
export const LocalKeyExit = lazyScreen("LocalKeyExit", () => import("./LocalKeyExit.jsx"))
// A new person's first steps, for a key the Linux app just made (net/new-person.js): only they ever load it.
export const NewPersonScreen = lazyScreen("NewPersonScreen", () => import("./new-person/NewPersonScreen.jsx"), { fallback: () => h(Splash, null, "Opening Nostr Vault…") })
export const VaultScreen = lazyScreen("VaultScreen", () => import("./VaultScreen.jsx"))
export const AccountsScreen = lazyScreen("AccountsScreen", () => import("./AccountsScreen.jsx"))
export const WalletScreen = lazyScreen("WalletScreen", () => import("./WalletScreen.jsx"))
export const WotScreen = lazyScreen("WotScreen", () => import("./WotScreen.jsx"))
export const BookmarksScreen = lazyScreen("BookmarksScreen", () => import("./BookmarksScreen.jsx"))
export const SongPublishScreen = lazyScreen("SongPublishScreen", () => import("./song/SongPublishScreen.jsx"))
export const PodcastShowScreen = lazyScreen("PodcastShowScreen", () => import("./podcasts/PodcastShowScreen.jsx"))
export const PodcastEpisodeScreen = lazyScreen("PodcastEpisodeScreen", () => import("./podcasts/PodcastEpisodeScreen.jsx"))
export const EmojiScreen = lazyScreen("EmojiScreen", () => import("./emoji/EmojiScreen.jsx"))
export const SettingsScreen = lazyScreen("SettingsScreen", () => import("./SettingsScreen.jsx"))
export const GuestApp = lazyScreen("GuestApp", () => import("../guest/GuestApp.jsx"), { fallback: () => h(Splash, null, "Opening Nostr Vault…") })
// A sheet over the screen, not a screen: nothing in its place while it loads, as before.
// Compose's "pick from your Vault" sheet (compose/VaultMediaPicker.jsx): Media's grid, loaded when it is opened.
export const ComposeVaultPicker = lazyScreen("VaultMediaPicker", () => import("./compose/VaultMediaPicker.jsx"), { fallback: () => null, failed: SheetFailed })
export const VaultDashboard = lazyScreen("VaultDashboard", () => import("./VaultDashboard.jsx"), { fallback: () => null, failed: () => null })
// The desktop layout too: it drags the desktop space's own screens (LiveVault, MessagesPeek) with it, which a phone
// never shows. Its chunk lands while the boot splash (main.jsx, until Haven starts) still covers the page, and on a
// slow link after it: the splash again then, not an empty page.
export const DesktopShell = lazyScreen("DesktopShell", () => import("../desktop/DesktopShell.jsx"), { fallback: () => h(Splash, null, "Opening Nostr Vault…") })
// Feed, Thread and someone's Profile as napplets when the switch is on (plan P4): the runtime loads only then.
export const ReaderPane = lazyScreen("ReaderPane", () => import("../napplet/ReaderPane.jsx"))
// Vault › Media as the Media napplet when the switch is on (plan P5).
// The WoT tab as the WoT napplet when the switch is on (plan P6).
export const WotPane = lazyScreen("WotPane", () => import("../napplet/WotPane.jsx"))
// Messages as the Messages napplet when the switch is on (plan P7).
export const MessagesPane = lazyScreen("MessagesPane", () => import("../napplet/MessagesPane.jsx"))
export const MediaPane = lazyScreen("MediaPane", () => import("../napplet/MediaPane.jsx"))
// Settings' list and plain preference pages as the Settings napplet when the switch is on (one plan step 10a).
export const SettingsPane = lazyScreen("SettingsPane", () => import("../napplet/SettingsPane.jsx"))
// Compose's emoji panel when napplets are on (src/napplet/flag.js, plan P2): the napplet runtime, only when opened.
export const ComposeEmoji = lazyScreen("ComposeEmoji", () => import("../napplet/ComposeEmoji.jsx"), { fallback: () => null, failed: SheetFailed })

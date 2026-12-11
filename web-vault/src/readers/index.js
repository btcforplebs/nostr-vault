// Feeds that draw their own list under the Feed picker (iPhone FeedMode entries like Articles or Live).
// Each is { id, label, Screen }: id is the FeedMode name lowercased (net/feeds.js FEED_ORDER), Screen takes { ctx }.
// Each reader is its own chunk, fetched when its feed is first picked (screens/lazy.jsx): Music, Live, Marketplace and the
// rest were in the boot bundle every signed-in visit downloaded and parsed, though most visits never open one.
// While one loads, placeholder rows under the picker, not a second screen box inside the Feed's.
import { h } from "preact"
import { lazyScreen } from "../screens/lazy.jsx"
import { SkeletonList } from "../components/Loading.jsx"

const rows = { fallback: () => h(SkeletonList, { label: "Loading…" }) }

const ArticlesScreen = lazyScreen("ArticlesScreen", () => import("./ArticlesScreen.jsx"), rows)
const RecipesScreen = lazyScreen("RecipesScreen", () => import("./RecipesScreen.jsx"), rows)
const LiveScreen = lazyScreen("LiveScreen", () => import("./LiveScreen.jsx"), rows)
const AudioScreen = lazyScreen("AudioScreen", () => import("./AudioScreen.jsx"), rows)
const MarketplaceScreen = lazyScreen("MarketplaceScreen", () => import("./MarketplaceScreen.jsx"), rows)
const PollsScreen = lazyScreen("PollsScreen", () => import("./PollsScreen.jsx"), rows)
const ReelsScreen = lazyScreen("ReelsScreen", () => import("./ReelsScreen.jsx"), rows)
const ByPersonScreen = lazyScreen("ByPersonScreen", () => import("./ByPersonScreen.jsx"), rows)

export const READERS = [
  // By person (net/by-person.js): followed people who posted this week (read ones stay, no count), newest first; read from Haven /feed like Following.
  { id: "byperson", label: "By person", Screen: ByPersonScreen },
  { id: "reels", label: "diVines", Screen: ReelsScreen },
  { id: "articles", label: "Articles", Screen: ArticlesScreen },
  { id: "recipes", label: "Recipes", Screen: RecipesScreen },
  { id: "marketplace", label: "Marketplace", Screen: MarketplaceScreen },
  { id: "live", label: "Live", Screen: LiveScreen },
  { id: "polls", label: "Polls", Screen: PollsScreen },
  // Audio (plan B1): Music + Podcasts tabs. The id stays "music", so a saved Music choice still loads.
  { id: "music", label: "Audio", Screen: AudioScreen },
]

// Feeds that draw their own list under the Feed picker (iPhone FeedMode entries like Articles or Live).
// Each is { id, label, Screen }: id is the FeedMode name lowercased (net/feeds.js FEED_ORDER), Screen takes { ctx }.
import { ArticlesScreen } from "./ArticlesScreen.jsx"
import { RecipesScreen } from "./RecipesScreen.jsx"
import { LiveScreen } from "./LiveScreen.jsx"
import { AudioScreen } from "./AudioScreen.jsx"
import { MarketplaceScreen } from "./MarketplaceScreen.jsx"
import { PollsScreen } from "./PollsScreen.jsx"
import { ReelsScreen } from "./ReelsScreen.jsx"
import { ByPersonScreen } from "./ByPersonScreen.jsx"

export const READERS = [
  // By person (net/by-person.js): followed people with new posts, newest first; read from Haven /feed like Following.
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

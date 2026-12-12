// Which of the five tabs a screen belongs to, so the bar lights the tab you reached it from, as on the phone.
// Someone else's profile lights WoT, where people are found (Logen 12-02: Search left; Messages took its place).
// Screens not listed here (a thread, Compose) light no tab.
const PARENT = { dm: "messages", bookmarks: "vault", emoji: "vault", apps: "vault", notifications: "vault", relay: "vault", devices: "vault", settings: "profile", accounts: "profile", wallet: "profile" }
export const tabOf = (route, otherProfile = false) => otherProfile ? "wot" : PARENT[route] ?? route

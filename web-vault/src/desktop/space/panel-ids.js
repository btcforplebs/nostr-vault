// Your space's panel ids, in their default order, apart from panels.js (which pulls in the panels' views) so the saved
// layout's code and its tests can use them. The ids are shared with the iPad, so never rename one; panels.js lists the
// same ids in the same order (test/space-layout.test.mjs checks).
export const PANEL_IDS = ["live-vault", "wot-mini", "messages", "my-devices", "on-this-day"]
// "live-now" (Live now) was dropped 12-02 (Logen: the red ring on avatars is live's only home); a saved layout keeps
// the id, undrawn (space-layout.js).

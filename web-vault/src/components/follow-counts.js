// The list behind a profile's two numbers (Logen 2026-12-02, 098b4597: "correct the popup for the following/follower
// list"). Its tabs carry the header's very numbers and words (outside-web.js followersLabel: "N in web of trust" with
// Follower Counts from Vertex off, "M in network" with it on, Logen 8bc5402e), and it says "Showing X of N" when it has
// fewer rows than the number it was opened from (Vertex lists only its top 100 followers, net/vertex.js TOP_LIMIT).

/** The line under the popup's tabs when it lists fewer rows than `count` ({ n, text }), else "". */
export function showingLine(rows, count) {
  return rows > 0 && Number.isInteger(count?.n) && rows < count.n ? `Showing ${rows.toLocaleString("en-US")} of ${count.text}` : ""
}

/** The Followers tab's line when it has no rows: only Vertex lists followers (relays give a count, not the people). */
export function followersEmptyText({ vertexOn = false, localKey = false, asked = false } = {}) {
  if (!vertexOn) return "Turn on Follower Counts from Vertex in Settings › Appearance to see who follows."
  if (!localKey) return "Vertex can only be asked with a key kept in this browser."
  return asked ? "Vertex didn't list any followers." : "Asking Vertex…"
}

/** The Following tab's line when it has no rows: `list` null means the follow list hasn't been read yet; an empty
 *  list that was read means they follow nobody (Tod 2026-12-02, e7535fdc). */
export const followingEmptyText = list => (list == null ? "Their follow list hasn't been read yet." : "Not following anyone.")

/** A tab's title: "In web of trust" from "in web of trust". */
export const tabTitle = words => words.charAt(0).toUpperCase() + words.slice(1)

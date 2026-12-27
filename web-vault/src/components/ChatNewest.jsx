// The button down to the newest message while you read older ones (components/chat-pages.js): "New messages" once
// someone wrote below, "Newest messages" when a quote or a search result took you to an older page. `bare`: a chat with no
// message box to sit on.
const DOWN = <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 5v14M5 12l7 7 7-7" /></svg>

export function ChatNewest({ pages, bare = false }) {
  if (!pages.newest) return null
  const fresh = pages.newest === "new"
  const button = <button type="button" class={`chat-newest${fresh ? " new" : ""}`} onClick={pages.toNewest}>{DOWN}{fresh ? "New messages" : "Newest messages"}</button>
  return bare ? <div class="chat-newest-bare">{button}</div> : button
}

// Your ranking: the file from your desktop Vault that opens Hop 3, 4 and 5 (net/rank-copy-import.js checks it,
// net/rank-copy-store.js keeps it). RankFileSheet is the sheet over the Web of Trust tab, opened from a greyed hop,
// from the layer menu, and by #/wot?ranking=1 (Settings › Who Can Reach You). RankFileLink is that Settings row.
// The words say where the apps' button is (iPhone and iPad SaveRankingRow.swift, its Mac place MacSpaceColumn.swift,
// Android SaveRankingRow.kt). A box has none and needs none: its page gets the box's own ranking by itself
// (box/box-rank.js), the sheet says how that went, and a file is the fallback.
import { useEffect, useRef, useState } from "preact/hooks"
import { createPortal } from "preact/compat"
import { Section, Row, RowButton } from "./dashboard/parts.jsx"
import { followLists } from "../net/wot.js"
import { checkRankFile } from "../net/rank-copy-import.js"
import { rankCopyFor, onRankCopy, keepRankCopy, removeRankCopy } from "../net/rank-copy-store.js"
import { boxRank, boxRankSays, isBoxRank } from "../box/box-rank.js"
import { HOP_LAYERS, isLocked, LOCKED_LINE } from "../net/wot-hop-layers.js"
if (import.meta.env) import("../styles/dashboard.css")

export const RANK_HREF = "#/wot?ranking=1"
const ASKS = /^#\/wot\?(.*&)?ranking=1(&|$)/
/** Whether the address asks for the sheet; the flag is taken out of it, so Back and a reload don't open it again. */
export function spendRanking(loc = globalThis.location, hist = globalThis.history) {
  if (!ASKS.test(loc?.hash ?? "")) return false
  hist?.replaceState(hist.state, "", "#/wot")
  return true
}

/** "Dec 20, 2026", from the copy's builtAt. */
export const rankDate = copy => new Date(copy.builtAt * 1000).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" })

function useRankCopy(me) {
  const [, bump] = useState(0)
  useEffect(() => onRankCopy(() => bump(n => n + 1)), [])
  return rankCopyFor(me)
}

/** On a box: { now, check, look } of the page's box-rank.js check; null elsewhere. */
function useBoxRank() {
  const rank = boxRank()
  const [, bump] = useState(0)
  useEffect(() => rank?.subscribe(() => bump(n => n + 1)), [rank])
  return rank
}

/** What an added ranking opened: every hop, or which ones it has nobody for. */
export function opened(outer) {
  const shut = HOP_LAYERS.filter(([id]) => isLocked(outer, id)).map(([, title]) => title)
  if (!shut.length) return "Hops 3 to 5 are open."
  if (shut.length === HOP_LAYERS.length) return "This ranking has nobody past Hop 2, so Hops 3 to 5 stay closed."
  return `This ranking has nobody at ${shut.join(" or ")}, so ${shut.length === 1 ? "it stays" : "they stay"} closed.`
}

/** `outer`: the far rings now (useWotOuter). On the body: inside the desktop's main column (isolated, vault-light.css)
 *  the panels beside it drew over the sheet. */
export const RankFileSheet = props => createPortal(<Sheet {...props} />, document.body)

function Sheet({ ctx, outer, onClose }) {
  const me = ctx.session.pubkey, { account } = ctx
  const copy = useRankCopy(me)
  const box = useBoxRank()
  const says = box && boxRankSays(box.now, !!copy)
  const boxes = !!box && isBoxRank(box.now, copy)
  useEffect(() => { if (!copy) box?.look() }, [box])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState("")
  const picker = useRef(null)
  useEffect(() => {
    const key = e => { if (e.key === "Escape") onClose() }
    addEventListener("keydown", key)
    return () => removeEventListener("keydown", key)
  }, [])
  const run = async work => {
    setBusy(true); setError("")
    try { setError(await work() ?? "") } catch { setError("That didn't work. Try again.") }
    setBusy(false)
  }
  const add = file => run(async () => {
    const follows = account.follows.filter(pk => pk !== me)
    const got = await checkRankFile(file, async () => ({ account: me, follows, loaded: !!account.loaded, lists: follows.length ? await followLists(me, follows) : new Map() }))
    if (got.error) return copy ? `${got.error} The ranking you had is still here.` : got.error
    const { shown, kept, older } = await keepRankCopy(me, got.data)
    if (!shown) return "This account was signed out in another tab, so the ranking wasn't added."
    if (!kept) return `Added, but this browser wouldn't save it. When you close or reload this page, ${older ? "the ranking you had before comes back" : "it goes"}.`
  })
  const remove = () => run(async () => {
    try { await removeRankCopy(me) } catch { return "The ranking couldn't be removed from this browser. Try again." }
  })
  return (
    <div class="dash-sheet" data-theme="dark" role="dialog" aria-modal="true" aria-labelledby="rank-file-title">
      <div class="dash-scrim" onClick={onClose} />
      <div class="dash-panel" style={{ height: "auto" }}>
        <header class="dash-bar-top">
          <span />
          <h2 id="rank-file-title">Your ranking</h2>
          <button type="button" class="dash-link done" onClick={onClose} autofocus>Done</button>
        </header>
        <div class="dash-scroll">
          <Section title="Hops 3 to 5">
            <Row icon="people" state={copy ? "done" : "info"} title={copy ? `Ranking from ${rankDate(copy)}` : "No ranking here yet"}
              detail={copy ? opened(outer) : box && box.now.state !== "notFirst" ? (says ? "It comes from your box." : "Asking your box for it…") : `${LOCKED_LINE}. If you have the ranking file, add it here.`}>
              {box && box.now.state !== "notFirst" && <RowButton title="Check again" busy={box.now.asking} onClick={() => box.check()} />}
              {copy && !boxes && <RowButton title="Remove" disabled={busy} onClick={remove} />}
              {!boxes && <RowButton title={copy ? "Replace" : "Add file"} busy={busy} onClick={() => picker.current?.click()} />}
            </Row>
          </Section>
          <input ref={picker} type="file" accept=".json,application/json" hidden aria-label="Ranking file"
            onChange={e => { const f = e.currentTarget.files?.[0]; e.currentTarget.value = ""; if (f) add(f) }} />
          {error && <p class="dash-note error" role="alert">{error}</p>}
          {busy && <p class="dash-note" role="status">Checking…</p>}
          {says && <p class="dash-note" role="status">{says}</p>}
          {box ? <BoxNotes boxes={boxes} /> : <FileNotes />}
        </div>
      </div>
    </div>
  )
}

const BoxNotes = ({ boxes }) => <>
  <p class="dash-note">Your box works out this ranking from public follow lists and gives it to this page by itself, about once a day. Only the account the box was set up for gets it.</p>
  {!boxes && <p class="dash-note">You can also add the ranking file from another desktop Vault. {CHECK_NOTE}</p>}
</>

const CHECK_NOTE = "Only add a file from your own Vault: this page leaves out anyone at Hops 1 and 2 it can't match to your follows and their lists, but it can't check the people further out. The file stays in this browser and isn't uploaded."

const FileNotes = () => <>
  <p class="dash-note">A desktop Vault, on a Mac or a box, works out this ranking from public follow lists. To get the file, update the Nostr Vault app to the newest version and look for “Save ranking for the web”. It shows once that device has your ranking.</p>
  <p class="dash-note">iPhone, iPad and Android: WoT tab › My Web › Desktop Vault. Mac: beside your feed, Your space › Trust ranking. A box has no button of its own: save the file from a phone or tablet paired with it.</p>
  <p class="dash-note">{CHECK_NOTE} It doesn't update by itself. If people at Hop 2 are missing, let your web finish loading, then add the file again.</p>
</>

/** The Settings row under Follow Distance: opens the sheet over the Web of Trust tab. */
export function RankFileLink({ me }) {
  const copy = useRankCopy(me), box = useBoxRank()
  return (
    <a class="settings-row static" href={RANK_HREF}>
      <span class="settings-title">Your ranking</span>
      <span class="muted">{copy ? `From ${rankDate(copy)}` : box ? "Not here yet" : "Add a file"}</span>
    </a>
  )
}

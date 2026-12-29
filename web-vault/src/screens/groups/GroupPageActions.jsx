// The buttons under a group's name (Apple Views/Groups/GroupPageActions.swift). In it: Open chat, notifications and
// share. Not in it: one way in. The tap is the consent, because a join is a signed event that says you're a member:
// - Open group: Join (one tap).
// - Invite only: Join with code (a link's code already filled in) or Request to join. A request the relay took but no
//   admin has approved stays here as "Requested · waiting for an admin", with Cancel.
// - Details the relay hides (a private group before sign-in): the code and the request; an open group still lets the
//   request straight in.
import { useState } from "preact/hooks"
import { GroupMuteMenu } from "../../components/GroupMuteMenu.jsx"
import { cancelRequest, forgetRequest, joinGroup, READ_ONLY } from "../../net/groups.js"
import { groupKey } from "../../net/group-ref.js"
import { groupShareText } from "../../net/group-link.js"
import { groupSeen } from "../../net/group-seen.js"
import { joinActions, newCount } from "../../net/group-page.js"
import { PageIcon } from "./GroupPageParts.jsx"

/** Share, as a round button: the phone's share sheet when there is one, else the clipboard. */
function ShareRound({ name, groupRef: ref, relayKey }) {
  const [copied, setCopied] = useState(false)
  const share = async () => {
    const text = groupShareText(name, ref, relayKey)
    try { if (navigator.share) { await navigator.share({ text }); return } } catch (e) { if (e?.name === "AbortError") return }
    try { await navigator.clipboard.writeText(text); setCopied(true); setTimeout(() => setCopied(false), 2000) } catch { setCopied(false) }
  }
  return <>
    <button type="button" class="gp-round" aria-label="Share group" title="Share group" onClick={share}><PageIcon name="share" size={19} /></button>
    {copied && <span class="gp-copied small" role="status">Link copied</span>}
  </>
}

export function GroupPageActions({ groupRef: ref, st, g, name, inGroup, trouble, code: given = "", onOpenChat, onJoined, join = joinGroup }) {
  const [code, setCode] = useState(given)
  const [typing, setTyping] = useState(!!given)
  const [busy, setBusy] = useState("") // "" | "join" | "request" | "cancel"
  const [err, setErr] = useState("")
  const [cancelFailed, setCancelFailed] = useState(false)
  const share = <ShareRound name={name} groupRef={ref} relayKey={g.relayKey(ref.relay)} />
  if (inGroup) {
    const fresh = newCount(st?.messages, groupSeen(g.me)[groupKey(ref)])
    return (
      <div class="gp-actions">
        <button type="button" class="primary gp-wide" onClick={onOpenChat}><PageIcon name="chat" />Open chat{fresh > 0 && <span class="gp-new">{fresh} new</span>}</button>
        <GroupMuteMenu me={g.me} groupKey={groupKey(ref)} name={name} />
        {share}
      </div>
    )
  }
  const acts = joinActions({ info: st?.info, loading: !st?.info && !st?.metadataLoaded && !trouble, canSign: g.canSign,
    requested: g.requests.some(r => groupKey(r.ref) === groupKey(ref)) })
  const go = async (what, withCode) => {
    setBusy(what); setErr("")
    const r = await join(ref, withCode)
    setBusy("")
    if (r.state === "joined") onJoined?.()
    // Requested: the waiting line shows.
    else if (r.state === "failed") setErr(r.reason)
  }
  const cancel = async () => {
    setBusy("cancel"); setErr(""); setCancelFailed(false)
    const r = await cancelRequest(ref)
    setBusy("")
    if (r.state !== "sent") { setErr(r.reason); setCancelFailed(true) }
  }
  const joining = busy === "join" ? "Joining…" : null
  return (
    <div class="gp-join">
      {(acts.readOnly || acts.loading || acts.join) && <div class="gp-actions">
        <button type="button" class="primary gp-wide" disabled={!acts.join || !!busy} aria-busy={!!joining || undefined} onClick={() => go("join", code.trim())}>{joining ?? "Join"}</button>
        {share}
      </div>}
      {acts.code && (
        <form onSubmit={e => { e.preventDefault(); if (!typing) setTyping(true); else if (code.trim()) go("join", code.trim()) }}>
          {typing && <input class="gp-code" value={code} onInput={e => setCode(e.currentTarget.value)} ref={el => { if (el && !given && !code) el.focus() }}
            autocomplete="off" autocapitalize="none" spellcheck={false} aria-label="Invite code" placeholder="Invite code" />}
          <div class="gp-actions">
            <button type="submit" class="primary gp-wide" disabled={!!busy || (typing && !code.trim())} aria-busy={!!joining || undefined}>{joining ?? <><PageIcon name="key" />Join with code</>}</button>
            <button type="button" class="gp-wide gp-tinted" disabled={!!busy} aria-busy={busy === "request" || undefined} onClick={() => go("request", "")}>{busy === "request" ? "Asking the relay…" : "Request to join"}</button>
          </div>
        </form>
      )}
      {acts.waiting && <>
        <p class="gp-waiting" role="status">Requested · waiting for an admin</p>
        <div class="gp-actions"><button type="button" class="gp-wide gp-tinted" disabled={!!busy || !g.canSign} aria-busy={busy === "cancel" || undefined} onClick={cancel}>{busy === "cancel" ? "Cancelling…" : "Cancel request"}</button></div>
      </>}
      {err ? <p class="error small" role="alert">{err}{cancelFailed && <> <button type="button" class="link" onClick={() => { forgetRequest(ref); setErr(""); setCancelFailed(false) }}>Remove it from this list anyway</button></>}</p>
        : acts.readOnly ? <p class="gp-foot">{READ_ONLY}</p>
        : acts.waiting ? <p class="gp-foot">The group's relay has your request. Nostr Vault can't approve requests yet, so ask an admin for an invite code.</p>
        : acts.request && st?.info ? <p class="gp-foot">Request to join asks the admins without a code.</p> : null}
    </div>
  )
}

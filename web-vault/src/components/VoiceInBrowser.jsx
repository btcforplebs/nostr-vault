// The voice room in the Linux window: it is in the default browser (net/voice-handoff.js), so this says so, with the
// link to open again or copy. The page can't tell whether a browser really opened, so the link is always there.
import { useEffect, useRef, useState } from "preact/hooks"
import { copyText } from "../net/copy-text.js"
import { openVoiceInBrowser, voiceHandoffUrl } from "../net/voice-handoff.js"

/** `opened`: Join just opened the browser; false when the room was only looked at (the presence strip). */
export function VoiceInBrowser({ groupRef: ref, opened: joined = false }) {
  const [opened, setOpened] = useState(joined)
  const [copied, setCopied] = useState(null) // null | true | false: false shows the link, to copy by hand
  const timer = useRef(0)
  useEffect(() => () => clearTimeout(timer.current), [])
  const url = voiceHandoffUrl(ref)
  const open = () => { openVoiceInBrowser(ref); setOpened(true) }
  const copy = async () => {
    clearTimeout(timer.current)
    const ok = await copyText(url)
    setCopied(ok)
    if (ok) timer.current = setTimeout(() => setCopied(null), 2000)
  }
  return <>
    <p class="status-line" role="status">{opened ? "The voice room opened in your browser" : "Voice rooms open in your browser"}</p>
    <div class="group-voice-controls">
      <button type="button" class="primary" onClick={open}>{opened ? "Open again" : "Open in browser"}</button>
      <button type="button" onClick={copy}><span role="status">{copied ? "Copied" : "Copy link"}</span></button>
    </div>
    {opened && <p class="muted small">Nothing opened? Copy the link and paste it into your browser.</p>}
    {copied === false && <p class="small">Couldn't copy. The link is <a href={url} target="_blank" rel="noopener">{url}</a></p>}
  </>
}

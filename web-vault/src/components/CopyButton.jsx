// Copies one thing in a message (an invoice, a Cashu token) and says so on the button.
import { useEffect, useRef, useState } from "preact/hooks"

/** `before`: words in front of "Copy" on the same button. `label`: what it copies, for a screen reader. */
export function CopyButton({ text, label, before = null, cls = "small" }) {
  const [said, setSaid] = useState("Copy")
  const timer = useRef(0)
  useEffect(() => () => clearTimeout(timer.current), [])
  const copy = async e => {
    e.stopPropagation()
    let ok = false
    try { await navigator.clipboard.writeText(text); ok = true } catch {}
    setSaid(ok ? "Copied" : "Not copied")
    clearTimeout(timer.current); timer.current = setTimeout(() => setSaid("Copy"), 2000)
  }
  return <button type="button" class={cls} title={label} onClick={copy}>{before}<span class="copy-word" role="status">{said}</span></button>
}

// Settings › Appearance › Posts: Carded or Uncarded (net/post-style.js). The same segmented pill as Mode.
import { useState } from "preact/hooks"
import { POST_STYLES, POST_STYLE_LABELS, postStyle, setPostStyle } from "../net/post-style.js"

export function PostStylePicker() {
  const [style, setStyle] = useState(() => postStyle())
  const pick = s => { setPostStyle(s); setStyle(postStyle()) }
  return (
    <>
      <div class="settings-row static appearance-mode post-style">
        <span class="settings-title" id="post-style-label">Post style</span>
        <div class="seg-pill" role="radiogroup" aria-labelledby="post-style-label">
          {POST_STYLES.map(s => (
            <button key={s} type="button" role="radio" aria-checked={style === s} class={style === s ? "on" : ""} onClick={() => pick(s)}>{POST_STYLE_LABELS[s]}</button>
          ))}
        </div>
      </div>
      <p class="settings-note muted small">{style === "uncarded" ? "Posts sit flat, edge to edge, with a thin line in your accent between them." : "Each post sits on its own card."}</p>
    </>
  )
}

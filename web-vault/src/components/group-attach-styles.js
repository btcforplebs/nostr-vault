// The group chat's attach, media grid and who-reacted styles (GroupAttach.jsx, GroupMessageMedia.jsx,
// GroupReactorsSheet.jsx), added to the page once when first used. A .css import would do the same in Vite, but the
// node tests that load GroupChatScreen.jsx don't take .css files.
const CSS = `
/* A group chat's + button, its menu and the tray (components/GroupAttach.jsx; Apple ChatAttachMenu, #3171). */
.group-attach { position: relative; display: inline-flex; }
.group-attach-plus { width: 42px; height: 42px; padding: 0; border-radius: 50%; font: 300 26px/1 var(--font); }
.group-attach-menu { position: absolute; bottom: calc(100% + 8px); left: 0; z-index: 30; display: grid; min-width: 200px; padding: 6px;
  border-radius: 14px; background: var(--s2); border: 1px solid var(--hair); box-shadow: 0 8px 24px rgb(0 0 0 / .45); }
.group-attach-menu button { text-align: left; border: 0; background: none; padding: 10px 12px; border-radius: 10px; }
.group-attach-menu button:hover:not(:disabled) { background: rgb(var(--accent-rgb) / .15); }
.group-attach-menu p { margin: 4px 12px 2px; }
.group-attach-tray { display: flex; gap: 8px; overflow-x: auto; padding-bottom: 2px; }
.group-attach-tray .dm-attachment { flex: none; }
.group-attach-video { position: absolute; left: 6px; bottom: 4px; color: #fff; font-size: 13px; text-shadow: 0 1px 3px rgb(0 0 0 / .8); pointer-events: none; }

/* Several photos and videos in one bubble (GroupMessageMedia.jsx): a 2-column grid, as Apple's GroupBubble. */
.group-media { display: grid; gap: 3px; margin: 6px 0 2px; border-radius: 12px; overflow: hidden; max-width: 320px; }
.group-media.many { grid-template-columns: 1fr 1fr; }
.group-media img, .group-media video { display: block; width: 100%; max-height: 360px; object-fit: cover; background: rgb(0 0 0 / .2); }
.group-media.many img, .group-media.many video { aspect-ratio: 1; height: 100%; }

/* Who reacted (GroupReactorsSheet.jsx; Apple MessageReactorsSheet, #3167). Chips open it. */
.dm-thread .msg-reactions { cursor: pointer; }
.group-reactors h3 { margin: 0; }
.group-reactors section { margin-top: 14px; }
.group-reactors-emoji { display: flex; align-items: center; gap: 8px; font-size: 20px; }
.group-reactors-emoji .muted { font-size: 13px; }
.group-reactors ul { list-style: none; margin: 6px 0 0; padding: 0; display: grid; gap: 8px; }
.group-reactors li { display: flex; align-items: center; gap: 10px; }
`

let added = false
export function useGroupAttachStyles() {
  if (added || typeof document === "undefined") return
  added = true
  const el = document.createElement("style")
  el.dataset.nv = "group-attach"
  el.textContent = CSS
  document.head.appendChild(el)
}

// A file dropped where nothing takes it (beside the message box, on a header) is ignored. Left alone, the browser opens
// the file in place of the app, and what was being written goes with it.
const hasFiles = e => [...(e.dataTransfer?.types ?? [])].includes("Files")

/** Listens on `win`, after every drop area has had the event; one that took it called preventDefault. -> stop() */
export function startDropGuard(win = window) {
  const guard = e => {
    if (e.defaultPrevented || !hasFiles(e) || e.target?.closest?.('input[type="file"]')) return
    e.preventDefault()
    if (e.type === "dragover") e.dataTransfer.dropEffect = "none"
  }
  win.addEventListener("dragover", guard)
  win.addEventListener("drop", guard)
  return () => { win.removeEventListener("dragover", guard); win.removeEventListener("drop", guard) }
}

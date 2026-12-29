// Box screen, Storage: the move that runs now, or how the last one ended (status.move, haven-go internal/box/move.go).
import { Meter } from "./Parts.jsx"

const SHOWN_S = 86400 // an ended move is told for a day

/** `move` still runs. (A failed one has its vault to start again before it is finished.) */
export const isMoving = move => !!move && !move.finishedAt

export function MoveProgress({ move, now = Date.now() / 1000 }) {
  if (!move || (move.finishedAt && now - move.finishedAt > SHOWN_S)) return null
  if (move.phase === "failed") return <p class="small box-pad error" role="alert">The move didn't work. {move.error}</p>
  const words = {
    stopping: "Stopping your vault to move it…",
    copying: `Copying your vault to ${move.to}. Keep the box on and the drive connected.`,
    verifying: "Checking the copy…",
    switching: `Starting your vault from ${move.to}…`,
    starting: `Starting your vault from ${move.to}…`,
    done: `Your vault moved to ${move.to}.`,
  }[move.phase] ?? `Moving your vault to ${move.to}…`
  return (
    <>
      <p class="muted small box-pad" role="status">{words}</p>
      {move.phase === "copying" && <Meter label="Copied" used={move.copiedBytes} total={move.totalBytes} plain />}
    </>
  )
}

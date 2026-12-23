// The room at the end of the Feed that lets a post near the end travel up to the tap line (the iPhone's
// TapLandingLine.bottomRoom): as tall as that post needs and no taller, so there is never a blank screen under the list.
// The tap sizes it (feed-tap.js); this keeps it right after that, as older notes load, the open post is trimmed or the
// feed is switched. It is the last thing in the Feed, below Older, so it never holds back loading more.
import { useEffect, useRef } from "preact/hooks"
import { settled } from "./motion.js"
import { fitTapRoom } from "./tap-line.js"

export function TapRoom() {
  const ref = useRef(null)
  useEffect(() => {
    const main = ref.current?.closest?.("main")
    if (!main || !globalThis.ResizeObserver) return
    let raf = 0
    // The next frame, not in the observer: the room is part of the list being observed. Not during a move: the posts are
    // drawn away from their places until it ends.
    const fit = () => fitTapRoom(main)
    const sizes = new ResizeObserver(() => { if (!raf) raf = requestAnimationFrame(() => { raf = 0; settled(fit) }) })
    sizes.observe(main)
    return () => { sizes.disconnect(); cancelAnimationFrame(raf) }
  }, [])
  return <div class="tap-room" ref={ref} aria-hidden="true" />
}

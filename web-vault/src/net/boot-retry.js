// The in-page relay's boot failing because the network dropped (a lazy chunk or haven.wasm not fetched) is not a dead
// end: it starts again by itself once the browser is back online, as the first feed does (feed-fallback.js; Logen go
// ee12548d). Found by the follow-5 rerun with the network cut at Start Exploring: "Your relay didn't start: Failed to
// fetch dynamically imported module" stayed until a manual reload.
const NETWORK = /failed to fetch|dynamically imported module|importing a module script failed|networkerror|load failed|internet_disconnected|network/i

/** Was this boot error the network, not the relay itself? */
export const networkBootError = err => NETWORK.test(String(err?.message ?? err ?? ""))

/** Waits between boot tries while online (ms); the last one repeats. "online" cuts a wait short. */
export const BOOT_RETRY_MS = [2000, 5000, 10000, 20000]
export const bootRetryWait = n => BOOT_RETRY_MS[Math.min(n, BOOT_RETRY_MS.length - 1)]

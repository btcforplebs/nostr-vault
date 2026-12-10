// Its own file (was KeyCard.jsx) so main.jsx's unlock screen doesn't pull KeyCard and its sheet into the boot bundle.

/** Resolves once the next frame is drawn. Locking or opening a key (NIP-49 scrypt) holds this thread for a moment, so
 *  both screens set their busy label, wait for it to be on screen, then do the work. A hidden tab draws no frames,
 *  so it never waits more than 100 ms. */
export const painted = () => new Promise(r => { requestAnimationFrame(() => setTimeout(r)); setTimeout(r, 100) })

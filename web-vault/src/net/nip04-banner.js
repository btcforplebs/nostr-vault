// The DM "Some messages use NIP-04 (legacy encryption)" banner, closed with its ✕ (Logen 12-10). Once closed it stays
// hidden in this browser for every conversation. A setting on this device only: never published, never synced to the
// account. Twin of Apple NIP04Banner and Android Nip04BannerStore.

const KEY = "nv-nip04-banner-dismissed"

/** The banner's ✕ was tapped here before. */
export function nip04BannerDismissed(storage = globalThis.localStorage) {
  try { return storage?.getItem(KEY) === "1" } catch { return false }
}

export function dismissNip04Banner(storage = globalThis.localStorage) {
  try { storage?.setItem(KEY, "1") } catch {}
}

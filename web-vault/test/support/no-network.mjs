// No relay is ever reached: every socket fails, and is written down. Import this before anything that opens relays
// (nostr-tools keeps the WebSocket it finds).
export const dialed = []
globalThis.WebSocket = class {
  constructor(url) { dialed.push(url); this.readyState = 3; setTimeout(() => { this.onerror?.({}); this.onclose?.({}) }) }
  send() {}
  close() {}
}

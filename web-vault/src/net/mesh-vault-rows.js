// The rows of Media Servers › Your devices (MeshVaultRows.jsx): the fipsmesh:// entries of your media server list.
// Pure, for the tests. Named as Your devices names them (screens/devices/device-words.js pageRows).
import { npubEncode } from "nostr-tools/nip19"
import { meshVaults } from "./fips-ref.js"
import { pageRows } from "../screens/devices/device-words.js"

/** `[{ url, hex, npub, title }]` for the list's device entries, in order. `paired`: pairedDevices() rows. */
export function meshVaultRows(urls, paired = []) {
  return urls.flatMap(url => {
    const [hex] = meshVaults({ tags: [["server", url]] })
    if (!hex) return []
    const npub = npubEncode(hex)
    return [{ url, hex, npub, title: pageRows([{ hex, npub }], paired)[0].title }]
  })
}

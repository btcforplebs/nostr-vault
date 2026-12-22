> **Draft, not yet submitted.** This NIP has not been proposed to the [nostr-protocol/nips](https://github.com/nostr-protocol/nips) repository. It lives here while Nostr Vault builds against it, and it may change. How Nostr Vault implements it is in [NIP-F1-IMPLEMENTATION.md](NIP-F1-IMPLEMENTATION.md).

NIP-F1
======

Nostr over the FIPS Mesh
------------------------

`draft` `optional`

This NIP lets a user's own device act as one of their relays and one of their Blossom servers, even though it can only be reached over the [FIPS](https://github.com/jmcorgan/fips) mesh. It defines one address form, `fipsmesh://<npub>/`, and how clients use it to, for example:

- read the user's notes from that device (the outbox model, [NIP-65](https://github.com/nostr-protocol/nips/blob/master/65.md)), and
- read the user's media from that device ([NIP-B7](https://github.com/nostr-protocol/nips/blob/master/B7.md) `kind:10063`, detailed in [BUD-03](https://github.com/hzrd149/blossom/blob/master/buds/03.md)).

With this, a phone or home computer can serve its owner's notes and media directly to other users. It doesn't need a public address, a domain name, or a third-party server. The NIP defines no new event kinds.

**Scope.** This NIP covers only Nostr data: entries in a user's existing lists of relays and servers (such as `kind:10002`, `kind:10050` and `kind:10063`), and how Nostr clients use them. It does not specify FIPS. How a FIPS node is found, connected to, routed to and addressed is defined by the [FIPS specification](https://github.com/jmcorgan/fips). This NIP only refers to it, and holds whatever route FIPS takes.

## Motivation

On Nostr, notes are trusted because they are signed, and media is trusted because it is addressed by hash. Neither depends on which server delivered it. But every relay in a `kind:10002` and every server in a `kind:10063` must be reachable over the public internet. Most personal devices aren't: they sit behind NAT, change networks, and have no stable address.

FIPS is a mesh network where every node is identified by a Nostr key pair, and nodes find each other through Nostr relays. Any FIPS node can reach a device by its npub, from any network. This NIP lets such a device take part in the outbox model and in Blossom as an ordinary relay and server.

## Terms

- **Mesh node:** a FIPS node. Its identity is a secp256k1 key pair, written as an npub.
- **Device node:** the one FIPS node that runs on a device, such as a FIPS Node app or system service. It picks the device's entry nodes and routes all of the device's mesh traffic. Every other app on the device is a client of it.
- **Entry node:** a mesh node that a device node dials out to in order to join the mesh.
- **Mesh npub:** the npub of the mesh node that hosts the service. This SHOULD be a separate key from the user's Nostr identity key, so the user's main key never sits in a network daemon. The device SHOULD keep this key across restarts and only replace it when the user asks. A listed entry names the key, so a new key on every start would make every published list point at a node that no longer exists.
- **Mesh address:** the network address FIPS derives from a mesh npub.
- **Mesh service:** a relay and/or Blossom server listening on a port of its node's mesh address.
- **Owner:** the user whose list names the mesh service.

## The `fipsmesh` address

```
fipsmesh://<mesh-npub>[:<port>]/
```

It means "connect to this npub over FIPS, on this TCP port." The port is 80 when none is given.

- The authority is the bech32 `npub` of the mesh node, in lowercase, optionally followed by `:` and a decimal TCP port. It has no user info. A client MUST ignore an address whose npub is not all lowercase or does not decode to a 32-byte key.
- Two addresses name the same node when their npubs decode to the same 32-byte key. Every per-node rule in this NIP (dropping bad nodes, remembering unreachable ones, matching authorized npubs) MUST compare decoded keys, not strings.
- A client that cannot use a port other than 80 MUST ignore an address that names one. It MUST NOT dial port 80 instead. Note that common URL parsers split the port off the host without warning.
- The path MUST be `/`. The trailing slash is required: `fipsmesh://<npub>` without it is not well formed. Other paths are reserved for later use, and a client MUST ignore an address with any other path.
- A query string MAY follow the `/`. This NIP defines no parameters. A client MUST ignore query parameters it doesn't know, and MUST ignore any fragment.

A client MUST check that the address is well formed before using it, and MUST ignore any address that isn't. A client MUST NOT treat the npub as a DNS name, and MUST NOT turn the address into an `http(s)` or `ws(s)` URL on the public internet.

## Reaching the mesh: the device node

A client reaches a `fipsmesh` entry through its own device node. It hands the connection to the device node, for example as a TCP connection to the mesh address or to the name the device node gives that npub (such as `<npub>.fips`), and the device node does the routing.

- A client MUST NOT run its own mesh node, pick its own entry nodes, or join the mesh any other way to reach a `fipsmesh` entry. One device has one device node, and every app shares it.
- A client on a device with no device node, or whose device node is off, can't use `fipsmesh` entries. It MUST skip them and use the user's other relays and servers, as a client without FIPS support does.
- The same holds for a device that serves: the mesh service listens behind the device node, which carries its traffic. The serving app does not run a node of its own.

## Transport

The mesh service listens on its address's TCP port (80 by default) at its mesh address. On that port it serves:

- plain HTTP/1.1 for Blossom, and
- a NIP-01 relay, reached by a WebSocket upgrade on `/`.

A service MAY offer only one of these. A node MAY run several services on different ports. Over HTTP/1.1, requests are sorted by header, not by path (other HTTP versions follow their own WebSocket and content-negotiation rules):

- A request with `Upgrade: websocket` goes to the relay.
- A request with `Accept: application/nostr+json` is a [NIP-11](https://github.com/nostr-protocol/nips/blob/master/11.md) request for the relay's information document.
- Any other request goes to Blossom.

A service that offers only Blossom MUST refuse WebSocket upgrades and NIP-11 requests. It MUST NOT hand them to a relay that shares its HTTP server. Many relay frameworks pick the relay by these headers on any path, so mounting Blossom next to a relay can serve the relay by accident.

Plain HTTP and WebSocket are used on purpose. FIPS authenticates both ends by their keys and encrypts the session end to end, so TLS would add nothing. The service MUST NOT expose its mesh endpoint as unauthenticated plain HTTP on any non-mesh network interface.

If the mesh endpoint is also reachable on loopback, for example because the mesh engine forwards to it there, it MUST offer nothing more on loopback than it offers mesh peers. It SHOULD exist only while the device is serving on the mesh. Loopback ports are reachable by every app on the same device. This rule covers only the endpoint that serves the mesh, not other services the device runs.

### Mesh peers are strangers

Being on the mesh grants no extra rights. A mesh peer MUST be treated as an unknown remote client, never as a local one. It MUST NOT inherit any trust, authorization exemption, or rate-limit allowance that the service gives to connections from its own device.

Anything the service would not give to an anonymous client on the public internet MUST NOT be given over the mesh without authentication. A peer is authenticated when it proves it holds a key the service accepts for that action:

- a Nostr key, through [NIP-42](https://github.com/nostr-protocol/nips/blob/master/42.md) for the relay or a BUD-02 `kind:24242` authorization for Blossom, or
- the peer's own mesh npub, which FIPS has already proven, if the owner has explicitly authorized that npub on this service, for example as one of the owner's own devices.

How the owner authorizes a mesh npub is up to the service. A service MUST NOT authorize a mesh npub because of anything it says about itself. The owner MUST be able to revoke an authorized mesh npub, for example when a device is lost. The service MUST check the authorization on every new connection, and SHOULD close open connections from a npub when it is revoked.

A Blossom authorization (`kind:24242`) is a signed event that can be replayed by anyone who has seen it, including any server it was sent to. A mesh service MUST only accept one that names this service: a `server` tag whose value is this service's `fipsmesh` address, or whose decoded npub is this service's mesh npub. It MUST also check the authorization's expiration.

A service SHOULD limit how much one mesh peer can take, in requests and in bytes. It SHOULD stop serving, or ask its owner, once its total upload passes a limit the owner sets.

## Listing

Listing is opt-in only. A client MUST NOT add a `fipsmesh` entry to a user's list on its own, for example when the device starts serving or joins the mesh. It adds one only when the user turns that on for that one service, in the same place where the user picks their media servers or relays. The user's own devices pair with each other privately through their device nodes, and need no public entry to reach each other. Listing is only for a service the user wants others to reach.

A user MAY list any number of mesh services, for example one per device. Each entry stands alone: it names one mesh service, and clients treat each entry as a separate relay or server.

A `fipsmesh` entry MAY appear in any replaceable list that names relays or servers. Its meaning follows the kind of that list, exactly as a public entry there would: an outbox in `kind:10002`, a DM inbox in `kind:10050`, a media server in `kind:10063`. The read and policy rules in this NIP apply to all of them. The sections below show the two lists this NIP was written for.

A listed entry is a hint. The device may be off, offline, or gone, and the owner's attempt to remove an entry can fail. Clients MUST treat every entry as possibly out of date, and MUST use only the newest version of a list they have, as for any replaceable event.

The owner SHOULD remove an entry when its device stops serving for good, or when its mesh key is replaced.

A user SHOULD NOT list mesh services as their only relays or Blossom servers. Clients without FIPS can't use mesh entries, so they would find nothing.

### Mesh relays in relay lists

A mesh relay is listed with a `fipsmesh` tag, next to the list's usual tags. In a `kind:10002`:

```json
{
  "kind": 10002,
  "content": "",
  "tags": [
    ["r", "wss://relay.example.com"],
    ["r", "wss://nos.example.net", "write"],
    ["fipsmesh", "fipsmesh://npub1xlrwmhu.../", "write"]
  ]
}
```

- The second element is a `fipsmesh` address.
- In a `kind:10002`, the third element is a marker with the same meaning as in NIP-65: `read`, `write`, or none for both. Clients MUST ignore entries with a marker they don't know. In lists whose entries have no marker, there is no third element.
- Clients MUST ignore any further elements they don't know.

A separate tag is used, not the list's own relay tag, so that clients without FIPS support never see the entry: unknown tags are ignored everywhere, but some clients try to connect to every `r` URL.

The user's client SHOULD publish each of the user's events to their mesh relays as well as to their public relays. Clients that pick a few relays from a user's list SHOULD NOT count a mesh relay as one of them.

### Mesh Blossom servers in `kind:10063`

A mesh Blossom server is listed as a `server` tag in the user's `kind:10063`:

```json
{
  "kind": 10063,
  "content": "",
  "tags": [
    ["server", "https://blossom.example.com"],
    ["server", "https://cdn.example.net"],
    ["server", "fipsmesh://npub1xlrwmhu.../"]
  ]
}
```

- `fipsmesh` entries SHOULD come after the user's public servers. BUD-03 clients try servers in order, so clients without FIPS support lose nothing.
- Uploads go to public servers as usual. A mesh server holds copies, from [BUD-04](https://github.com/hzrd149/blossom/blob/master/buds/04.md) mirroring or the owner's own uploads. Media URLs in notes SHOULD point at a public server.

Clients and servers that don't support this NIP, including servers mirroring by BUD-04, are expected to skip server entries they can't use.

## Relays

### Reading notes over the mesh

1. Get the author's `kind:10002` and verify it (see "Client behaviour").
2. For each `fipsmesh` entry the client chooses to use, if the author passes the dialing rule in "Client behaviour", connect to the mesh npub through the device node (see "Reaching the mesh").
3. Open a WebSocket to `/` on the node's mesh address and the address's port, and send `REQ` as with any relay.
4. Verify every event's signature as usual. A mesh relay is trusted no more than any other relay. Drop any event not signed by the author, and apply the stream limits in "Client behaviour".
5. Treat a mesh relay as one more source, not a replacement. Query the author's public write relays as well, or fall back to them on any error or timeout.

### Mesh relay policy

- A mesh relay SHOULD serve its owner's public events to anyone.
- It MUST NOT serve private data except to a peer authenticated as a party to that data. Private data includes DMs, gift wraps, and any cache of what the owner reads or follows.
- It SHOULD refuse writes from unauthenticated mesh peers, except the events its list entry invites others to send (for example gift wraps to the owner, when it is listed as an inbox). It MAY accept events signed by its owner, or by authenticated users it chooses to accept.

## Media

### Blossom server requirements

A mesh server MUST support `GET /<sha256>` and `HEAD /<sha256>` from [BUD-01](https://github.com/hzrd149/blossom/blob/master/buds/01.md), with an optional file extension. It MAY support `Range` requests. It MAY offer other Blossom endpoints, such as uploads, under the rules in "Mesh peers are strangers".

To a mesh peer that is not authenticated as the owner, it SHOULD serve only blobs that the owner's current public events name. A blob whose events were deleted ([NIP-09](https://github.com/nostr-protocol/nips/blob/master/09.md)) or replaced SHOULD stop being served. Those are the blobs the owner has already published, such as photos in notes. A hash is not a secret, so files the owner keeps private (attachments in DMs or gift wraps, private storage) MUST NOT be readable by hash by anyone who isn't authenticated as a party to them. A server that accepts uploads over the mesh MUST check the authorization before it reads or allocates the body.

### Reading a blob over the mesh

Given a media URL in an event by author `P`:

`P` is the author of the event being rendered. That is the note containing the URL, or the `kind:0` whose `picture` or `banner` it is. A client MUST NOT pick `P` any other way, such as from a table mapping blob hashes to whoever first referenced them. Otherwise anyone who reposts someone else's media URL could send other readers to their own node.

1. Take the SHA-256 from the URL path, as in [BUD-02](https://github.com/hzrd149/blossom/blob/master/buds/02.md): the last path segment is 64 hex characters, with an optional extension. If there isn't one, load the URL normally.
2. Get `P`'s `kind:10063` and verify it (see "Client behaviour"). Clients SHOULD look on `P`'s NIP-65 write relays, not only their own relays.
3. Take the well-formed `fipsmesh` server entries, in list order. If there are none, or `P` doesn't pass the dialing rule in "Client behaviour", load the URL normally. A client MAY try more than one entry, one after another or at the same time.
4. Connect to the entry's mesh npub through the device node.
5. Send `GET /<sha256>` to the node's mesh address on the address's port.
6. Without a `Range` header, accept only a `200` response. A client MAY fetch the blob in parts with `Range` requests, and then accepts only `206` responses for exactly the requested range. Any other status is a failure.
7. The client SHOULD cap how many bytes it reads, no higher than it would accept for the same media from a public server. If `Content-Length` is over the cap, or the body grows past it, the client MUST abort.
8. **The client MUST hash the complete blob and compare it with `<sha256>` before it shows, plays, stores or passes on any of it.** If they don't match, the client MUST discard it and load the URL normally. Parts fetched with `Range` are checked once the whole blob is put together. The one exception: a client MAY use bytes earlier, for example to stream video, if every byte it uses has been verified under a scheme bound to the same `<sha256>`, such as a hash tree defined elsewhere. A client that implements no such scheme hashes the whole blob first.
9. On any error, timeout or failure above, try the next entry or load the URL normally.

Clients SHOULD cache the blob under the original URL or its hash, never under a local address that stands for it. Clients MAY show where a blob came from, for example with a "via mesh" badge.

### Reading in a web browser

A web page can follow the steps above only when the browser can reach the device node, for example through a name the device node resolves (such as `<npub>.fips`) or a browser capability for FIPS addresses (such as the one proposed in [#2469](https://github.com/nostr-protocol/nips/pull/2469)) that hands the connection to the device node. A page MUST NOT run a FIPS node of its own. Without a device node, a page skips `fipsmesh` entries. These rules hold whenever a page reads over the mesh:

- The page shows the hash-checked bytes through a local handle, such as a `blob:` URL (`URL.createObjectURL`). That handle is not the blob's address. A client MUST NOT publish it, put it in an event, or cache under it. The blob's address stays the original URL and its hash.
- If a server prepares the page, it MAY look up the author's `kind:10063` for the page. It MUST verify it as in "Client behaviour" and MUST pick `P` by the author rule above. It SHOULD NOT keep a copy of the blob. The reader's browser does the read and the hash check.
- A client MUST NOT hand a `fipsmesh` address, or a URL built from one, to a user agent, media element or other software that doesn't itself do the hash check above.
- The device node's entry nodes see the reader's IP address and that it talks to the mesh, as for any other app on the device.

## Client behaviour

These rules apply to both relays and media:

- **Verify the list.** Before using any list to find a mesh node, a client MUST verify its signature and check that its `pubkey` is the author's. Any relay can send a forged list that points at a node it controls.
- **Who to dial.** By default, clients SHOULD only reach the mesh nodes of authors the reader follows, or trusts through their web of trust. Otherwise anyone whose note is shown can make the reader reach their node. Clients MAY let the user widen this.
- **Limits.** Clients SHOULD cap what they take from one mesh node: bytes per blob, and events and bytes per relay subscription.
- **Drop bad nodes.** If a mesh node breaks the rules (a body over the cap, a wrong hash, an event with a bad signature, or a stream past the limits), the client SHOULD stop asking that mesh npub for the rest of the session. That is not a passing network error.
- **Fail fast.** Clients SHOULD keep the wait for the mesh short, so an unreachable node doesn't slow anything down, and SHOULD remember for a short time that a mesh npub was unreachable, so a dead node costs one timeout rather than one per request.
- **Protect local access.** An implementation that exposes mesh connections to other software on the same device, such as a loopback proxy, SHOULD protect them with an unguessable token. Otherwise other apps could use the user's mesh connections.

How the device node reaches a mesh npub (which entry nodes, which route, over a kept connection) is a FIPS choice, made by the device node and not by the client. It changes nothing in this NIP: the same request, the same checks.

## Serving from a battery-powered device

Serving SHOULD be off by default and turned on only by the user. On a battery-powered or metered device, the device node SHOULD be set up so that it doesn't relay other nodes' traffic, and SHOULD cap its number of peers. The FIPS specification describes how. Before serving starts, the user SHOULD be told what "Security and privacy" below means for them.

## Serving without advertising

A device node can join the mesh in two ways:

- **Dial out.** It connects out to its entry nodes. Peers reach it by its npub, routed through the mesh. Its IP address is never published; only its entry nodes see it.
- **Advertise.** It publishes a FIPS node advertisement (`kind:37195`) with its own network endpoints, so other nodes can dial it directly. That advertisement makes its IP address public.

A mesh service needs only dial-out: readers reach it by its npub through their own device nodes. So:

- A home or personal device (phone, tablet, laptop, home computer) MUST NOT advertise, and a client or device node MUST NOT turn advertising on for it, whether it serves or not.
- Only a server whose IP address the user is fine having public MAY advertise, and only when the user turns it on.

## Extending this NIP

So that later features don't need changes to these rules:

- **New parameters** go in the address query string, and only if a client that ignores them still reaches a correct service and reads correct data. A change that would make an old client connect to the wrong place or misread a response MUST use a new scheme instead.
- **New entry types** use new tag markers, new tags, or `fipsmesh` entries in other list kinds. Clients ignore what they don't know.
- **New ports or services on a node** need no change: the address carries the port.
- **New capabilities** of a mesh service (more Blossom endpoints, more relay features) are found by asking the service, as with any relay or server. A client MUST treat an unsupported request like any other failure and fall back.
- **Routing, discovery and keys** belong to FIPS. Nothing here depends on which FIPS nodes carry the traffic, or who runs them.

## Security and privacy

- **Integrity** comes from signatures (notes) and the hash check (media), not from the transport.
- **Lost devices:** a lost or stolen device's mesh key can't sign the owner's notes, so as a server it can only serve stale data or nothing. But if the owner authorized that mesh npub on their other services, the key is a live credential there until revoked. Owners SHOULD revoke it on every service and remove its entries at once.
- **Linkability:** listing a `fipsmesh` entry publicly ties that mesh npub to the user's account. Anyone can see that this account runs that node. Removing the entry later does not undo this: older versions of a replaceable event can survive on relays and in archives. This is why listing is opt-in only, and why the user's own devices pair privately instead of listing each other.
- **IP addresses:** a device node that only dials out never exposes its IP address. Only its entry nodes see it, as any server a device connects to would. A device node that advertises (`kind:37195`) publishes its IP address, and a listed entry then ties that address to the account. Home devices MUST NOT advertise (see "Serving without advertising"). Only servers the user is fine having public may.
- **Reader exposure:** a reader reaches a mesh service through its own device node and that node's entry nodes. The entry nodes see the reader's IP address; the author's node sees the reader's mesh npub, not its IP address, unless the author also runs one of the reader's entry nodes.
- **Routing to the wrong node:** a reader that picked a node from anything other than the author of the event being rendered could be tricked. One note quoting a popular blob URL could make every reader reach an attacker's node. That would expose the readers' endpoints, and without the hash check it would let the attacker swap the media. The author rule under "Reading a blob over the mesh" prevents this.
- **Private data:** a device's relay often holds data meant only for its owner. "Mesh peers are strangers" and "Mesh relay policy" keep it private.
- **Forged lists:** a reader that trusts an unsigned or wrongly signed list can be sent to any node. The "Verify the list" rule in "Client behaviour" prevents this.
- **Who reads what:** even with correct lists, reaching a node tells its owner that this reader is reading this author's notes or media right now. The follows/web-of-trust default limits this to authors the reader already chose.
- **Resource use:** a hostile mesh service can send a huge or endless body or event stream. Size caps, timeouts and dropping nodes that break the rules bound this, for notes and media alike. In the other direction, a device serving its owner's data can be drained by heavy readers, which the per-peer limits under "Mesh peers are strangers" address.

## Related

[NCC-05](https://github.com/imattau/nostr-community-conventions/blob/master/ncc-05/README.md) is a Nostr Community Convention that also tells others how to reach a service without DNS. It works differently from this NIP.

This NIP adds a `fipsmesh` address to lists people already publish, such as their relay list and their Blossom server list. It needs no new event kind. The address names a device by its mesh key, so it stays the same when the device moves to another network.

NCC-05 uses its own event, `kind:30058`, for each service. That event lists the ways to reach the service and how long they stay valid. It is usually encrypted, and it is updated when an address changes.

The two can work together. An NCC-05 endpoint can use a `fipsmesh` address in the form this NIP defines. A client with FIPS reaches it by the rules of this NIP, and a client without FIPS skips it. Neither one needs the other.

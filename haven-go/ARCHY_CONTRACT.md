# Nostr Vault on Archy: contract v1

**Changed 2026-12-22 (still v1):** the setup page works over HTTPS only (§6). The apps' own requests stay plain HTTP inside FIPS and are never redirected.

An Archipelago node runs the vault as an app. The vault side is in `haven-go/` (`archy*.go`, `internal/box/archy_*.go`, `cmd/havend/archy.go`).

**Rule for everything below:** the vault trusts signatures, never where a request comes from. Every caller is a stranger until a paired device's key proves otherwise. The account key signs nothing here.

## 1. Vault ID

- An npub. The vault makes it once at first start and saves it in `/data/box/vault-id`.
- It is a **name, not a login**: its secret is thrown away. It is not the Archy node's npub and **not something to dial**.
- Devices put it in `p` tags (npub or 64 hex). It never changes, even if the Archy node's key does.

## 2. Setup link and QR

The vault's setup page shows this as a QR and as text:

```
nostrvault://archy?v=1&node=<npub>&port=<port>&vault=<npub>&owner=<npub>&code=<32 hex>&exp=<unix>&host=<LAN address>
```

| Field | Meaning |
|---|---|
| `v` | `1`. Refuse any other value |
| `node` | Archy node's FIPS npub: the one to dial |
| `port` | Vault's TCP port on that node |
| `vault` | Vault ID (§1) |
| `owner` | Vault owner's npub. If it isn't one of the app's accounts, stop and say so before sending anything |
| `code` | One-time code, 32 lower-case hex |
| `exp` | When the code ends (10 minutes) |
| `host` | Optional. The node's LAN IP or `.local` name, as a FIPS address hint only: UDP 2121, TCP 8443. **Never send vault traffic to it** |

Ignore unknown fields. Never read Archy's own `archipelago://pair` QR: it carries a dashboard login.

**The app saves** node, port, vault ID and owner. It must not save the code.

**Dialling:** iPhone and iPad use FIPS Node `stream` with `node` + `port`. The Mac uses `http://[fd address of node]:port`. Plain HTTP and WebSocket inside FIPS. No `.fips` names. The `Host` header can be anything; the vault ignores it.

## 3. Add this device

```
POST /archy/v1/devices
Authorization: Nostr <base64 of a kind 27235 event, signed by the device's own mesh key>
Content-Type: application/json

{"v":1,"name":"My iPhone","role":"phone"}
```

- `name`: up to 40 characters. `role`: `phone` or `mac`, the app's existing mesh roles (an iPad sends what it sends today).

Event tags:

| Tag | Value |
|---|---|
| `u` | Any absolute URL whose path is `/archy/v1/devices`. The host is not checked |
| `method` | `POST` |
| `p` | Vault ID |
| `payload` | sha256 of the body, hex |
| `proof` | See below. The code itself is never sent |

`created_at` must be within 5 minutes of the vault's clock.

```
proof = hex(HMAC-SHA256(key = code as ASCII text,
        "nv-archy-add-v1\n" + vaultHex + "\n" + deviceHex + "\n" + created_at))
```

`vaultHex` and `deviceHex` are 64 lower-case hex; `created_at` is decimal. No newline at the end.

**Reply, 200:**

```json
{"v":1,"ok":true,"vault":"npub1…","owner":"npub1…","proof":"<hex>"}
```

```
proof = hex(HMAC-SHA256(code, "nv-archy-ok-v1\n" + vaultHex + "\n" + deviceHex + "\n" + eventId))
```

The app must check this proof before it saves the vault. It shows the answer came from the vault that made the QR. The device can be used at once.

**Refusals** are `{"v":1,"ok":false,"error":"<code>"}`:

| Status | `error` | What to do |
|---|---|---|
| 400 | `bad_request` | A bug in the request |
| 401 | `bad_auth` | Bad signature, tags, vault ID, body hash or clock |
| 403 | `wrong_code` | Wrong, used or expired. Ask for a new QR |
| 409 | `account_key` | Signed with an account key. Use the device's mesh key |
| 503 | `not_set_up` | No owner yet, or the vault is starting |

**Lost reply:** the same device may retry with the same code until `exp`, signing a new event each time. Any other device gets `wrong_code`.

**Test vector:** code `00112233445566778899aabbccddeeff`, vaultHex = `11` × 32, deviceHex = `22` × 32, created_at `1797969143`, eventId = `33` × 32

```
add: 47b719902854c821699c761bb9dd652b734d32b89a98dbffb985f3656f1a2fb4
ok:  0171a8ebcf8906dcec0028ce8fd48fd8665ecab4cdf6fc9fa2d52c18c1a1686f
```

## 4. Signing after that

These are the existing rules in `docs/MESH_COPY_V2_CONTRACT.md`, with the vault ID in `p`. What's new on Archy is that **nothing works without a signature**, public files and note reads included.

| Request | Proof |
|---|---|
| `GET`/`HEAD`/`DELETE /<sha256>`, `PUT`/`HEAD /upload` | Kind 24242 by the mesh key: `t` = `get`, `delete` or `upload`; `x`; `p`; `expiration` at most 5 minutes ahead (§2.1 there) |
| WebSocket `/` (send and read notes) | Kind 24242 in `Authorization` at the upgrade: `t` = `publish`, `p`, `expiration`. No `x` |
| WebSocket `/files` | Same, with `t` = `files`. **New.** Then NIP-42 AUTH, signed by the mesh key |
| `POST /copy/v2/start`, `/copy/v2/rank-start`, `/copy/v2/nudge` | Kind 27235 by the mesh key, with `p` (§2 there) |
| Other `/copy/v2/…` | `Authorization: Bearer <token>` from the start reply |

- **One token, one use.** Sign a new one per request or connection; 409 means it was already used. `HEAD` does not use a token up.
- **`/` can publish.** Fresh notes sent there go out to the owner's public relays ("publish for me"). To store without sending them out, open `/?pulled=1`.
- **AUTH name for `/files`:** sign `["relay", "ws://<vault ID npub>/files"]` exactly, whatever address was dialled. AUTH on `/` always fails and isn't needed.
- **Not served, 404:** `/private`, `/chat`, `/inbox`, `/feed`, `/lists`, `/list/…`, `/api/box/…` and the web app.
- **Account key:** refused with 403.
- **No valid device signature:** 401. For a removed device, that means "add this device again". Its open connections, uploads and downloads end within about a second.

## 5. Health check

`GET /health`, no login. Returns 200 whenever the vault process is healthy, claimed or not:

```json
{"app":"nostr-vault","api":1,"state":"setup"}
```

`state` is `setup` (no owner yet), `starting` or `ready`. If the engine stays down for over 2 minutes: 503 and `"state":"down"`.

## 6. Setup page

`/` redirects to `/setup`. Open it in a new tab: it refuses to be framed.

**HTTPS only.** The setup code lasts as long as the app and can add devices. Archy's gate serves HTTP and HTTPS on the same port, and the page reads only its `X-Forwarded-Proto`:

- `http`: a visit to `/` or `/setup` is sent to `https://<same host and port>/setup`.
- Any POST to `/setup` not marked `https`, or with no such header, gets 403 and is not read. A visit with no such header gets 403 and no form.
- `/health`, `/archy/v1/…`, files, copy and WebSockets are never redirected.
- The certificate is the node's own, so the browser warns about it.

1. **First visit:** npub, setup code, the Archy node's npub (Network, "F*ck IPs Mesh" card; the one in Settings is a different key).
2. **Later:** the setup code opens the device page, which adds devices (QR), removes them and changes the node npub.

The setup code is therefore needed for the life of the app, so keep showing it on the app's card. The owner cannot be changed.

## 7. Settings

| Variable | Value |
|---|---|
| `NV_MODE` | `archy` |
| `NV_SETUP_CODE` | Generated secret, at least 32 characters (`hex32` is fine). Required on every start |
| `NV_PUBLIC_PORT` | The host port in the manifest; goes in the QR. Required |
| `NV_UPDATE_VIA` | `archy` |
| `NV_DATA_DIR` | `/data` |
| `NV_PORT` | Port inside the container, default 8080 |
| `NV_ENGINE_BIN` | As in the image today |
| `NV_ARCHY_NODE_NPUB` | Optional: fills in the node npub if Archy ever offers it |

- **Do not set `NV_OWNER`.** If it is set and differs from the claimed owner, or no owner is claimed yet, the vault refuses to start.
- **Ignored or off:** `NV_WEB_DIR`, `NV_RELAY_URL`, `NV_MOVE_ROOT`, all `NV_MESH_*`.
- **Run only `havend`**, not nv-mesh. No root and no capabilities. It writes to `/data`; keep `/tmp` as tmpfs. No `/run` folder is needed.
- **`supervise.sh`** must accept a start with `NV_SETUP_CODE` set and `box/owner` present. That is the normal state.

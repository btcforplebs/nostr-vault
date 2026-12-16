// nvfips: the FIPS mesh engine, C ABI for the iOS app.
// Return codes: 0 ok; -1 config, -2 unsupported, -3 not running,
// -4 a different port is already shared, -5 start failed, -6 bad npub,
// -7 relay link off (no relay_socket at start), -8 not a list of signed events,
// -9 ingress to an npub outside own_devices, -10 ingress over the mesh with no
// tree parent yet (no route; ask again once the mesh is up).
// Strings returned here are freed with NvFipsFreeString.
#ifndef NVFIPS_H
#define NVFIPS_H

#include <stdint.h>

int32_t NvFipsStart(const char *nsec, const char *options_json);
char *NvFipsGenerateNsec(void);
char *NvFipsStatusJSON(void);
int32_t NvFipsExport(uint16_t port);
int32_t NvFipsUnexport(void);
// Blocks up to 10 s: call off the main thread. On 0, *url_out is a URL base,
// http://127.0.0.1:<port>/<token>; append the path. The token keeps other
// apps out: never log it.
int32_t NvFipsIngress(const char *npub, char **url_out);
// Reach a NIP-46 signer's door (FIPS-only signer, Clave FIPS) at npub:port.
// addrs_json: JSON list of "host:port" UDP addresses dialed directly, or
// empty/NULL: the signer's node is reached by npub through this node's tree
// (its key cached, no dial, no advert lookup: never looked up through Nostr;
// -10 with no tree). Blocks up to ~10 s per address: off the main thread.
// On 0, *url_out is a URL base like NvFipsIngress; open a WebSocket on it.
int32_t NvFipsSignerIngressPort(const char *npub, const char *addrs_json, uint16_t port, char **url_out);
// NvFipsSignerIngressPort at port 80 (older links).
int32_t NvFipsSignerIngress(const char *npub, const char *addrs_json, char **url_out);
// Hand signed events (one JSON object or a list) to the browser relay page
// `relay_npub` over the mesh. Blocks up to timeout_ms: call off the main
// thread. On 0, *result_out is the result JSON ({"ok":…,"acks":…}).
int32_t NvFipsRelayPush(const char *relay_npub, const char *events_json,
                        uint32_t timeout_ms, char **result_out);
// Nearby links (AWDL): dial npub at addr, which must be 127.0.0.1:<port>, a
// loopback socket the app relays to the radio. Anything else is -1. Not
// redialled by the engine: call again when the link drops. Blocks up to 10 s.
int32_t NvFipsConnect(const char *npub, const char *addr);
// Hotspot / shared Wi-Fi: dial npub at a private or link-local IPv4 addr
// (10/8, 172.16/12, 192.168/16, 169.254/16). Anything else is -1. Same rules
// as NvFipsConnect.
int32_t NvFipsConnectLocal(const char *npub, const char *addr);
// The port the engine's UDP transport is bound to (where the app forwards
// datagrams from the radio), or a negative code. Blocks up to 2 s.
int32_t NvFipsUdpPort(void);
void NvFipsStop(void);
void NvFipsFreeString(char *s);

#endif

// nvfips: the FIPS mesh engine, C ABI for the iOS app.
// Return codes: 0 ok; -1 config, -2 unsupported, -3 not running,
// -4 a different port is already shared, -5 start failed, -6 bad npub,
// -7 relay link off (no relay_socket at start), -8 not a list of signed events,
// -9 ingress to an npub outside own_devices, -10 ingress over the mesh with no
// tree parent yet (no route; ask again once the mesh is up), -11 another
// call is open, -12 not the open call.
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
// Hand signed events (one JSON object or a list) to the browser relay page
// `relay_npub` over the mesh. Blocks up to timeout_ms: call off the main
// thread. On 0, *result_out is the result JSON ({"ok":…,"acks":…}).
int32_t NvFipsRelayPush(const char *relay_npub, const char *events_json,
                        uint32_t timeout_ms, char **result_out);
// Calls (after Accept only). Allow blocks up to 10 s: off the main thread.
// dial non-zero on the caller. Open gives the loopback UDP port (> 0) the
// call's WebRTC uses as its one candidate. Revoke ends it (0 if already gone).
int32_t NvFipsCallAllow(const char *npub, const char *call_id, int32_t dial);
int32_t NvFipsCallOpen(const char *call_id);
int32_t NvFipsCallRevoke(const char *call_id);
// {"calls":[{"call_id","npub","state":"punching|direct|failed","reason",...}]}
char *NvFipsCallsJSON(void);
void NvFipsStop(void);
void NvFipsFreeString(char *s);

#endif

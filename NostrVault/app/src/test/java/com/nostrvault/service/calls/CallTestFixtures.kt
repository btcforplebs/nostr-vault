package com.nostrvault.service.calls

internal val ME = "aa".repeat(32)
internal val ALICE = "bb".repeat(32)
internal val CAROL = "cc".repeat(32)
internal const val CALL = "550e8400-e29b-41d4-a716-446655440000"
internal const val NOW = 1_800_000_000L

private var nextId = 0

internal fun sig(
    kind: NipAcKind,
    from: String = ALICE,
    to: List<String> = listOf(ME),
    callId: String = CALL,
    content: String = "",
    type: CallType? = if (kind == NipAcKind.OFFER) CallType.VOICE else null,
    at: Long = NOW,
    id: String = "id${nextId++}",
) = NipAcSignal(id, kind, from, to, callId, at, content, type)

internal fun cand(addr: String, typ: String, raddr: String? = null) = IceCandidate(
    candidate = "candidate:842163049 1 udp 1677729535 $addr 44323 typ $typ" +
        (if (raddr != null) " raddr $raddr rport 51000" else "") + " generation 0",
    sdpMid = "0",
    sdpMLineIndex = 0,
)

internal const val SDP_WITH_CANDIDATES =
    "v=0\r\no=- 46117 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" +
        "c=IN IP4 192.168.1.20\r\na=rtcp:9 IN IP4 192.168.1.20\r\n" +
        "a=candidate:1 1 udp 2122260223 192.168.1.20 50000 typ host generation 0\r\n" +
        "a=candidate:2 1 udp 1686052607 8.8.4.4 50001 typ srflx raddr 192.168.1.20 rport 50000\r\n" +
        "a=end-of-candidates\r\na=mid:0\r\n"

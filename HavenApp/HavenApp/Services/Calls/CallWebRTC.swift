import Foundation
@preconcurrency import WebRTC

/// The one libwebrtc factory and the peer connection settings every call
/// uses (Logen, go 26ee9eed): STUN only, no TURN entry at all. Candidates
/// that may leave are decided by `CallCandidatePolicy`, not here.
/// Android twin: CallWebRTC.kt (D1).
enum CallWebRTC {
    /// Public STUN: they see this device's IP, as the FIPS punch's STUN does
    /// today, and carry no media and no npub.
    static let stunServers = [
        "stun:stun.l.google.com:19302",
        "stun:stun.cloudflare.com:3478",
    ]

    /// Built once, on first use. Loopback stays usable: the FIPS path (A3,
    /// behind a switch) hands WebRTC a 127.0.0.1 port from the engine.
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        let factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                               decoderFactory: RTCDefaultVideoDecoderFactory())
        factory.setOptions(options)
        return factory
    }()

    /// `fips`: the engine punches, so WebRTC asks no STUN server and only
    /// reaches the peer through the engine's loopback door (`CallPath`).
    static func configuration(fips: Bool = false) -> RTCConfiguration {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = fips ? [] : [RTCIceServer(urlStrings: stunServers)]
        config.iceTransportPolicy = .all
        config.continualGatheringPolicy = .gatherContinually
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.tcpCandidatePolicy = .disabled
        // Link-local addresses could only ever be host candidates.
        config.disableLinkLocalNetworks = true
        return config
    }

    static func constraints() -> RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: nil,
                            optionalConstraints: ["DtlsSrtpKeyAgreement": kRTCMediaConstraintsValueTrue])
    }
}

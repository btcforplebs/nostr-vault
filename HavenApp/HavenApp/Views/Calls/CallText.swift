import Foundation

/// What the call screens say. Wording for the privacy line is the plan's
/// (RESEARCH/NV_CALLS_NIP_AC_PLAN_2026_11_30.md §1), pending Logen's OK.
enum CallText {
    static let privacy = "Direct call. They'll see your internet address (IP), not your home network."

    static func kind(_ type: CallMediaType) -> String {
        type == .video ? "Video call" : "Voice call"
    }

    static func status(_ phase: CallPhase, isCaller: Bool) -> String {
        switch phase {
        case .idle: return ""
        case .offering: return "Calling…"
        case .incoming: return "Incoming call"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .ended(let reason): return ended(reason)
        }
    }

    static func ended(_ reason: CallEndReason) -> String {
        switch reason {
        case .hangup, .peerHangup: return "Call ended"
        case .rejected: return "Declined"
        case .peerRejected: return "They declined"
        case .busy: return "They're on another call"
        case .noAnswer: return "No answer"
        case .missed: return "Missed call"
        case .answeredElsewhere: return "Answered on another device"
        case .rejectedElsewhere: return "Declined on another device"
        case .connectFailed(let why): return why.isEmpty ? "Call failed" : why
        }
    }

    static func duration(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

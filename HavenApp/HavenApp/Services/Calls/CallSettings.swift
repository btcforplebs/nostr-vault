import Foundation

/// The two call settings Logen asked for (go 26ee9eed): how long a call
/// rings, and how old a call signal may be before it is ignored. NIP-AC's
/// defaults are 60 s and 20 s. The Settings rows come with the call UI (A4).
/// Pure Foundation (MediaLogicTests). Android twin: CallSettings.kt.
enum CallSettings {
    static let defaultRingSeconds = 60
    static let defaultStaleSeconds = 20
    static let ringRange = 15...120
    static let staleRange = 10...60

    static let ringKey = "calls.ringSeconds"
    static let staleKey = "calls.staleSeconds"

    static func ringSeconds(_ defaults: UserDefaults = .standard) -> Int {
        clamp(defaults.object(forKey: ringKey) as? Int, default: defaultRingSeconds, to: ringRange)
    }

    static func staleSeconds(_ defaults: UserDefaults = .standard) -> Int {
        clamp(defaults.object(forKey: staleKey) as? Int, default: defaultStaleSeconds, to: staleRange)
    }

    static func setRingSeconds(_ value: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(clamp(value, default: defaultRingSeconds, to: ringRange), forKey: ringKey)
    }

    static func setStaleSeconds(_ value: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(clamp(value, default: defaultStaleSeconds, to: staleRange), forKey: staleKey)
    }

    static func machineSettings(_ defaults: UserDefaults = .standard) -> CallStateMachine.Settings {
        CallStateMachine.Settings(ringSeconds: ringSeconds(defaults), staleSeconds: staleSeconds(defaults))
    }

    private static func clamp(_ value: Int?, default fallback: Int, to range: ClosedRange<Int>) -> Int {
        guard let value else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

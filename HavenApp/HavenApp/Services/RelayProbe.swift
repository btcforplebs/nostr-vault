import Foundation

/// Measures how long each relay takes to answer, from this device: open a
/// socket, ask for one event, and time the first reply (EVENT, EOSE, NOTICE
/// or CLOSED, any answer counts). Feeds the relay matrix's health dots.
@MainActor
final class RelayProbe: ObservableObject {

    enum Result: Equatable {
        case probing
        case answered(milliseconds: Int)
        /// Didn't connect or answer; why, in plain words (RelayFailReason).
        case unreachable(String)
    }

    /// Slower than this shows as "slow".
    static let slowMilliseconds = 500
    static let timeout: TimeInterval = 6

    /// How long a measured speed is shown without asking the relay again.
    /// Every open of Relays used to re-probe every relay with new sockets
    /// (14-18 per open on iOS, perf review 2026-11-28 #4).
    static let freshFor: TimeInterval = 5 * 60
    /// Answers are published together, at most this often: each publish
    /// redraws the screen (#3).
    static let batchNanoseconds: UInt64 = 120_000_000

    /// Measured speeds, app-wide, so leaving and reopening the screen keeps
    /// its dots. Keyed by `RelayMatrix.key`.
    private static var measured: [String: (result: Result, at: Date)] = [:]

    @Published private(set) var results: [String: Result]
    private var pending: [String: Result] = [:]
    private var flushTask: Task<Void, Never>?

    init(now: Date = Date()) {
        results = Self.measured.compactMapValues { now.timeIntervalSince($0.at) < Self.freshFor ? $0.result : nil }
    }

    func result(for url: String) -> Result? { results[RelayMatrix.key(url)] }

    /// Probes every relay in `urls` at once. A relay already being probed,
    /// or measured less than `freshFor` ago, is left alone unless `force`.
    func probe(_ urls: [String], force: Bool = false) {
        let now = Date()
        for url in urls {
            let key = RelayMatrix.key(url)
            guard results[key] != .probing, pending[key] == nil,
                  let parsed = URL(string: HavenConfig.normalizedRelayURL(url)) else { continue }
            if !force, let known = Self.measured[key], now.timeIntervalSince(known.at) < Self.freshFor {
                if results[key] != known.result { results[key] = known.result }
                continue
            }
            results[key] = .probing
            Task {
                // One retry before calling a relay down, so a blip doesn't
                // put a Remove button in front of anyone.
                var result = await Self.measure(parsed)
                if case .unreachable = result {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    result = await Self.measure(parsed)
                }
                Self.measured[key] = (result, Date())
                switch result {
                case .answered(let ms): RelayStatusRecorder.shared.probed(url, ms: ms)
                case .unreachable(let why): RelayStatusRecorder.shared.probeFailed(url, why: why)
                case .probing: break
                }
                self.deliver(key, result)
            }
        }
    }

    /// Holds an answer until the batch goes out, so a screen of relays
    /// answering one by one redraws a few times, not once per relay.
    private func deliver(_ key: String, _ result: Result) {
        pending[key] = result
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.batchNanoseconds)
            guard let self else { return }
            self.flushTask = nil
            let batch = self.pending
            self.pending = [:]
            self.results.merge(batch) { $1 }
        }
    }

    var unreachable: [String] {
        results.compactMap { if case .unreachable = $0.value { return $0.key } else { return nil } }.sorted()
    }

    nonisolated private static func measure(_ url: URL) async -> Result {
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: url)
        defer {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        let start = Date()
        task.resume()
        let request = #"["REQ","nv-probe",{"kinds":[0],"limit":1}]"#
        return await withTaskGroup(of: Result.self) { group in
            group.addTask {
                do {
                    try await task.send(.string(request))
                    _ = try await task.receive()
                    return .answered(milliseconds: Int(Date().timeIntervalSince(start) * 1000))
                } catch {
                    return .unreachable(RelayFailReason.text(response: task.response, error: error))
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return .unreachable(RelayFailReason.noAnswer(after: timeout))
            }
            let first = await group.next() ?? .unreachable(RelayFailReason.noAnswer(after: timeout))
            group.cancelAll()
            task.cancel(with: .goingAway, reason: nil)
            return first
        }
    }
}

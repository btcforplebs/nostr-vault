import Foundation

/// What the sweep will spend and what it will cost. The sweep spends every
/// unspent output at the address, confirmed or not, so the fee grows with
/// each one. Android: PendingSweep.estimatedVsize + MempoolApiService.AddressFunds.
enum BitcoinSweepEstimate {
    /// Outputs at or under this are dust and would not relay.
    static let dustLimit = 546

    /// Far past any relayable sweep; a bad count from mempool.space must not
    /// overflow the Int math below and trap the app.
    static let maxUTXOCount = 100_000

    /// Size of the sweep: every unspent output into one taproot output. Same
    /// as estimateSweepVsize in haven-go/bitcoin.go: 111 vB for one input,
    /// 169 for two.

    static func vsize(utxoCount: Int) -> Int {
        let inputs = min(max(1, utxoCount), maxUTXOCount)
        let nonWitness = 10 + 41 * inputs + 43
        let witness = 2 + 66 * inputs
        return (nonWitness * 4 + witness + 3) / 4
    }

    static func fee(utxoCount: Int, feeRate: Int) -> Int {
        vsize(utxoCount: utxoCount) * feeRate
    }

    /// Used, and said to be a guess, when no fee rates could be loaded.
    static let guessedFeeRate = 5

    /// Current fee rates in sat/vB, as FetchFeeEstimatesC hands them over.
    struct FeeRates: Decodable, Equatable {
        let fastestFee: Int
        let halfHourFee: Int
        let economyFee: Int

        /// Nil for an `{"error": …}` reply and for rates no block ever asked,
        /// which would overflow the fee sum and trap the app.
        /// A reply without rates reaches here as zeros (haven-go/bitcoin.go):
        /// nil too, or the sweep would go out at 1 sat/vB unannounced.
        init?(json: String) {
            guard let rates = try? JSONDecoder().decode(FeeRates.self, from: Data(json.utf8)),
                  [rates.fastestFee, rates.halfHourFee, rates.economyFee].allSatisfy((1...100_000).contains)
            else { return nil }
            self = rates
        }
    }

    /// The balance lookup before a sweep. A lookup that failed says so: it
    /// used to open the sweep with "0 sats".
    enum BalanceCheck: Equatable {
        case loading
        case failed
        case ready(AddressFunds)

        init(reply: AddressFunds?) {
            if let reply { self = .ready(reply) } else { self = .failed }
        }

        var buttonTitle: String {
            switch self {
            case .loading: return "Loading Balance..."
            case .failed: return "Try Again"
            case .ready: return "I Understand - Proceed to Sweep"
            }
        }
    }

    /// The spendable balance (sats) of an address and how many unspent outputs
    /// make it up, both funded − spent over confirmed and unconfirmed txos.
    struct AddressFunds: Equatable {
        let balanceSats: Int
        let utxoCount: Int

        /// Parses a mempool.space /api/address/<addr> reply; nil when it is
        /// not one. Int is 64-bit, so balances over 21.47 BTC fit.
        init?(mempoolJSON data: Data) {
            struct TxoStats: Decodable {
                let funded_txo_count: Int
                let funded_txo_sum: Int
                let spent_txo_count: Int
                let spent_txo_sum: Int
            }
            struct AddressStats: Decodable {
                let chain_stats: TxoStats
                let mempool_stats: TxoStats
            }
            guard let stats = try? JSONDecoder().decode(AddressStats.self, from: data) else { return nil }
            let c = stats.chain_stats, m = stats.mempool_stats
            // A reply whose sums overflow Int is not real; reject it rather than trap.
            func unspent(_ funded: [Int], _ spent: [Int]) -> Int? {
                var total = 0
                for (v, sign) in funded.map({ ($0, 1) }) + spent.map({ ($0, -1) }) {
                    let (r, overflow) = total.addingReportingOverflow(sign * v)
                    if overflow { return nil }
                    total = r
                }
                return max(0, total)
            }
            guard let balance = unspent([c.funded_txo_sum, m.funded_txo_sum], [c.spent_txo_sum, m.spent_txo_sum]),
                  let count = unspent([c.funded_txo_count, m.funded_txo_count], [c.spent_txo_count, m.spent_txo_count])
            else { return nil }
            self.init(balanceSats: balance, utxoCount: count)
        }

        init(balanceSats: Int, utxoCount: Int) {
            self.balanceSats = balanceSats
            self.utxoCount = utxoCount
        }
    }
}

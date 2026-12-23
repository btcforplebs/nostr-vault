import Combine
import Foundation

/// Why an invoice wasn't sent to a wallet (again).
enum InvoicePayRefusal: Error, LocalizedError, Equatable {
    case alreadyPaying, alreadyPaid, unclear
    /// The payment couldn't be written down first, so it wasn't started.
    case notSaved

    init(_ state: InvoicePayState) {
        switch state {
        case .paying: self = .alreadyPaying
        case .paid: self = .alreadyPaid
        case .unclear: self = .unclear
        }
    }

    /// An earlier payment of this invoice went through or still may, so this isn't a failed payment.
    var isRepeat: Bool { self != .notSaved }

    var errorDescription: String? {
        switch self {
        case .alreadyPaying: return "This invoice is already being paid."
        case .alreadyPaid: return "This invoice is already paid."
        case .unclear: return InvoiceCardPay.unclearWords
        case .notSaved: return "Nostr Vault couldn't save this payment on your device, so nothing was sent. Check your free space and try again."
        }
    }
}

/// The app's one record of invoice payments (`InvoicePayBook`), for every
/// screen, account and wallet. "Paying" is on disk before a wallet is asked,
/// so an app closed in the middle finds the invoice unclear when it reopens.
final class InvoicePayments: ObservableObject, @unchecked Sendable {
    static let shared = InvoicePayments(file: defaultFile)

    static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Haven", isDirectory: true).appendingPathComponent("invoice-payments.json")
    }

    private let file: URL
    private let lock = NSLock()
    /// Nil until the file was read.
    private var book: InvoicePayBook?
    /// Why the last try of an invoice definitely didn't pay, by its key. Until the app closes.
    private var failures: [String: String] = [:]

    init(file: URL) { self.file = file }

    /// Nil: this invoice can be paid.
    func state(of invoice: String) -> InvoicePayState? {
        let key = InvoicePayBook.key(invoice)
        return lock.withLock { (try? loaded())?.state(key) }
    }

    /// Why the last try definitely didn't pay. Nil once it is tried again.
    func failure(of invoice: String) -> String? {
        let key = InvoicePayBook.key(invoice)
        return lock.withLock { failures[key] }
    }

    /// Pays with `send` unless this invoice is being paid, was paid or may have
    /// been: then it throws an `InvoicePayRefusal` and `send` never runs.
    /// `unclear` says whether an error leaves the payment open; any other
    /// error means nothing was paid, and the invoice can be paid again: `words` says why.
    func run<Out>(_ invoice: String, unclear: (Error) -> Bool, words: (Error) -> String = { $0.localizedDescription },
                  send: () async throws -> Out) async throws -> Out {
        do { try begin(invoice) } catch {
            if (error as? InvoicePayRefusal)?.isRepeat == false { failed(invoice, words(error)) }
            throw error
        }
        do {
            let out = try await send()
            end(invoice, .paid)
            return out
        } catch {
            // A wait that was cut short says nothing about the payment.
            let open = error is CancellationError || unclear(error)
            end(invoice, open ? .unclear : nil, failure: open ? nil : words(error))
            throw error
        }
    }

    /// Checks and claims in one step, so of two taps at the same moment only one gets through.
    private func begin(_ invoice: String) throws {
        let key = InvoicePayBook.key(invoice)
        try lock.withLock {
            guard var next = try? loaded() else { throw InvoicePayRefusal.notSaved }
            if let state = next.state(key) { throw InvoicePayRefusal(state) }
            next.begin(invoice)
            do { try save(next) } catch { throw InvoicePayRefusal.notSaved }
            book = next
            failures[key] = nil
        }
        changed()
    }

    /// If this can't be saved, the file still says "paying", which reads as unclear after a restart.
    private func end(_ invoice: String, _ state: InvoicePayState?, failure: String? = nil) {
        let key = InvoicePayBook.key(invoice)
        lock.withLock {
            failures[key] = failure
            book?.end(key, state)
            if let book { try? save(book) }
        }
        changed()
    }

    private func failed(_ invoice: String, _ why: String) {
        lock.withLock { failures[InvoicePayBook.key(invoice)] = why }
        changed()
    }

    private func changed() {
        DispatchQueue.main.async { self.objectWillChange.send() }
    }

    // MARK: The file (call with the lock held)

    /// Throws while the file is there but can't be read (a locked phone): paying waits for it.
    private func loaded() throws -> InvoicePayBook {
        if let book { return book }
        var read = InvoicePayBook()
        do {
            let data = try Data(contentsOf: file)
            if let saved = try? JSONDecoder().decode(InvoicePayBook.self, from: data) {
                read = saved.afterRestart()
            } else {
                // Damaged: kept beside the new one, so paying isn't blocked for good.
                let aside = file.appendingPathExtension("damaged")
                try? FileManager.default.removeItem(at: aside)
                try FileManager.default.moveItem(at: file, to: aside)
            }
        } catch CocoaError.fileReadNoSuchFile {}
        book = read
        return read
    }

    private func save(_ book: InvoicePayBook) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(book).write(to: file, options: options)
    }
}

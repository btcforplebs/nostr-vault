import XCTest
@testable import MediaLogic

/// Setup never loses a key already saved: a copy that opens is kept first, or
/// nothing changes (Tron on #4124). Fake crypto: a key's public key is itself.
@MainActor
final class SetupKeySaverTests: XCTestCase {
    private final class Device {
        var owner: String?
        var refusesRead = false
        /// Reads answered before the keychain starts refusing.
        var readsLeft = Int.max
        var refusesCopyPassword = false
        var refusesCopy = false
        var copyPasswords: [String: String] = [:]
        var copies: [(npub: String, ncryptsec: String)] = []
        var made = 0

        var tools: SetupKeyTools {
            SetupKeyTools(
                password: { self.readsLeft -= 1; return self.refusesRead || self.readsLeft < 0 ? (nil, errSecInteractionNotAllowed)
                    : (self.owner, self.owner == nil ? errSecItemNotFound : errSecSuccess) },
                storePassword: { self.owner = $0 },
                deletePassword: { self.owner = nil },
                open: { Self.open($0.ownerNcryptsec, $1) },
                encrypt: { "ncryptsec1|\(NpubValidation.hexSecretKey(fromNsec: $0)!)|\($1)" },
                publicKey: { $0 },
                addCopy: { npub, key in
                    if self.refusesCopy { throw CocoaError(.fileWriteUnknown) }
                    if !self.copies.contains(where: { $0.ncryptsec == key }) { self.copies.append((npub, key)) }
                },
                keepCopyPassword: { password, account in
                    if self.refusesCopyPassword { return false }
                    self.copyPasswords[account] = password
                    return true
                },
                newPassword: { self.made += 1; return "made\(self.made)" })
        }

        static func open(_ ncryptsec: String, _ password: String) -> String? {
            let parts = ncryptsec.split(separator: "|").map(String.init)
            return parts.count == 3 && parts[2] == password ? parts[1] : nil
        }

        /// The keys whose copies open with the password kept for them.
        var recoverable: [String] {
            copies.compactMap { copy in
                copyPasswords[SetupKeyCopies.passwordAccount(ncryptsec: copy.ncryptsec)].flatMap { Self.open(copy.ncryptsec, $0) }
            }
        }
    }

    private let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
    private func npub(_ hex: String) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex)!)! }
    private func nsec(_ hex: String) -> String { Bech32.encode(hrp: "nsec", data: Bech32.hexToData(hex)!)! }

    private let device = Device()
    private lazy var config: HavenConfig = {
        var config = HavenConfig.default
        config.ownerNpub = npub(a)
        config.ownerNcryptsec = "ncryptsec1|\(a)|appmade"
        device.owner = "appmade"
        return config
    }()
    private var saver = SetupKeySaver()

    /// As the wizard does: the npub is saved only after the key.
    private func save(_ hex: String, key: Bool = true, password: String = "new", signer: Bool = false) throws {
        try saver.save(npub: npub(hex), nsec: key ? nsec(hex) : "", password: password, signer: signer, in: &config, tools: device.tools)
        config.ownerNpub = npub(hex)
    }

    private func assertNothingChanged(_ line: UInt = #line, _ work: () throws -> Void) {
        let key = config.ownerNcryptsec, plain = config.ownerNsec, account = config.ownerNpub, password = device.owner
        XCTAssertThrowsError(try work(), line: line)
        XCTAssertEqual(config.ownerNcryptsec, key, line: line)
        XCTAssertEqual(config.ownerNsec, plain, line: line)
        XCTAssertEqual(config.ownerNpub, account, line: line)
        XCTAssertEqual(device.owner, password, line: line)
    }

    func testAReplacedKeyStaysRecoverable() throws {
        try save(b)
        XCTAssertEqual(device.recoverable, [a])
        XCTAssertEqual(device.copies.map(\.npub), [npub(a)])
        XCTAssertEqual(Device.open(config.ownerNcryptsec, try XCTUnwrap(device.owner)), b)
        // The same key saved again on the next step makes no more copies.
        try save(b)
        XCTAssertEqual(device.copies.count, 1)
    }

    func testAClearedKeyStaysRecoverable() throws {
        try save(b, key: false, signer: true)
        XCTAssertEqual(config.ownerNcryptsec, "")
        XCTAssertNil(device.owner)
        XCTAssertEqual(device.recoverable, [a])
    }

    func testARefusedKeychainStopsSetup() {
        _ = config
        device.refusesRead = true
        assertNothingChanged { try save(b) }
        // A read-only account beside it too: the key could sign for it later.
        assertNothingChanged { try save(b, key: false, password: "") }
        device.refusesRead = false
        device.refusesCopyPassword = true
        assertNothingChanged { try save(b) }
        device.refusesCopyPassword = false
        device.refusesCopy = true
        assertNothingChanged { try save(b) }
    }

    /// The Mac can ask about each read, and one be allowed and the next not:
    /// whatever happens, the old key is still there or its copy opens.
    func testAKeychainThatRefusesPartwayLosesNothing() {
        let start = config
        for reads in 0...4 {
            config = start
            saver = SetupKeySaver()
            device.owner = "appmade"
            device.copies = []
            device.copyPasswords = [:]
            device.readsLeft = reads
            let saved = (try? save(b)) != nil
            XCTAssertEqual(saved, reads > 0, "\(reads) reads")
            if saved {
                XCTAssertEqual(device.recoverable, [a], "\(reads) reads")
            } else {
                XCTAssertEqual(Device.open(config.ownerNcryptsec, device.owner ?? ""), a, "\(reads) reads")
            }
        }
    }

    /// The app quit after the new password was saved, before config.json was.
    func testQuittingPartwayKeepsTheRightPassword() throws {
        let onDisk = config
        try save(b)
        config = onDisk
        saver = SetupKeySaver()
        try save(c, password: "third")
        XCTAssertEqual(device.recoverable, [a])
        XCTAssertEqual(Device.open(config.ownerNcryptsec, "third"), c)
    }

    /// "Create an account" saves the npub steps before the key.
    func testAKeyNobodyCanOpenKeepsItsOwnName() throws {
        _ = config
        device.owner = nil
        try save(b, password: "")
        XCTAssertEqual(config.ownerNcryptsec, "ncryptsec1|\(a)|appmade", "still there")
        try save(b)
        XCTAssertEqual(device.copies.map(\.npub), [npub(a)])
        XCTAssertEqual(device.copies.map(\.ncryptsec), ["ncryptsec1|\(a)|appmade"])
    }

    func testAPlainKeyIsCopiedEncrypted() throws {
        config.ownerNcryptsec = ""
        config.ownerNsec = nsec(a)
        device.owner = nil
        try save(b)
        XCTAssertEqual(device.recoverable, [a])
        XCTAssertTrue(device.copies.allSatisfy { $0.ncryptsec.hasPrefix("ncryptsec1") })
    }

    /// Another plain key beside the account's own encrypted one.
    func testASecondPlainKeyIsCopiedToo() throws {
        config.ownerNsec = nsec(c)
        try save(a)
        XCTAssertEqual(device.recoverable, [c])
        XCTAssertEqual(config.ownerNsec, "")
    }

    /// The same account's own key, typed again, needs no copy.
    func testTheAccountsOwnKeyIsWrittenAgainWithoutACopy() throws {
        config.ownerNsec = nsec(a)
        try save(a)
        XCTAssertEqual(device.copies.count, 0)
        XCTAssertEqual(device.owner, "new")
    }
}

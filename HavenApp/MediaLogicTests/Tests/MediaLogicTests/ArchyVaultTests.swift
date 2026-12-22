import CryptoKit
import XCTest
@testable import MediaLogic

/// A vault on an Archy box, as a saved vault: old saves load unchanged, and
/// nothing that knows the other ways to a vault can pick it up.
final class ArchyVaultTests: XCTestCase {
    static func npub(_ byte: String) -> String { MeshPairing.npub(hex: String(repeating: byte, count: 32)) }
    let node = npub("44"), vault = npub("11"), owner = npub("55"), mac = npub("66")

    var link: ArchyVaultLink { ArchyVaultLink(nodeNpub: node, port: 18181, vaultID: vault, ownerNpub: owner)! }

    private func config(_ json: String) throws -> HavenConfig {
        try JSONDecoder().decode(HavenConfig.self, from: Data(json.utf8))
    }

    func testOldSavedVaultsLoadAndSaveUnchanged() throws {
        let old = #"{"id":"mesh:\#(mac)","name":"Studio","kind":"mac","meshNpub":"\#(mac)","httpsURL":"https://v.example.com","order":1}"#
        let v = try JSONDecoder().decode(DesktopVault.self, from: Data(old.utf8))
        XCTAssertNil(v.archy)
        XCTAssertEqual(v.meshNpub, mac)
        XCTAssertEqual(v.httpsURL, "https://v.example.com")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? NSDictionary)
        let was = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(old.utf8)) as? NSDictionary)
        XCTAssertEqual(saved, was, "no new key in a vault that isn't on Archy")
    }

    func testArchyVaultSurvivesASave() throws {
        let v = DesktopVault(id: link.peer, name: "Box", kind: .box, archy: link, order: 0)
        XCTAssertEqual(try JSONDecoder().decode(DesktopVault.self, from: JSONEncoder().encode(v)), v)
    }

    /// Other ways in, or a link that can't be read, never make it a vault
    /// reached some other way.
    func testArchyVaultHasNoOtherWayIn() throws {
        XCTAssertNil(DesktopVault(id: "x", name: "", meshNpub: mac, httpsURL: "https://a.b", archy: link, order: 0).meshNpub)
        let both = #"{"id":"x","meshNpub":"\#(mac)","httpsURL":"https://a.b","archy":{"nodeNpub":"\#(node)","port":18181,"vaultID":"\#(vault)","ownerNpub":"\#(owner)"}}"#
        let v = try JSONDecoder().decode(DesktopVault.self, from: Data(both.utf8))
        XCTAssertEqual(v.archy, link)
        XCTAssertNil(v.meshNpub)
        XCTAssertNil(v.httpsURL)
        let broken = both.replacingOccurrences(of: "18181", with: "80")
        XCTAssertNil(try JSONDecoder().decode(LossyDesktopVault.self, from: Data(broken.utf8)).vault)
    }

    func testLinkRefusesBadParts() {
        XCTAssertNil(ArchyVaultLink(nodeNpub: node, port: 80, vaultID: vault, ownerNpub: owner), "80 is Archy's dashboard")
        XCTAssertNil(ArchyVaultLink(nodeNpub: node, port: 0, vaultID: vault, ownerNpub: owner))
        XCTAssertNil(ArchyVaultLink(nodeNpub: node, port: 65536, vaultID: vault, ownerNpub: owner))
        XCTAssertNil(ArchyVaultLink(nodeNpub: String(node.dropLast()) + "q", port: 18181, vaultID: vault, ownerNpub: owner))
        XCTAssertNil(ArchyVaultLink(nodeNpub: vault, port: 18181, vaultID: vault, ownerNpub: owner), "the vault ID is not a node")
        XCTAssertNil(ArchyVaultLink(nodeNpub: node, port: 18181, vaultID: vault, ownerNpub: vault))
    }

    func testStaysInTheListAndOutOfEveryOtherLane() throws {
        var c = HavenConfig()
        c.meshDevices = [MeshDevice(npub: mac, name: "Mac", role: .mac)]
        c.setArchyVault(link, name: "Box")
        c.takeInDesktopVaultSlot(ownNpub: nil)
        XCTAssertEqual(c.archyVaults.map(\.name), ["Box"], "kept, though it has no mesh or web address")
        XCTAssertEqual(c.desktopVaultMeshNpubs(ownNpub: nil), [mac], "the engine never dials it")
        XCTAssertEqual(c.desktopVaultWssURLs, [])
        XCTAssertEqual(DesktopVaultsLogic.envList(c.desktopVaultsInEffect(ownNpub: nil), slot: ""), "")
        XCTAssertEqual(c.archyPeers(ownerNpub: owner), [link.peer])
        XCTAssertEqual(c.archyPeers(ownerNpub: mac), [], "another account's things don't go there")
        XCTAssertNil(HomeVaultLogic.meshNpub(fromInput: link.peer), "its peer name is no mesh address")
        XCTAssertNil(FipsNodeRouteLogic.fipsAddress(npub: link.peer))
        XCTAssertEqual(c.setDesktopVaultAddress(id: link.peer, to: "https://a.b"), DesktopVaultsEditing.AddRefusal.archyOnly.message)
    }

    /// The box's node was reset: the same vault, a new way there.
    func testNewCodeForTheSameVaultReplacesItsWay() throws {
        var c = HavenConfig()
        c.setArchyVault(link, name: "Box")
        let moved = try XCTUnwrap(ArchyVaultLink(nodeNpub: mac, port: 18182, vaultID: vault, ownerNpub: owner))
        c.setArchyVault(moved, name: "")
        XCTAssertEqual(c.archyVaults.map(\.archy), [moved])
        XCTAssertEqual(c.archyVaults.map(\.name), ["Box"])
        c.deleteDesktopVault(id: link.peer)
        XCTAssertNil(c.archyLink(vaultID: vault))
        c.setArchyVault(link, name: "Again")
        XCTAssertEqual(c.archyLink(vaultID: vault), link)
    }

    /// Other devices refuse a whole settings file with a vault that has no
    /// address in it, and each device adds itself anyway.
    func testSettingsCopyLeavesItOutAndKeepsIt() throws {
        var c = HavenConfig()
        c.meshDevices = [MeshDevice(npub: mac, name: "Mac", role: .mac)]
        c.setArchyVault(link, name: "Box")
        c.takeInDesktopVaultSlot(ownNpub: nil)
        let records = CopySettings.vaultRecords(c, previous: [], ownNpub: nil, now: 1_767_000_300)
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(CopySettings.vaultsOK(records))
        let after = CopySettings.applyVaults(CopySettings.vaultEntries(records), to: c, ownNpub: nil)
        XCTAssertEqual(after.archyVaults.map(\.archy), [link])
    }

    // MARK: Signing

    func testRequestsNameTheVaultNotTheNode() throws {
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:5000/token"))
        let start = try XCTUnwrap(MeshKeyAuth.copyStartTags(base: base, receiver: link.peer))
        XCTAssertTrue(start.contains(["p", vault]))
        let up = try XCTUnwrap(MeshKeyAuth.blossomTags(verb: .upload, sha256s: [String(repeating: "a", count: 64)], receivers: [link.peer]))
        XCTAssertTrue(up.contains(["p", vault]))
        XCTAssertFalse((start + up).joined().contains { $0.contains(node) || $0.contains("archy:") || $0.contains("token") })
        // Every other device as before.
        XCTAssertTrue(try XCTUnwrap(MeshKeyAuth.copyStartTags(base: base, receiver: mac)).contains(["p", mac]))
    }

    func testDeleteEverywhereReachesIt() {
        let v = DesktopVault(id: link.peer, name: "Box", kind: .box, archy: link, order: 0)
        XCTAssertEqual(MeshDeleteTargets.of(devices: [], archy: [v], ownNpub: nil, includeHomeVault: true),
                       [MeshDeleteTarget(npub: link.peer, name: "Box")])
        XCTAssertEqual(MeshDeleteTargets.of(devices: [], archy: [v], ownNpub: nil, includeHomeVault: false), [])
    }

    /// A vault files a device's delete under its own account: another
    /// account's delete must not go there.
    func testDeleteEverywhereStaysWithItsAccount() throws {
        var c = HavenConfig()
        c.setArchyVault(link, name: "Box")
        let other = try XCTUnwrap(ArchyVaultLink(nodeNpub: node, port: 18182, vaultID: Self.npub("66"), ownerNpub: mac))
        c.setArchyVault(other, name: "Other")
        XCTAssertEqual(c.archyVaults(ownerNpub: owner).map(\.name), ["Box"])
        XCTAssertEqual(c.archyVaults(ownerNpub: mac).map(\.name), ["Other"])
        XCTAssertEqual(c.archyVaults(ownerNpub: Self.npub("77")), [])
        // The app passes on only the active account's.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp/Services/Blossom/BlossomService+MeshDelete.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("archy: config.archyVaults(ownerNpub: active)"))
    }
}

/// Adding this device: the link, the proof and the order things happen in.
final class ArchySetupTests: XCTestCase {
    let code = "00112233445566778899aabbccddeeff"
    let vaultHex = String(repeating: "11", count: 32), deviceHex = String(repeating: "22", count: 32)
    let eventID = String(repeating: "33", count: 32)
    let node = ArchyVaultTests.npub("44"), vault = ArchyVaultTests.npub("11"), owner = ArchyVaultTests.npub("55")
    let at: Int64 = 1_797_969_143
    var now: Date { Date(timeIntervalSince1970: TimeInterval(at)) }

    private func text(_ change: (String, String)? = nil, extra: String = "") -> String {
        let t = "nostrvault://archy?v=1&node=\(node)&port=18181&vault=\(vault)&owner=\(owner)&code=\(code)&exp=\(at + 600)&host=192.168.1.9" + extra
        return change.map { t.replacingOccurrences(of: $0.0, with: $0.1) } ?? t
    }

    private func setup() throws -> ArchySetup { try ArchySetup.parse(text(), now: now).get() }

    func testContractVector() {
        XCTAssertEqual(ArchySetup.addProof(code: code, vaultHex: vaultHex, deviceHex: deviceHex, createdAt: at),
                       "47b719902854c821699c761bb9dd652b734d32b89a98dbffb985f3656f1a2fb4")
        XCTAssertEqual(ArchySetup.okProof(code: code, vaultHex: vaultHex, deviceHex: deviceHex, eventID: eventID),
                       "0171a8ebcf8906dcec0028ce8fd48fd8665ecab4cdf6fc9fa2d52c18c1a1686f")
    }

    func testParse() throws {
        let s = try setup()
        XCTAssertEqual(s.link, ArchyVaultLink(nodeNpub: node, port: 18181, vaultID: vault, ownerNpub: owner))
        XCTAssertEqual(s.host, "192.168.1.9")
        XCTAssertNoThrow(try ArchySetup.parse(text(extra: "&later=1"), now: now).get(), "unknown fields are ignored")
        func why(_ t: String) -> ArchySetup.Refusal? {
            if case .failure(let r) = ArchySetup.parse(t, now: now) { return r } else { return nil }
        }
        XCTAssertEqual(why("archipelago://pair?tok=abc"), .archyLogin)
        XCTAssertEqual(why("nostrvault://group?ref=a"), .notSetup)
        XCTAssertEqual(why(node), .notSetup)
        XCTAssertEqual(why(text(("v=1&", "v=2&"))), .newer)
        XCTAssertEqual(why(text(("port=18181", "port=80"))), .broken)
        XCTAssertEqual(why(text((code, code.uppercased()))), .broken)
        XCTAssertEqual(why(text(extra: "&node=\(owner)")), .broken, "a field twice")
        XCTAssertEqual(why(text(("exp=\(at + 600)", "exp=\(at)"))), .expired)
    }

    private final class Log { var bases = 0, posts: [(URL, String, Data)] = [], tags: [[[String]]] = [] }

    private func steps(_ log: Log, device: String? = nil, base: URL? = URL(string: "http://127.0.0.1:5000/tok"),
                       answers: [(Int, Data)?]) -> ArchySetup.Steps {
        let device = device ?? deviceHex, id = eventID, now = self.now
        return .init(deviceHex: { device },
                     base: { _ in log.bases += 1; return base },
                     sign: { tags, _ in log.tags.append(tags); return (id, "signed") },
                     post: { url, auth, body in
                         log.posts.append((url, auth, body))
                         return answers[min(log.posts.count, answers.count) - 1].map { (status: $0.0, body: $0.1) }
                     },
                     pause: {}, now: { now })
    }

    private func ok(proof: String? = nil, vault: String? = nil) -> (Int, Data) {
        let proof = proof ?? ArchySetup.okProof(code: code, vaultHex: vaultHex, deviceHex: deviceHex, eventID: eventID)
        return (200, Data(#"{"v":1,"ok":true,"vault":"\#(vault ?? self.vault)","owner":"\#(owner)","proof":"\#(proof)"}"#.utf8))
    }

    func testAdds() async throws {
        let log = Log()
        let why = await (try setup()).add(accounts: [owner], name: "My iPhone", role: .phone, steps: steps(log, answers: [ok()]))
        XCTAssertNil(why)
        XCTAssertEqual(log.posts.map { $0.0.absoluteString }, ["http://127.0.0.1:5000/tok/archy/v1/devices"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: log.posts[0].2) as? NSDictionary)
        XCTAssertEqual(body, ["v": 1, "name": "My iPhone", "role": "phone"])
        let tags = log.tags[0]
        XCTAssertTrue(tags.contains(["u", "http://127.0.0.1:5000/archy/v1/devices"]))
        XCTAssertTrue(tags.contains(["p", vault]))
        let sum = SHA256.hash(data: log.posts[0].2).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(tags.contains(["payload", sum]))
        XCTAssertFalse(tags.joined().contains { $0.contains(code) }, "the code is never sent")
    }

    /// Nothing leaves this device for a vault of an account it doesn't have,
    /// or signed by an account key.
    func testStopsBeforeSending() async throws {
        let s = try setup()
        let log = Log()
        var why = await s.add(accounts: [node], name: "", role: .phone, steps: steps(log, answers: [ok()]))
        XCTAssertEqual(why, .otherAccount)
        why = await s.add(accounts: [owner], name: "", role: .phone,
                          steps: steps(log, device: String(repeating: "55", count: 32), answers: [ok()]))
        XCTAssertEqual(why, .noDeviceKey)
        XCTAssertEqual(log.bases, 0)
        why = await s.add(accounts: [owner], name: "", role: .phone, steps: steps(log, base: nil, answers: [ok()]))
        XCTAssertEqual(why, .nodeOff)
        XCTAssertTrue(log.posts.isEmpty)
        XCTAssertTrue(log.tags.isEmpty)
    }

    func testAnswerMustProveTheCode() async throws {
        let s = try setup()
        for bad in [ok(proof: String(repeating: "0", count: 64)), ok(vault: node), (200, Data("{}".utf8))] {
            let why = await s.add(accounts: [owner], name: "", role: .phone, steps: steps(Log(), answers: [bad]))
            XCTAssertEqual(why, .badProof)
        }
    }

    func testRetriesOnlyALostAnswerOrAStart() async throws {
        let s = try setup()
        var log = Log()
        var why = await s.add(accounts: [owner], name: "", role: .phone, steps: steps(log, answers: [nil, (503, Data()), ok()]))
        XCTAssertNil(why)
        XCTAssertEqual(log.tags.count, 3, "a new signature each time")
        log = Log()
        why = await s.add(accounts: [owner], name: "", role: .phone, steps: steps(log, answers: [(403, Data()), ok()]))
        XCTAssertEqual(why, .wrongCode)
        XCTAssertEqual(log.posts.count, 1)
    }
}

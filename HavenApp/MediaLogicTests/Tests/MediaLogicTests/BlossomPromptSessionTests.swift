import XCTest
import Darwin
@testable import MediaLogic

/// A media server that never answers holds the check before an upload, and
/// the delete that takes a photo back, no longer than their own limit.
final class BlossomPromptSessionTests: XCTestCase {
    private var listener: Int32 = -1

    override func tearDown() {
        if listener >= 0 { close(listener) }
        super.tearDown()
    }

    /// Takes connections on 127.0.0.1 and never says a word.
    private func silentServer() throws -> URL {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, length) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        XCTAssertTrue(ready)
        return try XCTUnwrap(URL(string: "https://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/photo"))
    }

    func testAServerThatNeverAnswersIsLetGoAtTheLimit() throws {
        let url = try silentServer()
        var asking: [Task<Void, Never>] = []
        var letGo: [XCTestExpectation] = []
        for method in ["HEAD", "DELETE"] {
            let done = expectation(description: "\(method) let go")
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 1
            asking.append(Task { [request] in
                let answer = try? await BlossomPromptSession.shared.data(for: request)
                XCTAssertNil(answer, method)
                done.fulfill()
            })
            letGo.append(done)
        }
        wait(for: letGo, timeout: 10)
        asking.forEach { $0.cancel() }
    }

    func testTheCheckAndTheTakeBackUseItAndUploadsDoNot() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services/Blossom")
        func code(_ file: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        }
        let delete = try code("BlossomService+Delete.swift")
        XCTAssertTrue(delete.contains("let outside = onlyIfUnused ? BlossomPromptSession.shared : remoteSession"))
        XCTAssertTrue(delete.contains("let session = isLocalhost(mirrorURL) ? localhostSession : outside"))
        XCTAssertTrue(delete.contains("let session = isLocalhost(url) ? localhostSession : BlossomPromptSession.shared"))
        for file in ["BlossomService+ServerUpload.swift", "BlossomService+ExternalMirror.swift"] {
            XCTAssertFalse(try code(file).contains("BlossomPromptSession"), file)
        }
    }
}

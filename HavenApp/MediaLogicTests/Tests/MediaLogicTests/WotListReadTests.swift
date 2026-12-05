import XCTest
@testable import MediaLogic

/// V-A9: a list rebuild never reads the web's file on the main thread; with
/// no web loaded it starts one read off main, and only one at a time.
final class WotListReadTests: XCTestCase {
    func testNoWebYetStartsOneOffMainRead() {
        XCTAssertEqual(WotListRead.step(graphEmpty: true, needsRead: true, readInFlight: false), .readOffMain)
        XCTAssertEqual(WotListRead.step(graphEmpty: true, needsRead: true, readInFlight: true), .useHeld,
                       "a rebuild per arriving event must not start a read each")
    }

    func testHeldWebOrUnchangedFileReadsNothing() {
        XCTAssertEqual(WotListRead.step(graphEmpty: false, needsRead: true, readInFlight: false), .useHeld)
        XCTAssertEqual(WotListRead.step(graphEmpty: true, needsRead: false, readInFlight: false), .useHeld,
                       "an empty web read from an unchanged file is the answer, not a reason to read again")
    }
}

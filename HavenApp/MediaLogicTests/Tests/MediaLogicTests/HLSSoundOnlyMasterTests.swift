import XCTest
@testable import MediaLogic

/// Livestream perf review #1 (2026-12-02): sound-only live loads audio, not video.
final class HLSSoundOnlyMasterTests: XCTestCase {
    /// zap.stream's shape, as served 2026-12-02: video variants plus a
    /// separate audio rendition.
    private let zap = """
    #EXTM3U
    #EXT-X-VERSION:6
    #EXT-X-MEDIA:TYPE=AUDIO,URI="45bf/live.m3u8",GROUP-ID="45bf",NAME="audio",DEFAULT=YES,AUTOSELECT=YES,CHANNELS="2"
    #EXT-X-STREAM-INF:BANDWIDTH=5030400,AVERAGE-BANDWIDTH=4192000,CODECS="avc1.4d0020,mp4a.40.2",RESOLUTION=1280x720,FRAME-RATE=30.303,AUDIO="45bf",CLOSED-CAPTIONS=NONE
    a967/live.m3u8?vt=x
    #EXT-X-STREAM-INF:BANDWIDTH=2030400,AVERAGE-BANDWIDTH=1692000,CODECS="avc1.4d001f,mp4a.40.2",RESOLUTION=854x480,FRAME-RATE=30.303,AUDIO="45bf",CLOSED-CAPTIONS=NONE
    5e01/live.m3u8?vt=x
    """

    func testAnAudioRenditionBecomesTheOnlyVariant() throws {
        let out = try XCTUnwrap(HLSSoundOnlyMaster.rewrite(zap))
        XCTAssertEqual(out, """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="mp4a.40.2"
        45bf/live.m3u8

        """)
        XCTAssertFalse(out.contains("a967"), "no video variant left to pick")
        XCTAssertFalse(out.contains("5e01"))
    }

    func testAnAudioOnlyVariantIsKept() throws {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,CODECS="avc1.64001f,mp4a.40.2"
        hi.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=96000,CODECS="mp4a.40.2"
        audio.m3u8
        """
        let out = try XCTUnwrap(HLSSoundOnlyMaster.rewrite(master))
        XCTAssertTrue(out.contains("audio.m3u8"))
        XCTAssertFalse(out.contains("hi.m3u8"))
    }

    func testMuxedSoundFallsBackToTheCheapestVariant() throws {
        let master = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
        1080/stream.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.64001e,mp4a.40.2"
        360/stream.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.64001f,mp4a.40.2"
        720/stream.m3u8
        """
        let out = try XCTUnwrap(HLSSoundOnlyMaster.rewrite(master))
        XCTAssertTrue(out.contains("360/stream.m3u8"))
        XCTAssertFalse(out.contains("1080/"))
        XCTAssertFalse(out.contains("720/"))
    }

    func testAMediaPlaylistIsLeftAlone() {
        let media = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:6
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:6.0,
        seg-155.m4s
        """
        XCTAssertNil(HLSSoundOnlyMaster.rewrite(media))
        XCTAssertNil(HLSSoundOnlyMaster.rewrite("not a playlist"))
    }

    func testAttributesWithCommasInQuotes() {
        let line = #"#EXT-X-STREAM-INF:BANDWIDTH=5030400,CODECS="avc1.4d0020,mp4a.40.2",AUDIO="g1""#
        XCTAssertEqual(HLSSoundOnlyMaster.attribute("CODECS", in: line), "avc1.4d0020,mp4a.40.2")
        XCTAssertEqual(HLSSoundOnlyMaster.attribute("AUDIO", in: line), "g1")
        XCTAssertEqual(HLSSoundOnlyMaster.attribute("BANDWIDTH", in: line), "5030400")
        XCTAssertNil(HLSSoundOnlyMaster.attribute("URI", in: line))
    }
}

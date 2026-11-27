import XCTest
@testable import StudioLANVid
@testable import StudioMedia

final class StudioMediaBaselineTests: XCTestCase {
    func testMediaStemAndDelayConstants() {
        XCTAssertTrue(LANVidRuntime.isABICompatible)
        XCTAssertEqual(StudioMediaConstants.stemSampleRateHz, 48_000.0)
        XCTAssertEqual(StudioMediaConstants.stemBitDepth, 24)
        XCTAssertEqual(StudioMediaConstants.minDelayMilliseconds, -150)
        XCTAssertEqual(StudioMediaConstants.maxDelayMilliseconds, 150)
    }
}

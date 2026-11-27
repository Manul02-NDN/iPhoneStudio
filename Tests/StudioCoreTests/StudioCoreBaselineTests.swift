import XCTest
@testable import StudioCore

final class StudioCoreBaselineTests: XCTestCase {
    func testDefaultBonjourAndLanguages() {
        XCTAssertEqual(StudioConstants.bonjourServiceType, "_iphonestudio._tcp")
        XCTAssertEqual(StudioLanguage.allCases, [.en, .uk, .ru])
    }
}

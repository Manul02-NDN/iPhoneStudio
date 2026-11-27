import XCTest
@testable import StudioMacUI

@MainActor
final class StudioMacBaselineTests: XCTestCase {
    func testMacRootViewInstantiates() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("BaselineMacView_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = MacStudioController(
            storageDirectoryURL: tempDir,
            defaultSaveFolderURL: tempDir,
            enableHardwareCapture: false,
            enableNetworkServices: false
        )
        defer { controller.shutdown() }

        let view = StudioMacRootView(controller: controller)
        XCTAssertNotNil(view)
    }
}

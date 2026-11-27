import XCTest
import CoreVideo
@testable import StudioCore
@testable import StudioLANVid

final class StudioLANVidPacerAndProfileTests: XCTestCase {

    private func makeNV12Frame(width: Int, height: Int, luma: UInt8 = 160) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pb
        )
        let buffer = try XCTUnwrap(pb, "CVPixelBufferCreate NV12 failed (\(status))")
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) {
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for row in 0..<height { memset(yBase.advanced(by: row * yStride), Int32(luma), width) }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self) {
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            for row in 0..<(height / 2) { memset(uvBase.advanced(by: row * uvStride), 128, width) }
        }
        LANVidPixelBufferHelpers.applyRec709Attachments(to: buffer)
        return buffer
    }

    private func waitUntil(timeoutSeconds: Double = 2.5, pollMs: UInt64 = 8, _ predicate: @escaping () -> Bool) async -> Bool {
        let deadline = ClockSyncEngine.monotonicSeconds() + timeoutSeconds
        while ClockSyncEngine.monotonicSeconds() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: pollMs * 1_000_000)
        }
        return predicate()
    }

    func testDefaultsDisableAutoAdaptiveAndPresetNeverDegradesUnderTransientChaos() async throws {
        let defaultRx = LANVidReceiverEngine(requestedPreset: .p1080Detailed)
        let defaultRxCfg = LANVidReceiverConfiguration()
        let defaultTxCfg = LANVidSenderConfiguration(destinationHost: "127.0.0.1")
        XCTAssertFalse(defaultRx.autoAdaptiveQualityEnabled)
        XCTAssertFalse(defaultRxCfg.autoAdaptiveQualityEnabled)
        XCTAssertTrue(defaultRxCfg.enableFramePacer)
        XCTAssertEqual(defaultRxCfg.latencyConfig, PreviewLatencyConfig(mode: .auto, manualMilliseconds: 40))
        XCTAssertFalse(defaultTxCfg.adaptiveQuality)
        XCTAssertFalse(defaultTxCfg.matchRecordingExactProfile)

        // Configure aggressive step-down thresholds on adaptiveController while keeping autoAdaptiveQualityEnabled == false.
        let strictAdaptive = LANVidAdaptiveController(
            requestedPreset: .p1080Detailed,
            stepDownLossThresholdPct: 0.5,
            stepDownLatencyP99Ms: 5.0,
            stepDownCooldownSeconds: 0.1
        )
        let rx = LANVidReceiverEngine(requestedPreset: .p1080Detailed, adaptiveController: strictAdaptive)
        XCTAssertFalse(rx.autoAdaptiveQualityEnabled)
        try rx.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0))

        let proxy = try LANVidUDPChaosProxy(
            targetReceiverPort: rx.localPort,
            profile: LANVidChaosProfile(burstLossPercent: 7.0, randomLossPercent: 1.0, jitterMilliseconds: 10.0, reorderPercent: 4.0)
        )
        let tx = LANVidSenderEngine()
        defer { tx.stop(); proxy.stop(); rx.stop() }

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
        }
        let box = Box()
        rx.onVideoFrame = { _, _, _, _ in box.lock.withLock { box.count += 1 } }
        try tx.start(destinationHost: "127.0.0.1", destinationPort: proxy.proxyPort, preset: .p1080Detailed, codec: .dct, fecGroupSize: 6)

        let frame = try makeNV12Frame(width: 1280, height: 720)
        for i in 0..<32 {
            try tx.pushPixelBufferSync(frame, timestampUs: UInt32(i * 16_667))
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        let delivered = await waitUntil(timeoutSeconds: 1.5) { box.lock.withLock { box.count >= 8 } }
        XCTAssertTrue(delivered)
        XCTAssertEqual(rx.adaptiveController.effectivePreset, .p1080Detailed, "Default config must never auto-downgrade quality under chaos")
    }

    func testSenderPaceMbpsPresetDownscalingAndMatchRecording120FPSProfile() async throws {
        XCTAssertEqual(LANVidSenderEngine.resolvedPaceMbps(destinationHost: "127.0.0.1", bitrateKbps: 9000), 0.0, accuracy: 1e-6)
        XCTAssertEqual(LANVidSenderEngine.resolvedPaceMbps(destinationHost: "192.168.1.42", bitrateKbps: 1800), 0.0, accuracy: 1e-6)
        XCTAssertEqual(LANVidSenderEngine.resolvedPaceMbps(destinationHost: "192.168.1.42", bitrateKbps: 9000), 0.0, accuracy: 1e-6)

        let rx = LANVidReceiverEngine(requestedPreset: .p480Light)
        let tx = LANVidSenderEngine()
        defer { tx.stop(); rx.stop() }

        final class DimCapture: @unchecked Sendable {
            let lock = NSLock()
            var widths: [Int] = []
            var heights: [Int] = []
        }
        let dims = DimCapture()
        rx.onVideoFrame = { pb, _, _, _ in
            dims.lock.withLock {
                dims.widths.append(CVPixelBufferGetWidth(pb))
                dims.heights.append(CVPixelBufferGetHeight(pb))
            }
        }

        try rx.start(configuration: LANVidReceiverConfiguration(
            bindIP: "127.0.0.1",
            bindPort: 0,
            latencyConfig: PreviewLatencyConfig(mode: .manual, manualMilliseconds: 10)
        ))
        try tx.start(configuration: LANVidSenderConfiguration(
            destinationHost: "127.0.0.1",
            destinationPort: rx.localPort,
            preset: .p480Light,
            codec: .h264,
            overrideFPS: 120.0,
            matchRecordingExactProfile: false
        ))
        XCTAssertEqual(tx.activePaceMbps, 0.0, accuracy: 1e-6)
        XCTAssertFalse(tx.matchRecordingExactProfile)

        // 1. Preset 480p Light must downscale 1080p buffers to 854x480 and apply 1.8 Mbps target.
        tx.updateStreamProfile(
            preset: .p480Light,
            orientation: .landscape,
            matchRecording: false,
            recordingResolution: .r1080p,
            recordingFPS: 120,
            recordingBitrateMbps: 25
        )
        XCTAssertEqual(tx.activePreset, .p480Light)
        XCTAssertEqual(tx.activeBitrateKbps, 1800)

        let buf1080 = try makeNV12Frame(width: 1920, height: 1080)
        for i in 0..<10 {
            tx.submitPixelBuffer(buf1080, presentationTimeSeconds: Double(i) * (1.0 / 30.0), captureFPS: 60)
            if dims.lock.withLock({ dims.widths.contains(854) }) { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        let got480 = await waitUntil(timeoutSeconds: 2.0) { dims.lock.withLock { dims.widths.contains(854) && dims.heights.contains(480) } }
        XCTAssertTrue(got480, "480p Light preset must downscale 1080p frames to 854x480: got \(dims.lock.withLock { zip(dims.widths, dims.heights).map { "\($0)x\($1)" } })")

        // 2. Clamping check: requesting 4K preview while recording 720p must clamp to 720p Smooth.
        tx.updateStreamProfile(
            preset: .p2160_4K,
            orientation: .landscape,
            matchRecording: false,
            recordingResolution: .r720p,
            recordingFPS: 60,
            recordingBitrateMbps: 16
        )
        XCTAssertEqual(tx.activePreset, .p720Smooth)
        XCTAssertEqual(tx.activeBitrateKbps, 4500)

        // 3. MatchRecording live switch: full 1080p resolution + 120 fps + recording bitrate without downscale.
        dims.lock.withLock { dims.widths.removeAll(); dims.heights.removeAll() }
        tx.updateStreamProfile(
            preset: .p480Light,
            orientation: .landscape,
            matchRecording: true,
            recordingResolution: .r1080p,
            recordingFPS: 120,
            recordingBitrateMbps: 25
        )
        XCTAssertTrue(tx.matchRecordingExactProfile)
        XCTAssertEqual(tx.recordingFPS, 120)
        XCTAssertEqual(tx.activeBitrateKbps, 25_000)

        for i in 0..<12 {
            tx.submitPixelBuffer(buf1080, presentationTimeSeconds: 10.0 + Double(i) * (1.0 / 120.0), captureFPS: 120)
            if dims.lock.withLock({ dims.widths.contains(1920) }) { break }
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        let got1080 = await waitUntil(timeoutSeconds: 2.0) { dims.lock.withLock { dims.widths.contains(1920) && dims.heights.contains(1080) } }
        XCTAssertTrue(got1080, "MatchRecording must preserve full 1920x1080 capture resolution without downscaling")
    }

    func testFramePacerAutoAndManualLatencySmoothPlaybackAndLiveSwitch() async throws {
        // 1. Live receiver with Auto latency over jittery ChaosProxy, then live switch to Manual 50ms and Bypass 10ms.
        let rx = LANVidReceiverEngine(
            requestedPreset: .p720Smooth,
            latencyConfig: PreviewLatencyConfig(mode: .auto)
        )
        try rx.start(configuration: LANVidReceiverConfiguration(
            bindIP: "127.0.0.1",
            bindPort: 0,
            latencyConfig: PreviewLatencyConfig(mode: .auto),
            enableFramePacer: true
        ))
        XCTAssertGreaterThanOrEqual(rx.effectiveBufferLatencyMs, 20.0)
        XCTAssertLessThanOrEqual(rx.effectiveBufferLatencyMs, 110.0)

        let proxy = try LANVidUDPChaosProxy(
            targetReceiverPort: rx.localPort,
            profile: LANVidChaosProfile(jitterMilliseconds: 10.0, reorderPercent: 4.0)
        )
        let tx = LANVidSenderEngine()
        defer { tx.stop(); proxy.stop(); rx.stop() }

        final class PacedCounter: @unchecked Sendable {
            let lock = NSLock()
            var delivered = 0
        }
        let counter = PacedCounter()
        rx.onVideoFrame = { _, _, _, _ in counter.lock.withLock { counter.delivered += 1 } }
        try tx.start(destinationHost: "127.0.0.1", destinationPort: proxy.proxyPort, preset: .p720Smooth, codec: .dct, fecGroupSize: 4)

        let frame720 = try makeNV12Frame(width: 1280, height: 720)
        for i in 0..<15 {
            try tx.pushPixelBufferSync(frame720, timestampUs: UInt32(i * 16_667))
            try await Task.sleep(nanoseconds: 14_000_000)
        }
        let autoDelivered = await waitUntil(timeoutSeconds: 1.5) { counter.lock.withLock { counter.delivered >= 8 } }
        XCTAssertTrue(autoDelivered, "Auto frame pacer must deliver smooth frames under Wi-Fi jitter")

        // Switch live to Manual 50ms without restarting socket.
        let portBefore = rx.localPort
        rx.applyLatencyConfig(PreviewLatencyConfig(mode: .manual, manualMilliseconds: 50))
        XCTAssertEqual(rx.localPort, portBefore)
        XCTAssertEqual(rx.latencyConfig, PreviewLatencyConfig(mode: .manual, manualMilliseconds: 50))
        XCTAssertEqual(rx.effectiveBufferLatencyMs, 50.0, accuracy: 0.5)

        let beforeManualCount = counter.lock.withLock { counter.delivered }
        for i in 15..<28 {
            try tx.pushPixelBufferSync(frame720, timestampUs: UInt32(i * 16_667))
            try await Task.sleep(nanoseconds: 14_000_000)
        }
        let manualDelivered = await waitUntil(timeoutSeconds: 1.5) { counter.lock.withLock { counter.delivered > beforeManualCount + 5 } }
        XCTAssertTrue(manualDelivered, "Manual 50ms latency mode must continue delivering smooth frames live")

        // Switch live to Manual <= 12ms bypass mode -> pacer latency drops to 0.
        rx.applyLatencyConfig(PreviewLatencyConfig(mode: .manual, manualMilliseconds: 10))
        XCTAssertEqual(rx.framePacer.effectiveLatencyMs, 0.0, accuracy: 1e-6)

        // 2. Direct LANVidFramePacer unit checks: jitter attack, 0.97 decay, and overrun > 6 drop guard.
        let pacer = LANVidFramePacer(latencyConfig: PreviewLatencyConfig(mode: .auto), enabled: true)
        let pacerBox = PacedCounter()
        pacer.start(latencyConfig: PreviewLatencyConfig(mode: .auto), enabled: true) { _, _, _, _ in
            pacerBox.lock.withLock { pacerBox.delivered += 1 }
        }
        defer { pacer.stop() }

        pacer.enqueue(pixelBuffer: frame720, frameID: 1, timestampUs: 0, isKeyframe: true, arrivalSeconds: 10.000)
        pacer.enqueue(pixelBuffer: frame720, frameID: 2, timestampUs: 16_667, isKeyframe: false, arrivalSeconds: 10.060)
        let attackedTarget = pacer.effectiveLatencyMs
        XCTAssertGreaterThan(attackedTarget, 20.0, "Wi-Fi jitter spike must raise auto target latency")

        // Feed steady zero-jitter frames and verify smooth 0.97 decay (does not snap instantaneously).
        for step in 1...6 {
            pacer.enqueue(
                pixelBuffer: frame720,
                frameID: UInt32(2 + step),
                timestampUs: UInt32((1 + step) * 16_667),
                isKeyframe: false,
                arrivalSeconds: 10.060 + Double(step) * 0.016667
            )
        }
        let decayedTarget = pacer.effectiveLatencyMs
        XCTAssertLessThan(decayedTarget, attackedTarget)
        XCTAssertGreaterThan(decayedTarget, 20.0, "Auto decay must be gradual (0.97) rather than snapping down")

        // Verify deterministic overrun drop when delivery queue is temporarily backed up (> 14 queued frames).
        let stallGate = DispatchSemaphore(value: 0)
        let unblockOnFirst = PacedCounter()
        let overrunPacer = LANVidFramePacer(latencyConfig: PreviewLatencyConfig(mode: .manual, manualMilliseconds: 80), enabled: true)
        let overrunWall = ClockSyncEngine.monotonicSeconds()
        overrunPacer.start(latencyConfig: PreviewLatencyConfig(mode: .manual, manualMilliseconds: 80), enabled: true) { _, _, _, _ in
            let first = unblockOnFirst.lock.withLock { () -> Bool in
                if unblockOnFirst.delivered == 0 {
                    unblockOnFirst.delivered = 1
                    return true
                }
                return false
            }
            if first { _ = stallGate.wait(timeout: .now() + 1.0) }
        }
        // Trigger one immediately-due frame so deliveryQueue blocks on stallGate, then enqueue 18 frames.
        overrunPacer.enqueue(pixelBuffer: frame720, frameID: 99, timestampUs: 0, isKeyframe: true, arrivalSeconds: overrunWall - 1.0)
        try await Task.sleep(nanoseconds: 20_000_000)
        for extra in 0..<18 {
            overrunPacer.enqueue(
                pixelBuffer: frame720,
                frameID: UInt32(100 + extra),
                timestampUs: UInt32((1 + extra) * 16_667),
                isKeyframe: false,
                arrivalSeconds: overrunWall + Double(extra) * 0.001
            )
        }
        XCTAssertGreaterThan(overrunPacer.droppedOverrunFrames, 0)
        XCTAssertLessThanOrEqual(overrunPacer.queuedFrameCount, 14)
        stallGate.signal()
        overrunPacer.stop()
    }
}

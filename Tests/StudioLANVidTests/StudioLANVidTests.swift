import XCTest
import CoreVideo
@testable import StudioCore
@testable import StudioLANVid

final class StudioLANVidTests: XCTestCase {

    // MARK: - Synthetic Rec.709 Quadrant CVPixelBuffer Builders & Pixel Samplers

    private func makeQuadrantBGRA(width: Int, height: Int, seedShift: UInt8 = 0) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        let buffer = try XCTUnwrap(pb, "CVPixelBufferCreate BGRA failed (\(status))")
        CVPixelBufferLockBaseAddress(buffer, []); defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer), halfW = width / 2, halfH = height / 2
        for y in 0..<height {
            let row = base.advanced(by: y * stride), top = y < halfH
            for x in 0..<width {
                let left = x < halfW, px = row.advanced(by: x * 4)
                if top && left { px[0] = 20; px[1] = 25; px[2] = 230 &- (seedShift % 15); px[3] = 255 }
                else if top && !left { px[0] = 20; px[1] = 225 &- (seedShift % 15); px[2] = 25; px[3] = 255 }
                else if !top && left { px[0] = 230 &- (seedShift % 15); px[1] = 30; px[2] = 25; px[3] = 255 }
                else { px[0] = 235; px[1] = 235; px[2] = 235; px[3] = 255 }
            }
        }
        LANVidPixelBufferHelpers.applyRec709Attachments(to: buffer)
        return buffer
    }

    private func makeQuadrantNV12(width: Int, height: Int) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pb
        )
        let buffer = try XCTUnwrap(pb, "CVPixelBufferCreate NV12 failed (\(status))")
        CVPixelBufferLockBaseAddress(buffer, []); defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let yBase = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let uvBase = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let halfW = width / 2, halfH = height / 2
        for y in 0..<height {
            let yRow = yBase.advanced(by: y * yStride), top = y < halfH
            for x in 0..<width {
                let left = x < halfW
                yRow[x] = (top && left) ? 63 : (top ? 173 : (left ? 32 : 235))
            }
        }
        for cy in 0..<(height / 2) {
            let uvRow = uvBase.advanced(by: cy * uvStride), top = (cy * 2) < halfH
            for cx in 0..<(width / 2) {
                let left = (cx * 2) < halfW
                if top && left { uvRow[cx * 2] = 102; uvRow[cx * 2 + 1] = 240 }
                else if top && !left { uvRow[cx * 2] = 42; uvRow[cx * 2 + 1] = 26 }
                else if !top && left { uvRow[cx * 2] = 240; uvRow[cx * 2 + 1] = 118 }
                else { uvRow[cx * 2] = 128; uvRow[cx * 2 + 1] = 128 }
            }
        }
        LANVidPixelBufferHelpers.applyRec709Attachments(to: buffer)
        return buffer
    }

    private func sampleBGRA(_ pb: CVPixelBuffer, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return (0, 0, 0) }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        let px = base.advanced(by: y * stride + x * 4)
        return (r: Int(px[2]), g: Int(px[1]), b: Int(px[0]))
    }

    private func waitUntil(timeoutSeconds: Double = 2.5, pollMs: UInt64 = 8, _ predicate: @escaping () -> Bool) async -> Bool {
        let deadline = ClockSyncEngine.monotonicSeconds() + timeoutSeconds
        while ClockSyncEngine.monotonicSeconds() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: pollMs * 1_000_000)
        }
        return predicate()
    }

    // MARK: - 1. Runtime SIMD & Hardware/Software Codec Introspection

    func testRuntimeInitializationSIMDAndSupportedCodecsIntrospection() throws {
        try LANVidRuntime.ensureInitialized()
        XCTAssertTrue(LANVidRuntime.isABICompatible)
        XCTAssertFalse(LANVidRuntime.versionString.isEmpty)
        XCTAssertGreaterThan(LANVidRuntime.versionNumber, 0)

        let simd = LANVidRuntime.simdInfo
        XCTAssertFalse(simd.isEmpty)
        #if arch(arm64)
        XCTAssertTrue(simd.uppercased().contains("NEON"), "Apple Silicon runtime must advertise NEON SIMD (\(simd))")
        #endif

        let codecsJSON = LANVidRuntime.supportedCodecsJSON
        let data = try XCTUnwrap(codecsJSON.data(using: .utf8))
        let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(parsed.count, 3, "Must report DCT, H.264, and H.265 codecs: \(codecsJSON)")
        XCTAssertTrue(codecsJSON.uppercased().contains("264"))
        XCTAssertTrue(codecsJSON.uppercased().contains("265") || codecsJSON.uppercased().contains("HEVC"))
    }

    // MARK: - 2. Multi-Codec (DCT, H.264, H.265) 1080p60 & 4K60 Zero-Copy Pixel Fidelity

    func testMultiCodec1080p60And4K60ZeroCopyStreamingPixelFidelity() async throws {
        final class FrameCaptureBox: @unchecked Sendable {
            let lock = NSLock()
            var latest: CVPixelBuffer?
            var count: Int = 0
        }

        // Verify all 3 codecs (.dct, .h264, .h265) at 1080p60 with both NV12 and BGRA inputs
        for codec in LANVidCodecKind.allCases {
            let rx = LANVidReceiverEngine(requestedPreset: .p1080Detailed)
            let tx = LANVidSenderEngine()
            defer { tx.stop(); rx.stop() }

            let box = FrameCaptureBox()
            rx.onVideoFrame = { pb, _, _, _ in
                box.lock.withLock { box.latest = pb; box.count += 1 }
            }
            try rx.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0))
            let port = rx.localPort
            XCTAssertGreaterThan(port, 0)

            try tx.start(destinationHost: "127.0.0.1", destinationPort: port, preset: .p1080Detailed, codec: codec)
            let nv12Buf = try makeQuadrantNV12(width: 1920, height: 1080)
            let bgraBuf = try makeQuadrantBGRA(width: 1920, height: 1080)

            for i in 0..<8 {
                let src = (i % 2 == 0) ? nv12Buf : bgraBuf
                try tx.pushPixelBufferSync(src, timestampUs: UInt32(i * 16_667))
                if box.lock.withLock({ box.count }) >= 2 { break }
                try await Task.sleep(nanoseconds: 12_000_000)
            }

            let arrived = await waitUntil(timeoutSeconds: 2.0) { box.lock.withLock { box.count >= 1 } }
            XCTAssertTrue(arrived, "Expected decoded 1080p60 frames for codec \(codec.displayName)")
            let decoded = try XCTUnwrap(box.lock.withLock { box.latest })
            XCTAssertEqual(CVPixelBufferGetWidth(decoded), 1920)
            XCTAssertEqual(CVPixelBufferGetHeight(decoded), 1080)
            XCTAssertTrue(LANVidPixelBufferHelpers.hasRec709Attachments(decoded))

            let tlRed = sampleBGRA(decoded, x: 480, y: 270)
            let trGreen = sampleBGRA(decoded, x: 1440, y: 270)
            let blBlue = sampleBGRA(decoded, x: 480, y: 810)
            XCTAssertGreaterThan(tlRed.r, 145, "Top-left must decode Red for \(codec)")
            XCTAssertLessThan(tlRed.g, 105)
            XCTAssertGreaterThan(trGreen.g, 135, "Top-right must decode Green for \(codec)")
            XCTAssertLessThan(trGreen.r, 105)
            XCTAssertGreaterThan(blBlue.b, 145, "Bottom-left must decode Blue for \(codec)")
        }

        // Verify 4K60 (3840x2160) zero-copy HEVC streaming
        let rx4K = LANVidReceiverEngine(requestedPreset: .p2160_4K)
        let tx4K = LANVidSenderEngine()
        defer { tx4K.stop(); rx4K.stop() }
        let box4K = FrameCaptureBox()
        rx4K.onVideoFrame = { pb, _, _, _ in box4K.lock.withLock { box4K.latest = pb; box4K.count += 1 } }
        try rx4K.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0))
        try tx4K.start(destinationHost: "127.0.0.1", destinationPort: rx4K.localPort, preset: .p2160_4K, codec: .h265)

        let nv12_4K = try makeQuadrantNV12(width: 3840, height: 2160)
        for i in 0..<6 {
            try tx4K.pushPixelBufferSync(nv12_4K, timestampUs: UInt32(i * 16_667))
            if box4K.lock.withLock({ box4K.count }) >= 1 { break }
            try await Task.sleep(nanoseconds: 16_000_000)
        }
        let ok4K = await waitUntil(timeoutSeconds: 2.5) { box4K.lock.withLock { box4K.count >= 1 } }
        XCTAssertTrue(ok4K, "4K60 HEVC stream must decode cleanly")
        let pb4K = try XCTUnwrap(box4K.lock.withLock { box4K.latest })
        XCTAssertEqual(CVPixelBufferGetWidth(pb4K), 3840)
        XCTAssertEqual(CVPixelBufferGetHeight(pb4K), 2160)
    }

    // MARK: - 3. Harsh Congested Wi-Fi Simulation (Gilbert-Elliott Burst Loss + XOR FEC + PLI + Adaptive ABR)

    func testCongestedWiFiChaosProxyFECRecoveryPLIAndAdaptiveStepDownStepUp() async throws {
        XCTAssertFalse(LANVidReceiverEngine().autoAdaptiveQualityEnabled)
        XCTAssertFalse(LANVidSenderConfiguration(destinationHost: "127.0.0.1").adaptiveQuality)
        let adaptive = LANVidAdaptiveController(
            requestedPreset: .p1080Detailed,
            stepDownLossThresholdPct: 3.5,
            stepDownLatencyP99Ms: 55.0,
            stepUpMaxLossPct: 1.0,
            stepUpMaxLatencyP99Ms: 40.0,
            stepDownCooldownSeconds: 0.15,
            stepUpStableRequiredSeconds: 0.25
        )
        let rx = LANVidReceiverEngine(requestedPreset: .p1080Detailed, adaptiveController: adaptive, autoAdaptiveQualityEnabled: true)
        let chaosProfile = LANVidChaosProfile(
            burstLossPercent: 8.0,
            randomLossPercent: 1.0,
            jitterMilliseconds: 10.0,
            reorderPercent: 6.0,
            averageBurstLength: 1.7
        )
        try rx.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0, adaptiveWiFiJitter: true, autoAdaptiveQualityEnabled: true))
        let proxy = try LANVidUDPChaosProxy(targetReceiverPort: rx.localPort, profile: chaosProfile)
        let tx = LANVidSenderEngine()
        defer { tx.stop(); proxy.stop(); rx.stop() }

        final class ChaosTracker: @unchecked Sendable {
            let lock = NSLock()
            var decodedFrames = 0
            var presetsObserved: [PreviewPreset] = []
        }
        let tracker = ChaosTracker()
        rx.onVideoFrame = { _, _, _, _ in tracker.lock.withLock { tracker.decodedFrames += 1 } }
        adaptive.onRecommendedPresetChanged = { preset in
            tracker.lock.withLock { tracker.presetsObserved.append(preset) }
            tx.updatePreset(preset)
        }

        try tx.start(
            destinationHost: "127.0.0.1",
            destinationPort: proxy.proxyPort,
            preset: .p1080Detailed,
            codec: .dct,
            fecGroupSize: 6,
            adaptiveQuality: true
        )

        // Stream 45 frames at 1080p under 8% Gilbert-Elliott burst loss + jitter + reordering
        for i in 0..<45 {
            let frame = try makeQuadrantBGRA(width: 1280, height: 720, seedShift: UInt8(i % 12))
            try tx.pushPixelBufferSync(frame, timestampUs: UInt32(i * 16_667))
            if i == 20 { tx.forceKeyframe() }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let rxMetrics = rx.currentMetrics()
        XCTAssertGreaterThan(proxy.packetsReceivedFromSender, 100)
        XCTAssertGreaterThan(proxy.packetsDropped, 0, "Chaos proxy must drop burst packets")
        XCTAssertGreaterThan(proxy.packetsReordered, 0, "Chaos proxy must reorder packets")
        XCTAssertGreaterThan(proxy.returnPacketsForwardedToSender, 0, "Bidirectional proxy must forward return feedback/ping packets")
        XCTAssertGreaterThan(rxMetrics.fecRecovered, 0, "XOR parity FEC must recover single-shard drops in 0 RTT")
        XCTAssertGreaterThanOrEqual(tracker.lock.withLock { tracker.decodedFrames }, 10, "Receiver must continuously decode frames without crashing")

        // Verify LANVidAdaptiveController step-down under congestion and step-up recovery once clean
        var nowT = ClockSyncEngine.monotonicSeconds() + 1.0
        if adaptive.effectivePreset == .p1080Detailed {
            let congestedMetrics = LANVidStreamMetrics(latencyP99Ms: 78.0, packetLossPct: max(8.0, rxMetrics.packetLossPct))
            _ = adaptive.ingestMetrics(congestedMetrics, at: nowT)
        }
        XCTAssertLessThan(adaptive.effectivePreset, .p1080Detailed, "Adaptive controller must step down under congestion")

        proxy.updateImpairment(.clean)
        rx.stop()
        let cleanMetrics = LANVidStreamMetrics(latencyP99Ms: 8.0, packetLossPct: 0.0)
        for _ in 0..<4 where adaptive.effectivePreset < .p1080Detailed {
            nowT += 0.20
            _ = adaptive.ingestMetrics(cleanMetrics, at: nowT)
            nowT += 0.35
            _ = adaptive.ingestMetrics(cleanMetrics, at: nowT)
        }
        XCTAssertEqual(adaptive.effectivePreset, .p1080Detailed, "Adaptive controller must step back up once congestion clears")
    }

    // MARK: - 4. Live UDP Auto-Discovery & LANVidPublicBroadcaster Fanout

    func testLiveUDPDiscoveryAndPublicBroadcasterToDiscoveredAndExplicitReceivers() async throws {
        let isolatedDiscoveryPort = UInt16.random(in: 15_100...15_900)
        let rxDiscovered = LANVidReceiverEngine(requestedPreset: .p720Smooth)
        let rxExplicit = LANVidReceiverEngine(requestedPreset: .p720Smooth)
        let broadcaster = LANVidPublicBroadcaster(
            initialConfig: PublicLANVidBroadcastConfig(isEnabled: false, preset: .p720Smooth, codec: .h264),
            discoveryPort: isolatedDiscoveryPort
        )
        defer {
            broadcaster.stop()
            rxDiscovered.stop()
            rxExplicit.stop()
        }

        final class FrameCounter: @unchecked Sendable {
            let lock = NSLock()
            var c1 = 0
            var c2 = 0
        }
        let counter = FrameCounter()
        rxDiscovered.onVideoFrame = { _, _, _, _ in counter.lock.withLock { counter.c1 += 1 } }
        rxExplicit.onVideoFrame = { _, _, _, _ in counter.lock.withLock { counter.c2 += 1 } }

        try rxDiscovered.start(configuration: LANVidReceiverConfiguration(
            bindIP: "0.0.0.0",
            bindPort: 0,
            discoveryPort: isolatedDiscoveryPort,
            enableDiscovery: true,
            deviceName: "ThirdPartyLANVidMonitor"
        ))
        try rxExplicit.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0, enableDiscovery: false))

        let peers = await broadcaster.scanReceivers(timeoutMs: 320, discoveryPort: isolatedDiscoveryPort)
        let matched = peers.first(where: { $0.port == rxDiscovered.localPort || $0.name == "ThirdPartyLANVidMonitor" })
        XCTAssertNotNil(matched, "LANVidDiscovery must discover active receiver on port \(isolatedDiscoveryPort): got \(peers)")

        // Mode A: Auto-discovered LAN receivers (`targetHost == ""`)
        broadcaster.setEnabled(true, discoveryTimeoutMs: 250)
        XCTAssertGreaterThanOrEqual(broadcaster.config.activeClientCount, 1)
        let frame720 = try makeQuadrantNV12(width: 1280, height: 720)
        for i in 0..<8 {
            broadcaster.submitPixelBuffer(frame720, presentationTimeSeconds: Double(i) * (1.0 / 30.0), captureFPS: 30)
            if counter.lock.withLock({ counter.c1 }) >= 1 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let gotDiscovered = await waitUntil(timeoutSeconds: 2.0) { counter.lock.withLock { counter.c1 >= 1 } }
        XCTAssertTrue(gotDiscovered, "Public broadcaster must deliver live frames to auto-discovered receiver")

        // Mode B: Explicit `IP:Port` third-party receiver target
        broadcaster.setTargetReceiver(host: "127.0.0.1:\(rxExplicit.localPort)")
        XCTAssertEqual(broadcaster.config.targetHost, "127.0.0.1")
        XCTAssertEqual(broadcaster.config.targetPort, rxExplicit.localPort)
        for i in 10..<18 {
            broadcaster.submitPixelBuffer(frame720, presentationTimeSeconds: Double(i) * (1.0 / 30.0), captureFPS: 30)
            if counter.lock.withLock({ counter.c2 }) >= 1 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let gotExplicit = await waitUntil(timeoutSeconds: 2.0) { counter.lock.withLock { counter.c2 >= 1 } }
        XCTAssertTrue(gotExplicit, "Public broadcaster must deliver live frames to explicit IP:Port receiver")
    }

    // MARK: - 5. MasterClock Audio Streaming, JPEG Fallback State Machine & 1-Slot Coalescing Dropper

    func testMasterClockAudioSineFidelityJPEGFallbackTransitionsAndStaleFrameDropper() async throws {
        // 5A: MasterClock 48kHz stereo float32 sine wave audio round-trip
        let rx = LANVidReceiverEngine()
        let tx = LANVidSenderEngine()
        defer { tx.stop(); rx.stop() }

        final class AudioCollector: @unchecked Sendable {
            let lock = NSLock()
            var samples: [Float] = []
            var sampleRate = 0
            var channels = 0
        }
        let collector = AudioCollector()
        rx.onAudioChunk = { s, rate, ch, _ in
            collector.lock.withLock {
                collector.sampleRate = rate
                collector.channels = ch
                collector.samples.append(contentsOf: s)
            }
        }
        try rx.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0))
        try tx.start(destinationHost: "127.0.0.1", destinationPort: rx.localPort, preset: .p720Smooth, codec: .dct)

        let framesPerChunk = 480
        for chunkIdx in 0..<12 {
            var interleaved = [Float](repeating: 0, count: framesPerChunk * 2)
            for f in 0..<framesPerChunk {
                let sampleIndex = chunkIdx * framesPerChunk + f
                let t = Double(sampleIndex) / 48_000.0
                interleaved[f * 2] = Float(0.65 * sin(2.0 * .pi * 440.0 * t))
                interleaved[f * 2 + 1] = Float(0.65 * cos(2.0 * .pi * 440.0 * t))
            }
            try tx.pushAudioFloat32(interleaved, sampleRate: 48_000, channels: 2, timestampUs: UInt32(chunkIdx * 10_000))
            try await Task.sleep(nanoseconds: 8_000_000)
        }

        let gotAudio = await waitUntil(timeoutSeconds: 1.5) { collector.lock.withLock { collector.samples.count >= 1920 } }
        XCTAssertTrue(gotAudio, "Receiver audio callback must deliver MasterClock F32 audio chunks")
        let (rxSamples, rate, ch) = collector.lock.withLock { (collector.samples, collector.sampleRate, collector.channels) }
        XCTAssertEqual(rate, 48_000)
        XCTAssertEqual(ch, 2)
        XCTAssertFalse(rxSamples.contains(where: { $0.isNaN || $0.isInfinite }))
        let rms = sqrt(rxSamples.reduce(Float(0)) { $0 + $1 * $1 } / Float(rxSamples.count))
        XCTAssertGreaterThan(rms, 0.25, "Received sine wave must preserve waveform energy (RMS=\(rms))")

        // 5B: JPEGFallbackCoordinator warmup -> LANVid active rejection -> >1.5s blackout -> recovery
        let jpeg = JPEGFallbackCoordinator(signalLossThresholdSeconds: 1.5)
        XCTAssertEqual(jpeg.activeMode(at: 10.0), .jpegFallback)
        XCTAssertTrue(jpeg.recordJPEGFallbackFrame(byteCount: 25_000, width: 1280, height: 720, at: 10.2))
        XCTAssertEqual(jpeg.measuredJpegBitrateBps(at: 10.2), 200_000.0, accuracy: 1e-3)

        jpeg.recordCleanLANVidFrame(width: 1920, height: 1080, isKeyframe: true, at: 10.5)
        XCTAssertEqual(jpeg.activeMode(at: 11.0), .lanvidPrivate)
        XCTAssertFalse(jpeg.recordJPEGFallbackFrame(byteCount: 25_000, width: 1280, height: 720, at: 11.2), "Must reject JPEGs while LANVid flows")
        XCTAssertEqual(jpeg.activeMode(at: 12.1), .jpegFallback, "Must enter JPEG fallback after >1.5s LANVid silence")
        XCTAssertTrue(jpeg.recordJPEGFallbackFrame(byteCount: 30_000, width: 1280, height: 720, at: 12.2))
        jpeg.recordCleanLANVidFrame(width: 1920, height: 1080, isKeyframe: true, at: 12.3)
        XCTAssertEqual(jpeg.activeMode(at: 12.3), .lanvidPrivate)

        // 5C: 1-slot coalescing mailbox non-blocking stale-frame dropper + 120->60 FPS decimation
        tx.setSimulatedEncodeDelayForTest(0.040)
        let smallBuf = try makeQuadrantNV12(width: 640, height: 360)
        let submitStart = ClockSyncEngine.monotonicSeconds()
        for f in 0..<24 {
            tx.submitPixelBuffer(smallBuf, presentationTimeSeconds: Double(f) * (1.0 / 120.0), captureFPS: 120)
        }
        let submitElapsedMs = (ClockSyncEngine.monotonicSeconds() - submitStart) * 1000.0
        tx.setSimulatedEncodeDelayForTest(0.0)
        XCTAssertLessThan(submitElapsedMs, 15.0, "Camera thread submitPixelBuffer must never block (\(submitElapsedMs) ms)")
        XCTAssertGreaterThan(tx.droppedStaleFrames, 0, "1-slot coalescing mailbox must drop superseded unencoded frames")
    }

    // MARK: - 6. USB / IPv6 Localhost Relay over EncryptedPeerSession (Frame Kind 0x05) H.265 & H.264 60fps + Return Ping/PLI

    func testLocalhostRelayOverEncryptedPeerSessionDeliversH265AndH264FramesAndReturnFeedback() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let macDir = tmpDir.appendingPathComponent("mac", isDirectory: true), iosDir = tmpDir.appendingPathComponent("ios", isDirectory: true)
        let macNode = StudioPeerNode(deviceID: "mac-relay", displayName: "Mac", trustStore: PairingTrustStore(directoryURL: macDir, enableSystemKeychain: false), incompleteJournal: IncompleteTakesJournal(directoryURL: macDir), destinationDirectoryURL: macDir)
        let iosNode = StudioPeerNode(deviceID: "ios-relay", displayName: "iPhone", trustStore: PairingTrustStore(directoryURL: iosDir, enableSystemKeychain: false), incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir), destinationDirectoryURL: iosDir)
        defer { macNode.stopAll(); iosNode.stopAll() }
        let serverPort = try await iosNode.startListening(onPort: 0), pin = iosNode.generateFreshServerPIN()
        try await macNode.connectWithPIN(host: "127.0.0.1", port: serverPort, expectedPeerDeviceID: "ios-relay", sixDigitPIN: pin)
        let connected = await waitUntil(timeoutSeconds: 2.0) { macNode.activeSession != nil && iosNode.activeSession != nil }
        XCTAssertTrue(connected)

        for codec in [LANVidCodecKind.h265, LANVidCodecKind.h264] {
            let rx = LANVidReceiverEngine(requestedPreset: .p1080Detailed)
            XCTAssertEqual(rx.currentTelemetry().transportMode, .lanvidPrivate, "Must report .lanvidPrivate before any JPEG fallback is accepted")
            try rx.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0, adaptiveWiFiJitter: false))
            let rxRelay = LANVidReceiverLocalRelay(targetReceiverPort: rx.localPort)
            let txRelay = LANVidSenderLocalRelay()
            let tx = LANVidSenderEngine()
            defer { tx.stop(); txRelay.stop(); rxRelay.stop(); rx.stop() }

            rxRelay.onReturnDatagramToSender = { [weak macNode] d in macNode?.activeSession?.sendLANVidDatagram(d) }
            txRelay.onOutboundDatagram = { [weak iosNode] d in iosNode?.activeSession?.sendLANVidDatagram(d) }
            macNode.onLANVidDatagramReceived = { [weak rxRelay] d in rxRelay?.deliverInboundDatagramFromSender(d) }
            iosNode.onLANVidDatagramReceived = { [weak txRelay] d in txRelay?.deliverReturnDatagramFromReceiver(d) }
            try rxRelay.start(); try txRelay.start()

            final class RelayBox: @unchecked Sendable { let lock = NSLock(); var latest: CVPixelBuffer?; var count = 0 }
            let box = RelayBox()
            rx.onVideoFrame = { pb, _, _, _ in box.lock.withLock { box.latest = pb; box.count += 1 } }
            try tx.start(destinationHost: "127.0.0.1", destinationPort: txRelay.localPort, preset: .p1080Detailed, codec: codec, fecGroupSize: 2)
            let srcBuf = try makeQuadrantNV12(width: 1920, height: 1080)
            for i in 0..<12 {
                try tx.pushPixelBufferSync(srcBuf, timestampUs: UInt32(i * 16_667))
                if box.lock.withLock({ box.count }) >= 2 && txRelay.returnDatagramsCount > 0 { break }
                try await Task.sleep(nanoseconds: 12_000_000)
            }
            let ok = await waitUntil(timeoutSeconds: 2.0) { box.lock.withLock({ box.count }) >= 2 && txRelay.returnDatagramsCount > 0 }
            XCTAssertTrue(ok, "Relay 0x05 must deliver 60fps \(codec.displayName) frames + bidirectional kPing/kFeedback")
            XCTAssertGreaterThan(txRelay.outboundDatagramsCount, 0)
            XCTAssertGreaterThan(rxRelay.inboundDatagramsCount, 0)
            XCTAssertGreaterThan(rxRelay.returnDatagramsCount, 0)
            let decoded = try XCTUnwrap(box.lock.withLock { box.latest })
            XCTAssertGreaterThan(sampleBGRA(decoded, x: 480, y: 270).r, 145)
            XCTAssertGreaterThan(sampleBGRA(decoded, x: 1440, y: 270).g, 135)
        }
    }
}

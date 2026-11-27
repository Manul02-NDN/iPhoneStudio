import XCTest
import AVFoundation
import CoreMedia
import CoreVideo
@testable import StudioCore
@testable import StudioLANVid
@testable import StudioMedia

final class StudioMediaVideoAndCompositionTests: XCTestCase {

    private func waitUntil(
        timeoutSeconds: Double = 2.5,
        pollMs: UInt64 = 8,
        _ predicate: @escaping @Sendable () -> Bool
    ) async -> Bool {
        let deadline = ClockSyncEngine.monotonicSeconds() + timeoutSeconds
        while ClockSyncEngine.monotonicSeconds() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: pollMs * 1_000_000)
        }
        return predicate()
    }

    // MARK: - 1. Hardware VideoToolbox Annex-B + Live LANVid Streaming Over Harsh Wi-Fi Chaos + JPEG Fallback

    func testHardwareVideoToolboxH264AndHEVCOverHarshWiFiChaos() async throws {
        // Verify < 1 us idle fast-return when neither pairedSender nor publicBroadcaster is attached
        let idleEncoder = LANVidPreviewVideoEncoder(codec: .hevc, requestedPreset: .p1080Detailed, orientation: .landscape)
        defer { idleEncoder.shutdown() }
        let idlePB = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1920, height: 1080, frameIndex: 0)
        let t0 = ClockSyncEngine.monotonicSeconds()
        for i in 0..<200 {
            let res = idleEncoder.submitCapturedFrame(
                idlePB,
                presentationTime: CMTime(value: Int64(i), timescale: 60),
                captureFPS: 60
            )
            XCTAssertNil(res)
        }
        let avgIdleUs = ((ClockSyncEngine.monotonicSeconds() - t0) / 200.0) * 1_000_000.0
        XCTAssertLessThan(avgIdleUs, 25.0, "Unattached submitCapturedFrame fast path must return immediately without encoding")

        for testedCodec in [VideoCodecOption.h264, VideoCodecOption.hevc] {
            try await runStandaloneAndLiveLANVidOverChaos(codec: testedCodec)
        }
    }

    private func runStandaloneAndLiveLANVidOverChaos(codec: VideoCodecOption) async throws {
        // Part A: Standalone zero-B-frame Annex-B encode/decode + dynamic resolution step-down + forced IDR + JPEG warmup/rejection
        let standaloneRx = LANVidReceiverEngine(requestedPreset: .p1080Detailed)
        let standaloneEncoder = LANVidPreviewVideoEncoder(
            codec: codec,
            requestedPreset: .p1080Detailed,
            orientation: .landscape
        )
        let standaloneDecoder = LANVidPreviewVideoDecoder(receiverEngine: standaloneRx)
        let jpegCodec = JPEGPreviewCodec()
        defer {
            standaloneEncoder.shutdown()
            standaloneDecoder.reset()
            standaloneRx.stop()
        }

        final class DecodedCollector: @unchecked Sendable {
            let lock = NSLock()
            var lanvidFrames: [DecodedPreviewFrame] = []
            var jpegFrames: [DecodedPreviewFrame] = []
            var observedWidths = Set<Int>()
        }
        let collector = DecodedCollector()
        standaloneDecoder.onDecodedPreviewFrame = { frame in
            collector.lock.withLock {
                if frame.transportMode == .lanvidPrivate {
                    collector.lanvidFrames.append(frame)
                    collector.observedWidths.insert(frame.width)
                } else if frame.transportMode == .jpegFallback {
                    collector.jpegFrames.append(frame)
                }
            }
        }

        // Pre-LANVid JPEG warmup frame at t = 0.001s before first LANVid keyframe arrives
        let warmupPB = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1920, height: 1080, frameIndex: 0)
        let warmupJPEG = try XCTUnwrap(jpegCodec.encodePacket(from: warmupPB, captureTimestampSeconds: 0.001))
        let acceptedWarmup = standaloneDecoder.ingestJPEGFallbackPacket(warmupJPEG, arrivalSeconds: 0.002)
        XCTAssertNotNil(acceptedWarmup, "Initial warmup JPEG must decode before first LANVid frame")
        XCTAssertEqual(standaloneDecoder.decodedJPEGFallbackFrameCount, 1)

        // Encode & decode 1080p Detailed frames, force mid-stream IDR, then step down to 480p Light
        for idx in 0..<18 {
            if idx == 8 {
                standaloneEncoder.forceNextKeyframe()
            }
            if idx == 10 {
                standaloneEncoder.requestedPreset = .p480Light
            }
            let srcPB = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1920, height: 1080, frameIndex: idx)
            XCTAssertTrue(SDRRec709Pipeline.hasRec709Attachments(srcPB))
            let pts = CMTime(value: Int64(idx), timescale: 60)
            if let au = try standaloneEncoder.encodeStandaloneAccessUnit(srcPB, presentationTime: pts, captureFPS: 60) {
                if idx == 8 {
                    XCTAssertTrue(au.isKeyframe, "forceNextKeyframe() must produce an immediate IDR access unit")
                }
                let decoded = try standaloneDecoder.decodeAnnexB(
                    au.annexBData,
                    codec: au.codec,
                    pts90kHz: au.pts90kHz,
                    isKeyframe: au.isKeyframe
                )
                XCTAssertEqual(decoded.transportMode, .lanvidPrivate)
                XCTAssertTrue(SDRRec709Pipeline.hasRec709Attachments(decoded.pixelBuffer))
            }
        }

        // While clean LANVid frames are active, stale JPEG fallback packets must be rejected!
        let rejectedJPEG = standaloneDecoder.ingestJPEGFallbackPacket(warmupJPEG, arrivalSeconds: ClockSyncEngine.monotonicSeconds())
        XCTAssertNil(rejectedJPEG, "JPEG fallback packets must be rejected while LANVid stream is healthy")
        XCTAssertEqual(standaloneDecoder.decodeErrorCount, 0)
        XCTAssertGreaterThanOrEqual(standaloneEncoder.forcedIDRCount, 1)
        XCTAssertGreaterThanOrEqual(standaloneDecoder.formatReconfigurationCount, 1)

        let widths = collector.lock.withLock { collector.observedWidths }
        XCTAssertTrue(widths.contains(1920), "Must decode initial 1080p Detailed frames")
        XCTAssertTrue(widths.contains(854), "Must reconfigure VTDecompressionSession cleanly on step-down to 480p Light")

        // Part B: End-to-end live UDP LANVidPreviewVideoEncoder -> LANVidSenderEngine -> LANVidUDPChaosProxy -> LANVidReceiverEngine -> LANVidPreviewVideoDecoder
        let receiver = LANVidReceiverEngine(requestedPreset: .p720Smooth)
        let decoder = LANVidPreviewVideoDecoder(receiverEngine: receiver)
        let sender = LANVidSenderEngine()
        let encoder = LANVidPreviewVideoEncoder(
            codec: codec,
            requestedPreset: .p720Smooth,
            orientation: .landscape,
            pairedSender: sender
        )
        try receiver.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0, adaptiveWiFiJitter: true))
        let chaosProxy = try LANVidUDPChaosProxy(
            targetReceiverPort: receiver.localPort,
            profile: LANVidChaosProfile(
                burstLossPercent: 6.0,
                randomLossPercent: 1.0,
                jitterMilliseconds: 8.0,
                reorderPercent: 5.0,
                averageBurstLength: 1.6
            )
        )
        defer {
            encoder.shutdown()
            sender.stop()
            chaosProxy.stop()
            receiver.stop()
            decoder.reset()
        }

        final class LiveFrameBox: @unchecked Sendable {
            let lock = NSLock()
            var frames: [DecodedPreviewFrame] = []
        }
        let liveBox = LiveFrameBox()
        decoder.onDecodedPreviewFrame = { f in
            liveBox.lock.withLock { liveBox.frames.append(f) }
        }

        try sender.start(
            destinationHost: "127.0.0.1",
            destinationPort: chaosProxy.proxyPort,
            preset: .p720Smooth,
            orientation: .landscape,
            codec: LANVidCodecKind(videoCodecOption: codec),
            fecGroupSize: 6,
            adaptiveQuality: true
        )

        let quadrant1080 = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1920, height: 1080)
        for f in 0..<28 {
            if f == 12 {
                encoder.forceNextKeyframe()
            }
            let pts = CMTime(value: Int64(f), timescale: 60)
            encoder.submitCapturedFrame(quadrant1080, presentationTime: pts, captureFPS: 60)
            try await Task.sleep(nanoseconds: 14_000_000)
        }

        let gotLive = await waitUntil(timeoutSeconds: 2.5) {
            decoder.decodedLANVidFrameCount >= 2
        }
        XCTAssertTrue(gotLive, "LANVidPreviewVideoDecoder must receive decoded frames over UDP chaos proxy (\(codec))")
        XCTAssertGreaterThan(chaosProxy.packetsReceivedFromSender, 10)

        let capturedLive = liveBox.lock.withLock { liveBox.frames }
        let sampleFrame = try XCTUnwrap(capturedLive.last)
        XCTAssertEqual(sampleFrame.transportMode, .lanvidPrivate)
        XCTAssertEqual(sampleFrame.width, 1280, "1080p input must hardware-downscale to p720Smooth (1280x720)")
        XCTAssertEqual(sampleFrame.height, 720)
        XCTAssertTrue(SDRRec709Pipeline.hasRec709Attachments(sampleFrame.pixelBuffer))

        // Verify preset & orientation updates propagate from LANVidPreviewVideoEncoder to pairedSender
        encoder.requestedPreset = .p480Light
        XCTAssertEqual(sender.activePreset, .p480Light)
        encoder.orientation = .portrait
        let telemetry = receiver.currentTelemetry()
        XCTAssertEqual(telemetry.transportMode, .lanvidPrivate)
    }

    // MARK: - 2. Camera Capabilities, 3 Codecs, Pause/Resume/Cancel, 120->60 Decimation & Independent 4K Recording vs LANVid Chaos

    func testCameraCapabilitiesThreeCodecsPauseResumeCancelAndIndependent4KVsPreview() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMediaRecorderTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Verify 1440p hardware-scaled capability extraction from 4K sensor formats + dynamic Mac FPS extraction
        let uvcFormats = [
            CameraFormatSummary(width: 640, height: 480, minFPS: 15, maxFPS: 30),
            CameraFormatSummary(width: 1280, height: 720, minFPS: 15, maxFPS: 60),
            CameraFormatSummary(width: 1920, height: 1080, minFPS: 15, maxFPS: 60),
            CameraFormatSummary(width: 3840, height: 2160, minFPS: 24, maxFPS: 30)
        ]
        let macCaps = CameraCapabilityBuilder.buildLensCapabilities(
            lens: .defaultMacPrimary,
            formats: uvcFormats,
            isMacCamera: true
        )
        XCTAssertEqual(macCaps.availableResolutions, [.r480p, .r720p, .r1080p, .r1440p, .r2160p])
        XCTAssertEqual(macCaps.availableFPS(for: .r2160p), [24, 25, 30])
        XCTAssertEqual(macCaps.availableFPS(for: .r1440p), [24, 25, 30], "1440p must be available scaled from 4K format")

        // Verify CameraCaptureManager lens zoom clamping
        let captureMgr = CameraCaptureManager(initialPreset: .p480Light)
        _ = captureMgr.refreshAvailableCameras()
        XCTAssertEqual(captureMgr.setCameraZoomFactor(99.0), captureMgr.capabilityMatrix.lenses.first?.maxZoomFactor ?? 4.0)
        XCTAssertEqual(captureMgr.setCameraZoomFactor(0.1), captureMgr.capabilityMatrix.lenses.first?.minZoomFactor ?? 1.0)

        // 2. Verify all 3 VideoCodecOptions (`.h264`, `.h264Compatible`, `.hevc`) & Portrait (`9:16`) SDR Rec.709 MOV encoding
        for codec in VideoCodecOption.allCases {
            let movURL = tempDir.appendingPathComponent("codec_\(codec.rawValue).mov")
            let recorder = LocalTakeVideoRecorder()
            let orientation: CaptureOrientation = (codec == .h264Compatible) ? .portrait : .landscape
            let params = CaptureParameters(
                resolution: .r720p,
                fps: 30,
                codec: codec,
                targetBitrateMbps: 10,
                orientation: orientation
            )
            try recorder.startRecording(to: movURL, parameters: params)
            for f in 0..<15 {
                let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(
                    width: params.outputDimensions.width,
                    height: params.outputDimensions.height,
                    frameIndex: f
                )
                try recorder.appendFrame(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
            }
            let summary = try await recorder.stopRecording()
            let metrics = try await TakeAssembler.measureVideoTrackMetrics(at: summary.outputURL)
            XCTAssertEqual(metrics.fourCC, codec.fourCCString)
            XCTAssertTrue(metrics.hasRec709ColorTags, "Recorded \(codec) MOV must carry Rec.709 SDR color tags")
            if orientation == .portrait {
                XCTAssertEqual(metrics.width, 720)
                XCTAssertEqual(metrics.height, 1280)
            } else {
                XCTAssertEqual(metrics.width, 1280)
                XCTAssertEqual(metrics.height, 720)
            }
            XCTAssertGreaterThan(metrics.averageBitrateMbps, 0.1)
        }

        // 3. Verify Cancel file deletion
        let cancelURL = tempDir.appendingPathComponent("cancelled_take.mov")
        let cancelRec = LocalTakeVideoRecorder()
        try cancelRec.startRecording(to: cancelURL, parameters: CaptureParameters(resolution: .r720p, fps: 30))
        let onePB = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 0)
        try cancelRec.appendFrame(onePB, presentationTime: .zero)
        cancelRec.cancelRecording()
        XCTAssertEqual(cancelRec.state, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelURL.path), "Cancel must delete temporary MOV file")

        // 4. CameraCaptureManager Dual-Path: Full 4K LocalTakeVideoRecorder (with Pause/Resume!) + 480p Light LANVidSenderEngine over Wi-Fi Chaos!
        let rxPreview = LANVidReceiverEngine(requestedPreset: .p480Light)
        let rxDecoder = LANVidPreviewVideoDecoder(receiverEngine: rxPreview)
        try rxPreview.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0))
        let dualChaos = try LANVidUDPChaosProxy(
            targetReceiverPort: rxPreview.localPort,
            profile: LANVidChaosProfile(
                burstLossPercent: 12.0,
                randomLossPercent: 2.0,
                jitterMilliseconds: 14.0,
                reorderPercent: 8.0,
                averageBurstLength: 2.0
            )
        )
        let txPreview = LANVidSenderEngine()
        try txPreview.start(
            destinationHost: "127.0.0.1",
            destinationPort: dualChaos.proxyPort,
            preset: .p480Light,
            orientation: .landscape,
            codec: .h265,
            fecGroupSize: 6,
            adaptiveQuality: true
        )
        let dualCaptureMgr = CameraCaptureManager(initialPreset: .p480Light, pairedSender: txPreview)
        defer {
            dualCaptureMgr.previewEncoder.shutdown()
            txPreview.stop()
            dualChaos.stop()
            rxPreview.stop()
            rxDecoder.reset()
        }

        final class PreviewSizeBox: @unchecked Sendable {
            let lock = NSLock()
            var lastWidth: Int = 0
            var count: Int = 0
        }
        let previewBox = PreviewSizeBox()
        rxDecoder.onDecodedPreviewFrame = { frame in
            previewBox.lock.withLock {
                previewBox.lastWidth = frame.width
                previewBox.count += 1
            }
        }

        let local4KURL = tempDir.appendingPathComponent("independent_4k_paused.mov")
        let params4K = CaptureParameters(
            resolution: .r2160p,
            fps: 30,
            codec: .hevc,
            targetBitrateMbps: 25,
            orientation: .landscape
        )
        try dualCaptureMgr.localRecorder.startRecording(to: local4KURL, parameters: params4K)

        let pb4K = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 3840, height: 2160, frameIndex: 1)
        // Feed 90 frames @ 30fps (3.0s wall time), pausing during frames [30 ..< 60] (1.0s paused!) -> net 60 frames = 2.0s!
        for f in 0..<90 {
            if f == 30 { try dualCaptureMgr.localRecorder.pauseRecording() }
            if f == 60 { try dualCaptureMgr.localRecorder.resumeRecording() }

            let pts = CMTime(value: Int64(f), timescale: 30)
            _ = try dualCaptureMgr.localRecorder.appendFrame(pb4K, presentationTime: pts)
            dualCaptureMgr.previewEncoder.submitCapturedFrame(pb4K, presentationTime: pts, captureFPS: 30)
            if f % 6 == 0 {
                try await Task.sleep(nanoseconds: 8_000_000)
            }
        }

        let summary4K = try await dualCaptureMgr.localRecorder.stopRecording()
        XCTAssertEqual(summary4K.width, 3840, "Local recording MUST stay full 4K 3840x2160 while LANVid preview is 480p Light under Wi-Fi chaos")
        XCTAssertEqual(summary4K.height, 2160)
        XCTAssertEqual(summary4K.frameCount, 60, "Paused frames [30..<60] must be excluded")
        XCTAssertEqual(summary4K.durationSeconds, 2.0, accuracy: 0.08, "Pause-compensated MOV duration must be 2.0s, not 3.0s")

        let gotDualPreview = await waitUntil(timeoutSeconds: 2.0) {
            previewBox.lock.withLock { previewBox.count >= 1 }
        }
        XCTAssertTrue(gotDualPreview, "LANVid 480p Light preview must deliver frames concurrently with 4K local recording")
        XCTAssertEqual(previewBox.lock.withLock { previewBox.lastWidth }, 854, "LANVid preview must scale independently to 854x480")

        // 5. Verify 120fps input to 60fps-max preset (`p720Smooth`) decimates preview output to <= 68 frames over 1.0s (120 input frames)!
        let preview60 = LANVidPreviewVideoEncoder(codec: .h264, requestedPreset: .p720Smooth, orientation: .landscape)
        defer { preview60.shutdown() }
        let pb720 = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 1)
        var emittedFrom120 = 0
        for f in 0..<120 {
            let pts120 = CMTime(value: Int64(f), timescale: 120)
            if (try preview60.encodeStandaloneAccessUnit(pb720, presentationTime: pts120, captureFPS: 120)) != nil {
                emittedFrom120 += 1
            }
        }
        XCTAssertLessThanOrEqual(emittedFrom120, 68, "120fps capture must decimate LANVid preview to <= 60fps cap")
        XCTAssertGreaterThanOrEqual(emittedFrom120, 50)
    }

    // MARK: - 3. Animated Crop/Zoom Composition + Dual Full-Frame MOV + Audio Formats + Reverse Gallery Mux

    func testAnimatedCropCompositionDualFullFrameMOVAudioFormatsAndReverseGalleryMux() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMediaCropMuxTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Create a 2.0s (60 frames @ 30fps) 1920x1080 4-quadrant SDR Rec.709 source MOV:
        // Top-Left = Red, Top-Right = Green, Bottom-Left = Blue, Bottom-Right = Yellow
        let sourceURL = tempDir.appendingPathComponent("quadrant_source_1080p.mov")
        let srcRecorder = LocalTakeVideoRecorder()
        let captureParams = CaptureParameters(
            resolution: .r1080p,
            fps: 30,
            codec: .h264,
            targetBitrateMbps: 20,
            orientation: .landscape
        )
        try srcRecorder.startRecording(to: sourceURL, parameters: captureParams)
        let quadrantFrame = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1920, height: 1080)
        for f in 0..<60 {
            try srcRecorder.appendFrame(quadrantFrame, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        _ = try await srcRecorder.stopRecording()

        // 2. Record animated pan+zoom keyframes via CropKeyframeRecorder:
        //    0.0s -> Top-Left Red quadrant `(0.02, 0.02, 0.42, 0.42)`
        //    0.9s -> Top-Right Green quadrant `(0.56, 0.02, 0.42, 0.42)`
        //    1.8s -> Bottom-Right Yellow quadrant `(0.56, 0.56, 0.42, 0.42)`
        let kfRecorder = CropKeyframeRecorder()
        kfRecorder.start(initialCrop: NormalizedCropRect(x: 0.02, y: 0.02, width: 0.42, height: 0.42))
        kfRecorder.pause()
        // Crop change during pause is deferred until resume!
        kfRecorder.recordCropChange(NormalizedCropRect(x: 0.56, y: 0.02, width: 0.42, height: 0.42), atTakeTimeSeconds: 99.0)
        kfRecorder.resume(atTakeTimeSeconds: 0.90)
        kfRecorder.recordCropChange(NormalizedCropRect(x: 0.56, y: 0.56, width: 0.42, height: 0.42), atTakeTimeSeconds: 1.80)
        let keyframes = kfRecorder.stop()
        XCTAssertTrue(keyframes.contains(where: \.crop.isCropped))

        // Synthesize 2.0s stereo 48 kHz test tone
        let sr = MasterSampleRate.hz48000
        let sampleCount = sr.rawValue * 2
        let stereoTone = StereoFloatAudioPayload(
            left: (0..<sampleCount).map { Float(0.4 * sin(2.0 * .pi * 440.0 * Double($0) / 48_000.0)) },
            right: (0..<sampleCount).map { Float(0.4 * sin(2.0 * .pi * 660.0 * Double($0) / 48_000.0)) },
            sampleRate: sr
        )

        let macOutDir = tempDir.appendingPathComponent("MacOut", isDirectory: true)
        let saveOpts = RecordingSaveOptions(
            destination: .macFolder,
            customFileNamePrefix: "PannedTake",
            macSaveFolderPath: macOutDir.path,
            compactH264AACMode: false,
            saveSeparateSourceStems48k24bit: false,
            keepFullFrameWhenCropped: true
        )

        let assembler = TakeAssembler()
        let completed = try await assembler.assembleMacTake(
            sourceVideoURL: sourceURL,
            captureParameters: captureParams,
            cropKeyframes: keyframes,
            masterStereoAudio: stereoTone,
            masterAudioFormat: .pcm24,
            saveOptions: saveOpts
        )

        // 3. Verify BOTH `<Take>.mov` (cropped) AND `<Take>_FullFrame.mov` (uncropped) exist & have measured bitrate!
        let croppedURL = URL(fileURLWithPath: completed.outputFileURLPath)
        let fullFramePath = try XCTUnwrap(completed.fullFrameFileURLPath, "keepFullFrameWhenCropped must export _FullFrame.mov")
        let fullFrameURL = URL(fileURLWithPath: fullFramePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: croppedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fullFrameURL.path))
        XCTAssertEqual(completed.resolutionWidth, 1920)
        XCTAssertEqual(completed.resolutionHeight, 1080)
        XCTAssertGreaterThan(completed.measuredVideoAverageBitrateMbps, 0.02)

        let directMeasured = try await TakeAssembler.measureVideoTrackAverageBitrateMbps(at: croppedURL)
        XCTAssertEqual(completed.measuredVideoAverageBitrateMbps, directMeasured, accuracy: 0.01)

        // 4. Visually sample decoded frames from Cropped MOV at t=0.05s (Red), t=0.95s (Green), t=1.85s (Yellow)!
        let pxEarly = try await sampleCenterRGBFromVideo(at: croppedURL, timeSeconds: 0.05)
        let pxMid = try await sampleCenterRGBFromVideo(at: croppedURL, timeSeconds: 0.95)
        let pxLate = try await sampleCenterRGBFromVideo(at: croppedURL, timeSeconds: 1.85)

        XCTAssertGreaterThan(pxEarly.r, 170, "At t=0.05s crop is over Top-Left Red quadrant (got \(pxEarly))")
        XCTAssertLessThan(pxEarly.g, 90)
        XCTAssertLessThan(pxEarly.b, 90)

        XCTAssertGreaterThan(pxMid.g, 160, "At t=0.95s crop panned to Top-Right Green quadrant (got \(pxMid))")
        XCTAssertLessThan(pxMid.r, 95)

        XCTAssertGreaterThan(pxLate.r, 170, "At t=1.85s crop panned to Bottom-Right Yellow quadrant (got \(pxLate))")
        XCTAssertGreaterThan(pxLate.g, 160)
        XCTAssertLessThan(pxLate.b, 95)

        // Verify FullFrame MOV still contains all 4 quadrants uncropped!
        let fullTL = try await sampleNormalizedRGBFromVideo(at: fullFrameURL, timeSeconds: 1.0, nx: 0.25, ny: 0.25)
        let fullBL = try await sampleNormalizedRGBFromVideo(at: fullFrameURL, timeSeconds: 1.0, nx: 0.25, ny: 0.75)
        XCTAssertGreaterThan(fullTL.r, 170, "FullFrame top-left must remain Red")
        XCTAssertGreaterThan(fullBL.b, 170, "FullFrame bottom-left must remain Blue")

        // 5. Verify all 3 MasterAudioFormats (`aac160k`, `pcm16`, `pcm24`) + `44.1 kHz` in finalized MOV audio track!
        for format in MasterAudioFormat.allCases {
            let rate: MasterSampleRate = (format == .pcm16) ? .hz44100 : .hz48000
            let count = rate.rawValue
            let audioPayload = StereoFloatAudioPayload(
                left: [Float](repeating: 0.25, count: count),
                right: [Float](repeating: -0.25, count: count),
                sampleRate: rate
            )
            let fmtOpts = RecordingSaveOptions(
                destination: .macFolder,
                customFileNamePrefix: "AudioFmt_\(format.rawValue)",
                macSaveFolderPath: macOutDir.path
            )
            let rec = try await assembler.assembleMacTake(
                sourceVideoURL: sourceURL,
                captureParameters: captureParams,
                cropKeyframes: [],
                masterStereoAudio: audioPayload,
                masterAudioFormat: format,
                saveOptions: fmtOpts
            )
            let asset = AVURLAsset(url: URL(fileURLWithPath: rec.outputFileURLPath))
            let aTracks = try await asset.loadTracks(withMediaType: .audio)
            let aTrack = try XCTUnwrap(aTracks.first)
            let descs = try await aTrack.load(.formatDescriptions)
            let asbdPtr = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(try XCTUnwrap(descs.first)))
            let asbd = asbdPtr.pointee
            XCTAssertEqual(Int(asbd.mSampleRate.rounded()), rate.rawValue)
            XCTAssertEqual(asbd.mChannelsPerFrame, 2)
            switch format {
            case .aac160k:
                XCTAssertEqual(asbd.mFormatID, kAudioFormatMPEG4AAC)
            case .pcm16:
                XCTAssertEqual(asbd.mFormatID, kAudioFormatLinearPCM)
                XCTAssertEqual(asbd.mBitsPerChannel, 16)
            case .pcm24:
                XCTAssertEqual(asbd.mFormatID, kAudioFormatLinearPCM)
                XCTAssertEqual(asbd.mBitsPerChannel, 24)
            }
        }

        // 6. Verify Reverse Mac-Mixer-to-iPhone-Photos workflow (`PhotosMediaService.finalizeAndSaveTakeToIPhonePhotos`)
        let macMixedWAVURL = tempDir.appendingPathComponent("MacMixedForGallery.wav")
        try StemFileWriter.writeWAVFile(
            channels: [stereoTone.left, stereoTone.right],
            sampleRate: 48_000,
            bitDepth: 24,
            to: macMixedWAVURL
        )

        final class SavedURLBox: @unchecked Sendable {
            var url: URL?
        }
        let savedBox = SavedURLBox()
        let photosService = PhotosMediaService { videoURL in
            savedBox.url = videoURL
            return "PHAsset-Mock-LocalID-998877"
        }

        let galleryRecord = try await photosService.finalizeAndSaveTakeToIPhonePhotos(
            iPhoneVideoURL: sourceURL,
            macMixedAudioURL: macMixedWAVURL,
            workingDirectoryURL: tempDir.appendingPathComponent("IPhoneStaging", isDirectory: true),
            takePrefix: "GalleryMixTake",
            captureParameters: captureParams,
            cropKeyframes: keyframes,
            audioFormat: .aac160k,
            sampleRate: .hz48000
        )

        XCTAssertEqual(galleryRecord.savedToIPhonePhotosAssetID, "PHAsset-Mock-LocalID-998877")
        let galleryMOV = try XCTUnwrap(savedBox.url)
        let galleryAsset = AVURLAsset(url: galleryMOV)
        let vTracks = try await galleryAsset.loadTracks(withMediaType: .video)
        let aTracks = try await galleryAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(vTracks.count, 1)
        XCTAssertEqual(aTracks.count, 1, "iPhone Gallery MOV must contain muxed Mac Mixer stereo audio track")
    }

    // MARK: - 4. Auto-Rotate Capture Parameters, Physical Rotation Angle, Zero-Copy Upright Path & Match-Recording Sync

    func testAutoRotateCaptureParametersPhysicalAngleZeroCopyAndMatchRecordingSync() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioMediaAutoRotateMatch_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let receiver = LANVidReceiverEngine(requestedPreset: .p720Smooth)
        let decoder = LANVidPreviewVideoDecoder(receiverEngine: receiver)
        try receiver.start(configuration: LANVidReceiverConfiguration(bindIP: "127.0.0.1", bindPort: 0))
        let sender = LANVidSenderEngine()
        try sender.start(
            destinationHost: "127.0.0.1",
            destinationPort: receiver.localPort,
            preset: .p720Smooth,
            orientation: .landscape,
            codec: .h265,
            fecGroupSize: 2,
            adaptiveQuality: false
        )

        let captureManager = CameraCaptureManager(initialPreset: .p720Smooth, pairedSender: sender)
        defer {
            captureManager.previewEncoder.shutdown()
            sender.stop()
            receiver.stop()
            decoder.reset()
        }

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var autoRotatedOrientations: [CaptureOrientation] = []
            var localFrames: [(width: Int, height: Int)] = []
            var decodedFrames: [(width: Int, height: Int)] = []
        }
        let collector = Collector()

        captureManager.onAutoRotatedOrientationChanged = { newOrientation in
            collector.lock.withLock {
                collector.autoRotatedOrientations.append(newOrientation)
            }
        }
        captureManager.onLocalPreviewFrame = { box, _ in
            collector.lock.withLock {
                collector.localFrames.append((
                    width: CVPixelBufferGetWidth(box.pixelBuffer),
                    height: CVPixelBufferGetHeight(box.pixelBuffer)
                ))
            }
        }
        decoder.onDecodedPreviewFrame = { frame in
            collector.lock.withLock {
                collector.decodedFrames.append((width: frame.width, height: frame.height))
            }
        }

        // 1. `applyCaptureParameters` respects `autoRotateOrientation == false` (locks orientation against physical flips)
        let lockedPortrait = captureManager.applyCaptureParameters(
            CaptureParameters(
                lensID: captureManager.captureParameters.lensID,
                resolution: .r720p,
                fps: 30,
                codec: .h264,
                targetBitrateMbps: 10,
                orientation: .portrait,
                autoRotateOrientation: false
            )
        )
        XCTAssertFalse(lockedPortrait.autoRotateOrientation)
        XCTAssertEqual(lockedPortrait.orientation, .portrait)
        XCTAssertEqual(captureManager.previewEncoder.orientation, .portrait)

        captureManager.applyPhysicalDeviceRotationAngle(0.0)
        XCTAssertEqual(captureManager.captureParameters.orientation, .portrait, "Physical rotation must be ignored when autoRotateOrientation is false")
        XCTAssertTrue(collector.lock.withLock { collector.autoRotatedOrientations.isEmpty })

        // Landscape raw frame when locked to portrait with autoRotateOrientation == false must enforce portrait dims (720x1280)
        let landscape720 = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 1)
        captureManager.processIncomingCameraPixelBuffer(landscape720, presentationTime: CMTime(value: 0, timescale: 30))
        XCTAssertEqual(captureManager.captureParameters.orientation, .portrait)
        let lockedLocal = try XCTUnwrap(collector.lock.withLock { collector.localFrames.last })
        XCTAssertEqual(lockedLocal.width, 720)
        XCTAssertEqual(lockedLocal.height, 1280)

        // 2. `applyCaptureParameters` respects `autoRotateOrientation == true` and updates cleanly on physical rotation angles
        let autoEnabled = captureManager.applyCaptureParameters(
            CaptureParameters(
                lensID: captureManager.captureParameters.lensID,
                resolution: .r720p,
                fps: 30,
                codec: .h264,
                targetBitrateMbps: 10,
                orientation: .landscape,
                autoRotateOrientation: true
            )
        )
        XCTAssertTrue(autoEnabled.autoRotateOrientation)
        XCTAssertEqual(autoEnabled.orientation, .landscape)

        captureManager.applyPhysicalDeviceRotationAngle(90.0)
        XCTAssertEqual(captureManager.captureParameters.orientation, .portrait)
        XCTAssertEqual(captureManager.previewEncoder.orientation, .portrait)
        XCTAssertEqual(collector.lock.withLock { collector.autoRotatedOrientations }, [.portrait])

        captureManager.applyPhysicalDeviceRotationAngle(180.0)
        XCTAssertEqual(captureManager.captureParameters.orientation, .landscape)
        XCTAssertEqual(captureManager.previewEncoder.orientation, .landscape)
        XCTAssertEqual(collector.lock.withLock { collector.autoRotatedOrientations }, [.portrait, .landscape])

        // 3. While actively recording, orientation stays locked even if physical angle flips
        let activeMOV = tempDir.appendingPathComponent("locked_while_recording.mov")
        try captureManager.localRecorder.startRecording(to: activeMOV, parameters: captureManager.captureParameters)
        captureManager.applyPhysicalDeviceRotationAngle(90.0)
        XCTAssertEqual(captureManager.captureParameters.orientation, .landscape, "Active recording must keep orientation locked")
        XCTAssertEqual(collector.lock.withLock { collector.autoRotatedOrientations }, [.portrait, .landscape])
        captureManager.localRecorder.cancelRecording()

        // 4. Zero-copy upright fast path when a rotated portrait frame (720x1280) arrives while idle with autoRotateOrientation == true
        collector.lock.withLock {
            collector.localFrames.removeAll()
            collector.autoRotatedOrientations.removeAll()
        }
        let portrait720 = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 720, height: 1280, frameIndex: 2)
        captureManager.processIncomingCameraPixelBuffer(portrait720, presentationTime: CMTime(value: 1, timescale: 30))
        XCTAssertEqual(captureManager.captureParameters.orientation, .portrait)
        XCTAssertEqual(collector.lock.withLock { collector.autoRotatedOrientations }, [.portrait])
        let fastPathLocal = try XCTUnwrap(collector.lock.withLock { collector.localFrames.last })
        XCTAssertEqual(fastPathLocal.width, 720, "Auto-rotated portrait frame must NOT be cropped back into landscape")
        XCTAssertEqual(fastPathLocal.height, 1280)

        // 5. Verify `syncStreamProfile` clamps preset when `matchRecording == false` and transmits exact recording profile when `matchRecording == true`
        let recParams1080_120 = CaptureParameters(
            resolution: .r1080p,
            fps: 120,
            codec: .hevc,
            targetBitrateMbps: 65,
            orientation: .landscape,
            autoRotateOrientation: true
        )
        captureManager.previewEncoder.syncStreamProfile(
            preset: .p2160_4K,
            orientation: .portrait,
            matchRecording: false,
            recordingParameters: CaptureParameters(resolution: .r720p, fps: 30, targetBitrateMbps: 10, orientation: .portrait)
        )
        XCTAssertFalse(captureManager.previewEncoder.previewMatchesRecordingQuality)
        XCTAssertEqual(sender.activePreset, .p720Smooth, "Preview preset must clamp to recording resolution (720p)")
        XCTAssertEqual(sender.activeOrientation, .portrait)
        XCTAssertFalse(sender.matchRecordingExactProfile)

        captureManager.previewEncoder.syncStreamProfile(
            preset: .p480Light,
            orientation: .landscape,
            matchRecording: true,
            recordingParameters: recParams1080_120
        )
        XCTAssertTrue(captureManager.previewEncoder.previewMatchesRecordingQuality)
        XCTAssertEqual(captureManager.previewEncoder.captureParameters, recParams1080_120)
        XCTAssertTrue(sender.matchRecordingExactProfile)
        XCTAssertEqual(sender.recordingFPS, 120)
        XCTAssertEqual(sender.activeBitrateKbps, 65_000)

        collector.lock.withLock { collector.decodedFrames.removeAll() }
        let frame1080 = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1920, height: 1080)
        for i in 0..<8 {
            let pts = CMTime(value: Int64(i + 10), timescale: 120)
            captureManager.previewEncoder.submitCapturedFrame(frame1080, presentationTime: pts, captureFPS: 120)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let gotMatchedFrame = await waitUntil(timeoutSeconds: 2.0) {
            collector.lock.withLock { collector.decodedFrames.contains(where: { $0.width == 1920 && $0.height == 1080 }) }
        }
        XCTAssertTrue(gotMatchedFrame, "Match-Recording mode must stream full 1920x1080 without clamping down to p480Light")
    }

    // MARK: - Pixel Sampling Helper

    private func sampleCenterRGBFromVideo(at url: URL, timeSeconds: Double) async throws -> (r: Int, g: Int, b: Int) {
        try await sampleNormalizedRGBFromVideo(at: url, timeSeconds: timeSeconds, nx: 0.5, ny: 0.5)
    }

    private func sampleNormalizedRGBFromVideo(
        at url: URL,
        timeSeconds: Double,
        nx: Double,
        ny: Double
    ) async throws -> (r: Int, g: Int, b: Int) {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let cmTime = CMTime(seconds: timeSeconds, preferredTimescale: 600)
        let (cgImage, _) = try await generator.image(at: cmTime)
        let w = cgImage.width
        let h = cgImage.height
        let pxX = min(w - 1, max(0, Int(nx * Double(w))))
        let pxY = min(h - 1, max(0, Int(ny * Double(h))))

        var rgba = [UInt8](repeating: 0, count: 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0, 0, 0)
        }
        // Draw shifted so `(pxX, pxY)` (from top-left of CGImage) lands inside the 1x1 context
        ctx.draw(
            cgImage,
            in: CGRect(x: -pxX, y: -(h - 1 - pxY), width: w, height: h)
        )
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }
}

import XCTest
import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import CryptoKit
import Network
@testable import StudioCore
@testable import StudioLANVid
@testable import StudioMedia
@testable import StudioMacUI

@MainActor
final class StudioMacNetworkTakesAndNLETests: XCTestCase {

    private var tempDir: URL!
    private var suiteName: String!
    private var testDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let id = UUID().uuidString
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMacNetNLE_\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "com.pashamac.iphonestudio.macnettests.\(id)"
        testDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        if let suiteName {
            testDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeController(
        storageSubfolder: String = "MacStorage",
        saveSubfolder: String = "MacTakes",
        freeDiskBytes: Int64 = 50_000_000_000
    ) -> MacStudioController {
        let storageURL = tempDir.appendingPathComponent(storageSubfolder, isDirectory: true)
        let saveURL = tempDir.appendingPathComponent(saveSubfolder, isDirectory: true)
        let diskMonitor = DiskSpaceMonitor(
            warningThresholdBytes: 2_000_000_000,
            criticalStopThresholdBytes: 500_000_000,
            capacityQuery: { _ in freeDiskBytes }
        )
        return MacStudioController(
            userDefaults: testDefaults,
            storageDirectoryURL: storageURL,
            defaultSaveFolderURL: saveURL,
            enableHardwareCapture: false,
            enableNetworkServices: false,
            diskSpaceMonitor: diskMonitor
        )
    }

    // MARK: - 1. Critical Disk Space Guard, Cancel Confirmation, Local Take Recording (Animated Crop + Full Frame + 48k/24b Stems + Latest Take Bitrate) & Trash Confirmation

    func testDiskSpaceGuardCancelConfirmationAndCompleteLocalTakeWithAnimatedCropStemsAndMeasuredBitrate() async throws {
        // Part A: Critical disk space (< 500 MB) MUST block recording and display critical error banner!
        do {
            let lowSpaceController = makeController(storageSubfolder: "LowDisk", saveSubfolder: "LowDiskOut", freeDiskBytes: 120_000_000)
            defer { lowSpaceController.shutdown() }
            let blockedStart = await lowSpaceController.startRecording()
            XCTAssertFalse(blockedStart, "Critical low disk space must block recording")
            XCTAssertEqual(lowSpaceController.lifecycleState, .idle)
            XCTAssertEqual(lowSpaceController.activeBanner?.severity, .error)
        }

        // Part B: Cancel Recording MUST require explicit confirmation before deleting media (Section 5.2)
        let controller = makeController()
        defer { controller.shutdown() }

        controller.setCaptureResolution(.r720p)
        controller.setCaptureFPS(30)
        controller.setCaptureCodec(.h264)
        controller.setTargetBitrateMbps(10)

        let startedCancelTake = await controller.startRecording()
        XCTAssertTrue(startedCancelTake)
        XCTAssertTrue(controller.lifecycleState.canCancel)

        let pb0 = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
        controller.injectSyntheticCameraFrame(pb0, presentationTime: CMTime(value: 0, timescale: 30))

        controller.requestCancelRecording()
        XCTAssertTrue(controller.isShowingCancelTakeConfirmation, "Cancel must trigger confirmation dialog first")
        XCTAssertEqual(controller.cameraCaptureManager.localRecorder.state, .recording, "Recorder must stay alive until user confirms")

        // Dismissing cancel dialog keeps recording alive!
        controller.dismissCancelRecording()
        XCTAssertFalse(controller.isShowingCancelTakeConfirmation)
        XCTAssertEqual(controller.cameraCaptureManager.localRecorder.state, .recording)

        // Confirming cancel aborts recording & deletes temporary media!
        controller.requestCancelRecording()
        controller.confirmCancelRecording()
        XCTAssertEqual(controller.lifecycleState, .idle)
        XCTAssertEqual(controller.cameraCaptureManager.localRecorder.state, .idle)

        // Part C: Full Local Take Recording with Pause/Resume, Animated Crop, Keep Full Frame, Keep Speech, Metronome Interval & 48kHz/24-bit Stems
        controller.setCustomFileNamePrefix("StudioMasterTake")
        controller.setSaveSeparateSourceStems(true)
        controller.setKeepFullFrameWhenCropped(true)
        controller.setMasterSampleRate(.hz48000)
        controller.setMasterAudioFormat(.pcm24)

        if let firstSourceID = controller.mixerState.sources.first?.id {
            controller.setSourceKeepSpeech(sourceID: firstSourceID, enabled: true)
            controller.setSourceDelayMilliseconds(sourceID: firstSourceID, delayMs: 0)
        }

        // Start zoomed into Top-Left Red quadrant
        controller.commitCropRect(NormalizedCropRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5))

        let startedReal = await controller.startRecording()
        XCTAssertTrue(startedReal)

        let activeDevID = controller.mixerState.sources.first?.deviceID ?? "mac.mic"
        let audioChunk = MultiChannelDeviceAudioBlock(
            deviceID: activeDevID,
            nonInterleavedChannels: [[Float](repeating: 0.25, count: 24_000)] // 0.5s chunk @ 48 kHz
        )

        // Record 0.0..0.5s (15 frames) in Top-Left Red, turn Metronome ON at 0.5s, Pause/Resume, then pan to Bottom-Right Yellow for 0.5..1.0s!
        for f in 0..<15 {
            let pb = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
            controller.injectSyntheticCameraFrame(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        _ = controller.mixerEngine.processRealTimeQuantum(frameCount: 24_000, deviceBlocks: [activeDevID: audioChunk])

        controller.setMetronomeRunning(true)
        controller.pauseRecording()
        XCTAssertTrue(controller.lifecycleState.canResume)

        // Frames arriving while paused must be ignored and pause-compensated cleanly
        controller.injectSyntheticCameraFrame(pb0, presentationTime: CMTime(value: 15, timescale: 30))
        controller.injectSyntheticCameraFrame(pb0, presentationTime: CMTime(value: 25, timescale: 30))

        controller.resumeRecording()
        controller.commitCropRect(NormalizedCropRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))

        for f in 0..<15 {
            let pb = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
            controller.injectSyntheticCameraFrame(pb, presentationTime: CMTime(value: Int64(30 + f), timescale: 30))
        }
        _ = controller.mixerEngine.processRealTimeQuantum(frameCount: 24_000, deviceBlocks: [activeDevID: audioChunk])

        let maybeCompletedTake = await controller.stopRecording()
        let completedTake = try XCTUnwrap(maybeCompletedTake)
        XCTAssertEqual(controller.lifecycleState, .idle)

        // Verify Latest Take Card populated with actual measured video bitrate!
        XCTAssertEqual(controller.latestTake?.id, completedTake.id)
        XCTAssertEqual(completedTake.displayName, "StudioMasterTake.mov")
        XCTAssertGreaterThan(completedTake.measuredVideoAverageBitrateMbps, 0.05, "Measured average video bitrate must be > 0 Mbps")
        XCTAssertEqual(completedTake.durationSeconds, 1.0, accuracy: 0.12)
        XCTAssertTrue(FileManager.default.fileExists(atPath: completedTake.outputFileURLPath))

        // Verify separate Full-Frame uncropped MOV was exported alongside cropped MOV!
        let fullFramePath = try XCTUnwrap(completedTake.fullFrameFileURLPath)
        XCTAssertTrue(fullFramePath.hasSuffix("StudioMasterTake_FullFrame.mov"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fullFramePath))

        // Verify 48 kHz / 24-bit WAV stems (Audio Source + Metronome) were saved!
        XCTAssertGreaterThanOrEqual(completedTake.stemFilePaths.count, 2)
        XCTAssertTrue(completedTake.stemFilePaths.contains(where: \.isMetronome))
        for stem in completedTake.stemFilePaths {
            let header = try StemFileWriter.inspectWAVHeader(at: URL(fileURLWithPath: stem.filePath))
            XCTAssertEqual(header.sampleRate, 48_000)
            XCTAssertEqual(header.bitsPerSample, 24)
        }

        // Verify Move-to-Trash requires confirmation before removing
        controller.requestMoveTakeToTrash(completedTake)
        XCTAssertEqual(controller.takePendingTrashConfirmation?.id, completedTake.id)
        controller.dismissMoveTakeToTrash()
        XCTAssertTrue(FileManager.default.fileExists(atPath: completedTake.outputFileURLPath))

        controller.requestMoveTakeToTrash(completedTake)
        controller.confirmMoveTakeToTrash()
        XCTAssertNil(controller.latestTake)
        XCTAssertTrue(controller.recentTakes.isEmpty)
    }

    // MARK: - 2. End-to-End Paired iPhone <-> Mac Handshake, LANVid/JPEG Telemetry (with UDP Chaos Proxy), Remote Take Assembly, Gallery Audio Transfer & Incomplete Journal

    func testPairedIPhoneHandshakeLANVidAndJPEGFallbackRemoteTakesAndIncompleteJournal() async throws {
        let controller = makeController()
        defer { controller.shutdown() }

        let iosDir = tempDir.appendingPathComponent("SimulatedIPhone", isDirectory: true)
        try FileManager.default.createDirectory(at: iosDir, withIntermediateDirectories: true)
        let iosNode = StudioPeerNode(
            deviceID: "iphone-sim-99",
            displayName: "Studio iPhone 16 Pro",
            trustStore: PairingTrustStore(directoryURL: iosDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Inbox", isDirectory: true)
        )
        defer { iosNode.stopAll() }

        let pin = iosNode.generateFreshServerPIN()
        let port = try await iosNode.startListening()

        let discoveredPeer = DiscoveredStudioPeer(
            metadata: BonjourPeerTXTMetadata(deviceID: iosNode.deviceID, displayName: iosNode.displayName),
            serviceName: iosNode.displayName,
            routes: [
                DiscoveredPeerRoute(
                    endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!),
                    interfaceCategory: .wifi
                )
            ]
        )

        // 1. Untrusted iPhone opens 6-digit PIN pairing sheet on Mac
        await controller.connectToDiscoveredPeer(discoveredPeer)
        XCTAssertTrue(controller.isShowingPINPairingSheet)
        XCTAssertEqual(controller.pendingPairingPeer?.id, iosNode.deviceID)

        // Wrong PIN rejected cleanly
        controller.pinInputText = (pin == "111111") ? "222222" : "111111"
        await controller.submitPairingPIN()
        XCTAssertTrue(controller.isShowingPINPairingSheet)
        XCTAssertNotNil(controller.pairingErrorMessage)

        // Capture `.negotiateLANVidSession` sent automatically by Mac upon pairing!
        let lanvidNegotiatedExp = expectation(description: "Mac negotiated paired LANVid UDP port with iPhone")
        lanvidNegotiatedExp.assertForOverFulfill = false
        final class NegotiationBox: @unchecked Sendable { var macPort: UInt16 = 0 }
        let negBox = NegotiationBox()

        iosNode.onControlMessageReceived = { env in
            if case .negotiateLANVidSession(let neg) = env, neg.receiverUDPPort > 0 {
                negBox.macPort = neg.receiverUDPPort
                lanvidNegotiatedExp.fulfill()
            }
        }

        // Valid 6-digit PIN connects & negotiates paired LANVid!
        controller.pinInputText = pin
        await controller.submitPairingPIN()
        XCTAssertFalse(controller.isShowingPINPairingSheet)
        XCTAssertTrue(controller.isRemoteIPhoneSelected)
        await fulfillment(of: [lanvidNegotiatedExp], timeout: 4.0)
        XCTAssertGreaterThan(negBox.macPort, 0)
        XCTAssertNotNil(controller.lanvidReceiver)
        XCTAssertNotNil(controller.previewDecoder)

        // 2. Warmup JPEG Fallback Packet -> Measured JPEG Bitrate > 0!
        let jpegCodec = JPEGPreviewCodec()
        let warmupPB = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 1)
        let jpegPkt = try XCTUnwrap(jpegCodec.encodePacket(from: warmupPB, captureTimestampSeconds: ClockSyncEngine.monotonicSeconds()))
        controller.handleInboundControlEnvelope(.jpegFallbackFrame(jpegPkt))

        XCTAssertEqual(controller.previewTelemetry.transportMode, .jpegFallback)
        if case .measuredJpegBitsPerSecond(let bps) = controller.previewTelemetry.networkBitrate {
            XCTAssertGreaterThan(bps, 1_000.0, "JPEG fallback must report positive byte-measured bitrate")
        } else {
            XCTFail("Expected byte-measured JPEG bitrate during warmup")
        }

        // 3. Clean LANVid Stream through LANVidUDPChaosProxy -> Switches to `.lanvidPrivate` & rejects warmup JPEGs while LANVid flows!
        let macReceiver = try XCTUnwrap(controller.lanvidReceiver)
        let chaosProxy = try LANVidUDPChaosProxy(
            targetReceiverPort: negBox.macPort,
            profile: LANVidChaosProfile(burstLossPercent: 3.0, randomLossPercent: 0.5, jitterMilliseconds: 4.0)
        )
        let iosSender = LANVidSenderEngine()
        defer {
            iosSender.stop()
            chaosProxy.stop()
        }
        try iosSender.start(
            destinationHost: "127.0.0.1",
            destinationPort: chaosProxy.proxyPort,
            preset: .p720Smooth,
            codec: .h264,
            fecGroupSize: 6,
            adaptiveQuality: true
        )
        for i in 0..<12 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: i + 2)
            try iosSender.pushPixelBufferSync(pb, timestampUs: UInt32(i * 16_667))
            if macReceiver.jpegCoordinator.receivedLANVidFrameCount >= 1 && controller.currentFullFrameCGImage != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        for _ in 0..<40 {
            if macReceiver.jpegCoordinator.receivedLANVidFrameCount >= 1 && controller.currentFullFrameCGImage != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertGreaterThanOrEqual(macReceiver.jpegCoordinator.receivedLANVidFrameCount, 1)
        XCTAssertGreaterThan(chaosProxy.packetsForwardedToReceiver, 0)

        controller.selectPreviewPreset(.p1080Detailed)
        let lanvidTel = macReceiver.currentTelemetry(requestedPreset: .p1080Detailed)
        XCTAssertEqual(lanvidTel.transportMode, .lanvidPrivate)

        // Verify JPEG fallback packets are rejected while LANVid stream is healthy (< 1.5s since last LANVid frame)!
        let rejectedBefore = macReceiver.jpegCoordinator.rejectedJPEGFrameCount
        controller.handleInboundControlEnvelope(.jpegFallbackFrame(jpegPkt))
        XCTAssertGreaterThan(macReceiver.jpegCoordinator.rejectedJPEGFrameCount, rejectedBefore)
        XCTAssertEqual(controller.previewTelemetry.transportMode, .lanvidPrivate)

        // 4. Connected iPhone saving to Mac Folder: transfer original video -> automatic MOV assembly & Latest Take Card!
        controller.setSaveDestination(.macFolder)
        controller.setCustomFileNamePrefix("RemoteIPhoneScene")
        _ = await controller.startRecording()

        let remoteRawURL = iosDir.appendingPathComponent("iphone_orig.mov")
        let rec = LocalTakeVideoRecorder()
        try rec.startRecording(to: remoteRawURL, parameters: CaptureParameters(resolution: .r720p, fps: 30, codec: .h264, targetBitrateMbps: 8))
        for f in 0..<15 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            try rec.appendFrame(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        _ = try await rec.stopRecording()

        _ = await controller.stopRecording()
        _ = try await iosNode.sendFileWithResumablePipeline(
            fileURL: remoteRawURL,
            takeName: "RemoteIPhoneScene",
            purpose: .originalTakeVideoToMac
        )

        // Allow async Mac TakeAssembler task to finalize
        for _ in 0..<40 {
            if controller.latestTake?.displayName == "RemoteIPhoneScene.mov" { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(controller.latestTake?.displayName, "RemoteIPhoneScene.mov")
        XCTAssertGreaterThan(controller.latestTake?.measuredVideoAverageBitrateMbps ?? 0, 0.05)

        // 5. Connected iPhone saving to iPhone Photos with Mac Mixer -> Mac sends `.macMixedStereoAudioToIPhone` to iPhone!
        let galleryAudioReceivedExp = expectation(description: "iPhone received mixed stereo WAV from Mac")
        iosNode.onCompletedFileReceived = { offer, url, _ in
            if offer.purpose == .macMixedStereoAudioToIPhone, FileManager.default.fileExists(atPath: url.path) {
                galleryAudioReceivedExp.fulfill()
            }
        }

        controller.setSaveDestination(.iPhonePhotos)
        _ = await controller.startRecording()
        let devID = controller.mixerState.sources.first?.deviceID ?? "mac.mic"
        _ = controller.mixerEngine.processRealTimeQuantum(
            frameCount: 24_000,
            deviceBlocks: [devID: MultiChannelDeviceAudioBlock(deviceID: devID, nonInterleavedChannels: [[Float](repeating: 0.3, count: 24_000)])]
        )
        _ = await controller.stopRecording()
        await fulfillment(of: [galleryAudioReceivedExp], timeout: 5.0)

        // 6. Incomplete Takes Journal: Defer, Retry & Confirmation-Gated Delete
        let partialFile = tempDir.appendingPathComponent("partial_take.part")
        try Data(repeating: 0xAB, count: 1024).write(to: partialFile)
        let incID = UUID()
        controller.incompleteJournal.upsert(
            IncompleteTakeEntry(
                id: incID,
                takeName: "DroppedWiFiTake",
                sourceDeviceID: iosNode.deviceID,
                localPartialVideoPath: partialFile.path,
                expectedBytes: 4096,
                transferredBytes: 1024,
                status: .interrupted
            )
        )
        controller.refreshIncompleteTakes()
        XCTAssertEqual(controller.incompleteTakes.count, 1)

        controller.deferIncompleteTake(id: incID)
        XCTAssertEqual(controller.incompleteTakes.first?.status, .deferred)

        await controller.retryIncompleteTake(id: incID)
        XCTAssertEqual(controller.incompleteJournal.entry(forID: incID)?.status, .retrying)

        let entryToDelete = try XCTUnwrap(controller.incompleteTakes.first)
        controller.requestDeleteIncompleteTake(entryToDelete)
        XCTAssertEqual(controller.incompleteTakePendingDeleteConfirmation?.id, incID)
        controller.dismissDeleteIncompleteTake()
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialFile.path))

        controller.requestDeleteIncompleteTake(entryToDelete)
        controller.confirmDeleteIncompleteTake()
        XCTAssertTrue(controller.incompleteTakes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialFile.path))

        // 7. Imported Photos Video from iPhone opens directly in Built-in Mac NLE Editor!
        _ = try await iosNode.sendFileWithResumablePipeline(
            fileURL: remoteRawURL,
            takeName: "PhotosClip",
            purpose: .importedPhotosVideoForMacEditor
        )
        for _ in 0..<40 {
            if controller.activeNLEViewModel != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(controller.activeNLEViewModel, "Imported video from iPhone Photos must open directly in Mac NLE Editor")
        controller.closeNLEEditor()
    }

    // MARK: - 3. Built-In Mac NLE ViewModel End-to-End: Multi-Stem Tracks, Trim, Cut Middle, Undo Cut, Preview Original Toggle, AudioUnit Chain & MOV Export

    func testNLEEditorViewModelMultiStemTrimCutMiddleUndoAudioUnitParameterTweakAndMOVExport() async throws {
        let controller = makeController()
        defer { controller.shutdown() }

        // 1. Create a 3.0s (90 frames @ 30fps) source video + 2 saved 48kHz/24-bit WAV stems
        let srcVideoURL = tempDir.appendingPathComponent("nle_edit_src.mov")
        let rec = LocalTakeVideoRecorder()
        try rec.startRecording(
            to: srcVideoURL,
            parameters: CaptureParameters(resolution: .r720p, fps: 30, codec: .h264, targetBitrateMbps: 10)
        )
        for f in 0..<90 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            try rec.appendFrame(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        _ = try await rec.stopRecording()

        let sr = 48_000
        let sampleCount = sr * 3
        var stem1Samples = [Float](repeating: 0.0, count: sampleCount)
        var stem2Samples = [Float](repeating: 0.0, count: sampleCount)
        for n in 0..<sampleCount {
            let t = Double(n) / Double(sr)
            // Stem 1: 220 Hz + 6800 Hz dual tone (to verify real Apple AULowPass filtering!)
            stem1Samples[n] = Float(0.35 * sin(2.0 * .pi * 220.0 * t) + 0.35 * sin(2.0 * .pi * 6800.0 * t))
            // Stem 2: 440 Hz tone (will be muted in NLE to verify independent track Mute!)
            stem2Samples[n] = Float(0.40 * sin(2.0 * .pi * 440.0 * t))
        }
        let stem1URL = tempDir.appendingPathComponent("stem1_voice.wav")
        let stem2URL = tempDir.appendingPathComponent("stem2_room.wav")
        try StemFileWriter.writeWAVFile(channels: [stem1Samples], sampleRate: sr, bitDepth: 24, to: stem1URL)
        try StemFileWriter.writeWAVFile(channels: [stem2Samples], sampleRate: sr, bitDepth: 24, to: stem2URL)

        let take = CompletedTakeRecord(
            displayName: "nle_edit_src.mov",
            outputFileURLPath: srcVideoURL.path,
            stemFilePaths: [
                TakeStemDescriptor(sourceName: "Host Mic", filePath: stem1URL.path),
                TakeStemDescriptor(sourceName: "Room Mic", filePath: stem2URL.path)
            ],
            resolutionWidth: 1280,
            resolutionHeight: 720,
            fps: 30,
            videoCodec: .h264,
            audioFormat: .pcm24,
            sampleRate: .hz48000,
            durationSeconds: 3.0,
            measuredVideoAverageBitrateMbps: 8.5
        )

        // 2. Open take in Built-in NLE Editor -> verify 2 independent stem audio lanes!
        await controller.openTakeInEditor(take)
        let vm = try XCTUnwrap(controller.activeNLEViewModel)
        XCTAssertEqual(vm.project.audioTracks.count, 2, "Must initialize 2 independent stem audio tracks")

        // 3. Exercise In/Out, Trim Start, Trim End, Cut Middle (Ripple Splice), Undo Cut & Preview Original Toggle
        vm.seek(toSeconds: 0.40)
        vm.setInPointAtPlayhead()
        let didTrimStart = await vm.trimStart() // [0.40 .. 3.00] -> 2.60s
        XCTAssertTrue(didTrimStart)
        XCTAssertEqual(vm.project.totalEditedDurationSeconds, 2.60, accuracy: 1e-4)

        vm.setOutPoint(2.20)
        let didTrimEnd = await vm.trimEnd() // [0.40 .. 2.60] -> 2.20s
        XCTAssertTrue(didTrimEnd)
        XCTAssertEqual(vm.project.totalEditedDurationSeconds, 2.20, accuracy: 1e-4)

        vm.setInPoint(0.60)
        vm.setOutPoint(1.20)
        XCTAssertTrue(vm.canCutMiddle)
        let didCut1 = await vm.cutMiddle() // Removes 0.60s middle -> 1.60s!
        XCTAssertTrue(didCut1)
        XCTAssertEqual(vm.project.totalEditedDurationSeconds, 1.60, accuracy: 1e-4)
        XCTAssertEqual(vm.project.keptSegments.count, 2)

        // Undo Cut restores 2.20s, then re-apply Cut Middle back to 1.60s!
        XCTAssertTrue(vm.project.canUndoCut)
        let didUndo = await vm.undoCut()
        XCTAssertTrue(didUndo)
        XCTAssertEqual(vm.project.totalEditedDurationSeconds, 2.20, accuracy: 1e-4)

        let didCut2 = await vm.cutMiddle(from: 0.60, to: 1.20)
        XCTAssertTrue(didCut2)
        XCTAssertEqual(vm.project.totalEditedDurationSeconds, 1.60, accuracy: 1e-4)

        // Verify A/B Original Source preview toggle vs Edited timeline
        vm.isPreviewingOriginalSource = true
        XCTAssertEqual(vm.activeTimelineDurationSeconds, 3.00, accuracy: 0.05)
        vm.isPreviewingOriginalSource = false
        XCTAssertEqual(vm.activeTimelineDurationSeconds, 1.60, accuracy: 1e-4)

        // 4. Per-Track Mute/Pan/Volume + Installed Apple AudioUnit (`AULowPass`) Parameter Configuration & Removal
        let track1ID = vm.project.audioTracks[0].id
        let track2ID = vm.project.audioTracks[1].id
        vm.toggleTrackMute(trackID: track2ID) // Mute Room Mic (440 Hz)
        XCTAssertTrue(vm.project.audioTracks[1].isMuted)
        vm.setTrackVolume(trackID: track1ID, volume: 1.0)
        vm.setTrackPan(trackID: track1ID, pan: -0.25)
        vm.resetTrackPanToCenter(trackID: track1ID)
        XCTAssertEqual(vm.project.audioTracks[0].pan, 0.0, accuracy: 1e-6)

        XCTAssertFalse(vm.installedAudioUnits.isEmpty)
        let lowPassUnit = try XCTUnwrap(
            vm.installedAudioUnits.first(where: { $0.name.localizedCaseInsensitiveContains("LowPass") })
                ?? vm.installedAudioUnits.first
        )

        // Add & remove temporary effect first to verify remove lifecycle
        let addedTempFX = await vm.addAudioUnitEffect(toTrackID: track1ID, unitInfo: lowPassUnit)
        let tempFXID = try XCTUnwrap(addedTempFX)
        await vm.removeAudioUnitEffect(fromTrackID: track1ID, effectID: tempFXID)
        XCTAssertTrue(vm.project.audioTracks[0].effectChain.isEmpty)

        // Add `AULowPass`, open parameter editor, tweak Cutoff Frequency -> 420 Hz, close parameter editor
        let addedRealFX = await vm.addAudioUnitEffect(toTrackID: track1ID, unitInfo: lowPassUnit)
        let fxID = try XCTUnwrap(addedRealFX)
        await vm.openEffectParametersEditor(trackID: track1ID, effectID: fxID)
        let editorSession = try XCTUnwrap(vm.activeEffectEditor)
        XCTAssertFalse(editorSession.parameters.isEmpty)

        if let cutoffParam = editorSession.parameters.first(where: {
            $0.displayName.localizedCaseInsensitiveContains("cutoff") || $0.address == 0
        }) {
            vm.updateEffectParameter(trackID: track1ID, effectID: fxID, address: cutoffParam.address, value: 420.0)
            XCTAssertEqual(vm.project.audioTracks[0].effectChain[0].parameterValues[cutoffParam.address] ?? 0, 420.0, accuracy: 1.0)
        }
        vm.closeEffectParametersEditor()
        XCTAssertNil(vm.activeEffectEditor)

        // 5. Export Edited MOV via `StudioNLEViewModel.exportEditedMOV`!
        vm.exportVideoCodec = .h264
        vm.exportBitrateMbps = 12
        vm.exportAudioFormat = .pcm24
        vm.exportSampleRate = .hz48000

        let exportedURL = tempDir.appendingPathComponent("ExportedEditedMaster.mov")
        let exportedRecord = try await vm.exportEditedMOV(to: exportedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))
        XCTAssertEqual(exportedRecord.durationSeconds, 1.60, accuracy: 0.10, "Exported MOV must match 1.60s ripple-spliced duration")
        XCTAssertEqual(controller.latestTake?.id, exportedRecord.id, "Exported MOV should register as latest take")

        // Verify muted 440 Hz stem2 AND 6800 Hz high tone on stem1 are attenuated while 220 Hz tone passes!
        let exportedAudio = try await TakeAssembler.decodeAudioFileToStereoFloat(at: exportedURL, targetSampleRate: .hz48000)
        let checkSlice = Array(exportedAudio.left[8_000..<min(56_000, exportedAudio.left.count)])
        let power220 = Self.goertzelPower(checkSlice, freqHz: 220.0, sampleRate: 48_000.0)
        let power440 = Self.goertzelPower(checkSlice, freqHz: 440.0, sampleRate: 48_000.0)
        let power6800 = Self.goertzelPower(checkSlice, freqHz: 6800.0, sampleRate: 48_000.0)

        XCTAssertGreaterThan(power220, 0.005, "220 Hz tone on unmuted Track 1 must pass through AULowPass")
        XCTAssertLessThan(power440, power220 * 0.01, "Muted Track 2 (440 Hz) must be silent in exported MOV")
        XCTAssertLessThan(power6800, power220 * 0.05, "6800 Hz tone must be strongly attenuated by 420 Hz AULowPass")
    }

    // MARK: - 4. Control Sync for Match Recording Quality, Latency Mode, Auto-Rotate, Mixer Sync, No Auto-Step-Down & Multi-Endpoint Fallback

    func testPairedControlSyncMatchRecordingLatencyAutoRotateMixerRefreshAndMultiEndpointFallback() async throws {
        let controller = makeController()
        defer { controller.shutdown() }

        let iosDir = tempDir.appendingPathComponent("SyncIPhone", isDirectory: true)
        try FileManager.default.createDirectory(at: iosDir, withIntermediateDirectories: true)
        let iosNode = StudioPeerNode(
            deviceID: "iphone-sync-01",
            displayName: "Sync iPhone",
            trustStore: PairingTrustStore(directoryURL: iosDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Inbox", isDirectory: true)
        )
        defer { iosNode.stopAll() }

        let pin = iosNode.generateFreshServerPIN()
        let livePort = try await iosNode.startListening()

        // Obtain an unused closed port for testing stale route fallback -> Wi-Fi IP route
        final class ClosedPortState: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            func tryClaim() -> Bool {
                lock.withLock {
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
            }
        }
        let closedPortState = ClosedPortState()
        let tmpListener = try NWListener(using: NetworkRoutePolicy.makeTCPParameters())
        tmpListener.newConnectionHandler = { conn in conn.cancel() }
        let closedPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            tmpListener.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    guard closedPortState.tryClaim() else { return }
                    let p = tmpListener.port?.rawValue ?? 59_999
                    tmpListener.cancel()
                    cont.resume(returning: p)
                case .failed(let err):
                    guard closedPortState.tryClaim() else { return }
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            tmpListener.start(queue: .global())
        }

        final class CapturedEnvelopesBox: @unchecked Sendable {
            private let lock = NSLock()
            var envelopes: [ControlEnvelope] = []
            func append(_ env: ControlEnvelope) { lock.withLock { envelopes.append(env) } }
            func snapshot() -> [ControlEnvelope] { lock.withLock { envelopes } }
        }
        let receivedBox = CapturedEnvelopesBox()
        iosNode.onControlMessageReceived = { env in
            receivedBox.append(env)
        }

        let singleRoutePeer = DiscoveredStudioPeer(
            metadata: BonjourPeerTXTMetadata(deviceID: iosNode.deviceID, displayName: iosNode.displayName),
            serviceName: iosNode.displayName,
            routes: [
                DiscoveredPeerRoute(
                    endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: livePort)!),
                    interfaceCategory: .wifi
                )
            ]
        )

        // Pair once with 6-digit PIN
        await controller.connectToDiscoveredPeer(singleRoutePeer)
        controller.pinInputText = pin
        await controller.submitPairingPIN()
        XCTAssertEqual(
            controller.peerConnectionStatus,
            .connected(peerDeviceID: iosNode.deviceID, peerDisplayName: iosNode.displayName)
        )

        let rx = try XCTUnwrap(controller.lanvidReceiver)
        XCTAssertFalse(rx.autoAdaptiveQualityEnabled, "Receiver auto-quality step-down must be disabled")

        // Verify initial negotiation carries recording quality cap + latency config
        let negDeadline = Date().addingTimeInterval(3.0)
        var initialNeg: LANVidSessionNegotiation?
        while Date() < negDeadline {
            if let neg = receivedBox.snapshot().compactMap({ env -> LANVidSessionNegotiation? in
                if case .negotiateLANVidSession(let n) = env { return n }
                return nil
            }).last {
                initialNeg = neg
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let negotiated = try XCTUnwrap(initialNeg)
        XCTAssertFalse(negotiated.previewMatchesRecordingQuality)
        XCTAssertEqual(negotiated.latencyConfig, PreviewLatencyConfig())

        // Trigger Match Recording Quality, Manual Latency (65 ms), Auto-Rotate, and Mixer add/refresh sync
        controller.setAutoRotateOrientation(true)
        controller.setPreviewMatchesRecordingQuality(true)
        controller.setPreviewLatencyMode(.manual)
        controller.setPreviewManualLatencyMs(65)
        _ = controller.addAudioSource(deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id)
        controller.refreshDevices()

        let syncDeadline = Date().addingTimeInterval(3.0)
        var sawMatchRec = false
        var sawLatency65 = false
        var sawAutoRotate = false
        var sawMixerUpdate = false
        while Date() < syncDeadline {
            let envs = receivedBox.snapshot()
            sawMatchRec = envs.contains { if case .updatePreviewMatchRecording(true) = $0 { return true }; return false }
            sawLatency65 = envs.contains {
                if case .updatePreviewLatencyConfig(let cfg) = $0 {
                    return cfg.mode == .manual && cfg.manualMilliseconds == 65
                }
                return false
            }
            sawAutoRotate = envs.contains {
                if case .updateCaptureParameters(let p) = $0 { return p.autoRotateOrientation }
                return false
            }
            sawMixerUpdate = envs.contains {
                if case .updateMixerState(let st) = $0 {
                    return st.sources.contains(where: { $0.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id })
                }
                return false
            }
            if sawMatchRec && sawLatency65 && sawAutoRotate && sawMixerUpdate { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(sawMatchRec, "Mac must sync updatePreviewMatchRecording(true)")
        XCTAssertTrue(sawLatency65, "Mac must sync updatePreviewLatencyConfig(manual, 65 ms)")
        XCTAssertTrue(sawAutoRotate, "Mac must sync updateCaptureParameters(autoRotateOrientation: true)")
        XCTAssertTrue(sawMixerUpdate, "Mac must sync updated MixerState when adding source / refreshing devices")

        let countBeforeRemoteRefresh = receivedBox.snapshot().count
        controller.handleInboundControlEnvelope(.requestRefreshAudioDevices)
        let remoteRefreshDeadline = Date().addingTimeInterval(3.0)
        var sawRemoteRefreshMixerPush = false
        while Date() < remoteRefreshDeadline {
            let tail = receivedBox.snapshot().dropFirst(countBeforeRemoteRefresh)
            sawRemoteRefreshMixerPush = tail.contains {
                if case .updateMixerState(let st) = $0 {
                    return !st.availableInputDevices.contains(where: { $0.name.lowercased().contains("continuity") })
                }
                return false
            }
            if sawRemoteRefreshMixerPush { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(sawRemoteRefreshMixerPush, "Mac must refresh hardware devices (excluding Continuity) and push MixerState upon .requestRefreshAudioDevices")

        // Disconnect and verify multi-endpoint fallback: dead wired route[0] falls back seamlessly to live Wi-Fi route[1] without clearing trust or prompting PIN!
        controller.disconnectPeer()
        XCTAssertEqual(controller.peerConnectionStatus, .disconnected)
        XCTAssertTrue(controller.trustStore.isTrusted(deviceID: iosNode.deviceID))

        let multiRoutePeer = DiscoveredStudioPeer(
            metadata: BonjourPeerTXTMetadata(deviceID: iosNode.deviceID, displayName: iosNode.displayName),
            serviceName: iosNode.displayName,
            routes: [
                DiscoveredPeerRoute(
                    endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: closedPort)!),
                    interfaceCategory: .wiredEthernetOrBridge
                ),
                DiscoveredPeerRoute(
                    endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: livePort)!),
                    interfaceCategory: .wifi
                )
            ]
        )
        await controller.connectToDiscoveredPeer(multiRoutePeer)
        XCTAssertFalse(controller.isShowingPINPairingSheet, "Multi-endpoint fallback to live Wi-Fi route must NOT ask for PIN")
        XCTAssertTrue(controller.trustStore.isTrusted(deviceID: iosNode.deviceID))
        XCTAssertEqual(
            controller.peerConnectionStatus,
            .connected(peerDeviceID: iosNode.deviceID, peerDisplayName: iosNode.displayName)
        )
    }

    private static func goertzelPower(_ samples: [Float], freqHz: Double, sampleRate: Double) -> Double {
        let n = samples.count
        guard n > 16 else { return 0.0 }
        let omega = 2.0 * .pi * freqHz / sampleRate
        let coeff = 2.0 * cos(omega)
        var s0 = 0.0, s1 = 0.0, s2 = 0.0
        for x in samples {
            s0 = Double(x) + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return max(0.0, power / Double(n * n))
    }
}

import XCTest
import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
@testable import StudioCore
@testable import StudioLANVid
@testable import StudioMedia
@testable import StudioMacUI
@testable import StudioIOSUI

@MainActor
final class StudioEndToEndMacIOSIntegrationTests: XCTestCase {

    private var tempDir: URL!
    private var macSuiteName: String!
    private var iosSuiteName: String!
    private var macDefaults: UserDefaults!
    private var iosDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let runID = UUID().uuidString.lowercased()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioLiveE2E_\(runID)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        macSuiteName = "com.pashamac.iphonestudio.e2e.mac.\(runID)"
        iosSuiteName = "com.pashamac.iphonestudio.e2e.ios.\(runID)"
        macDefaults = UserDefaults(suiteName: macSuiteName)!
        iosDefaults = UserDefaults(suiteName: iosSuiteName)!

        // Assign unique per-test device IDs so concurrent or background Bonjour services never collide
        macDefaults.set("mac-e2e-\(runID)", forKey: MacStudioController.macDeviceIDDefaultsKey)
        iosDefaults.set("ios-e2e-\(runID)", forKey: IOSCameraStudioController.deviceIDDefaultsKey)
        iosDefaults.set("Studio E2E iPhone", forKey: IOSCameraStudioController.displayNameDefaultsKey)
    }

    override func tearDownWithError() throws {
        if let macSuiteName {
            macDefaults?.removePersistentDomain(forName: macSuiteName)
        }
        if let iosSuiteName {
            iosDefaults?.removePersistentDomain(forName: iosSuiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func waitUntil(
        timeoutSeconds: Double = 10.0,
        pollMilliseconds: UInt64 = 30,
        description: String,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(nanoseconds: pollMilliseconds * 1_000_000)
        }
        XCTFail("Timed out after \(timeoutSeconds)s waiting for: \(description)")
    }

    // MARK: - Full-Stack Live Bonjour + Immediate PIN Sheet + Paired Zero-Copy LANVid + Sync + Takes (.macFolder & .iPhonePhotos) + Disconnect Suppression & Trusted Relaunch Auto-Reconnect

    func testFullStackLiveMacAndIOSControllersOverBonjourTCPAndPairedLANVid() async throws {
        let macStorageURL = tempDir.appendingPathComponent("MacStorage", isDirectory: true)
        let macSaveFolderURL = tempDir.appendingPathComponent("MacSavedTakes", isDirectory: true)
        let iosStorageURL = tempDir.appendingPathComponent("IOSStorage", isDirectory: true)
        let mockPhotosSavedDir = tempDir.appendingPathComponent("MockPhotosLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: mockPhotosSavedDir, withIntermediateDirectories: true)

        final class SavedPhotosTracker: @unchecked Sendable {
            private let lock = NSLock()
            var savedFileURLs: [URL] = []

            func record(_ url: URL) {
                lock.withLock {
                    savedFileURLs.append(url)
                }
            }

            var latestSavedURL: URL? {
                lock.withLock { savedFileURLs.last }
            }
        }
        let photosTracker = SavedPhotosTracker()

        let makePhotosService: () -> PhotosMediaService = {
            PhotosMediaService { finalizedMOVURL in
                let copyURL = mockPhotosSavedDir.appendingPathComponent(
                    "\(UUID().uuidString)_\(finalizedMOVURL.lastPathComponent)"
                )
                try FileManager.default.copyItem(at: finalizedMOVURL, to: copyURL)
                photosTracker.record(copyURL)
                return "mock-photos-asset-001"
            }
        }

        let healthyDiskMonitor = DiskSpaceMonitor(
            warningThresholdBytes: 2_000_000_000,
            criticalStopThresholdBytes: 500_000_000,
            capacityQuery: { _ in 80_000_000_000 }
        )

        var macControllerOpt: MacStudioController? = MacStudioController(
            userDefaults: macDefaults,
            storageDirectoryURL: macStorageURL,
            defaultSaveFolderURL: macSaveFolderURL,
            enableHardwareCapture: false,
            enableNetworkServices: true,
            diskSpaceMonitor: healthyDiskMonitor
        )
        var iosControllerOpt: IOSCameraStudioController? = IOSCameraStudioController(
            userDefaults: iosDefaults,
            storageDirectoryURL: iosStorageURL,
            diskSpaceMonitor: healthyDiskMonitor,
            photosService: makePhotosService(),
            bonjourPort: 0,
            autoStartNetworkServices: true,
            autoStartHardwareCapture: false
        )
        defer {
            macControllerOpt?.shutdown()
            iosControllerOpt?.shutdown()
        }

        let macController = try XCTUnwrap(macControllerOpt)
        let iosController = try XCTUnwrap(iosControllerOpt)

        // Independent language persistence check (Mac = UK, iPhone = EN)
        macController.setLanguage(.uk)
        iosController.selectLanguage(.en)

        // Pre-configure authoritative Mac Mixer & Metronome BEFORE connecting so we verify `.stateSnapshot` never clobbers them!
        let iphoneMicStrip = macController.addAudioSource(deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id)
        macController.setSourceVolume(sourceID: iphoneMicStrip.id, volume: 0.85)
        macController.setSourceKeepSpeech(sourceID: iphoneMicStrip.id, enabled: true)

        macController.metronomeBPMDraftText = "144"
        XCTAssertTrue(macController.commitMetronomeBPMOnEnter())
        macController.setMetronomeBeatsPerBar(5)
        macController.setMetronomeSound(.hiHat)
        macController.setMetronomeRecordInMasterMix(true)
        let expectedMacSourceCountBeforeConnect = macController.mixerState.sources.count

        // -----------------------------------------------------------------------------------------
        // 1. Live Bonjour Discovery -> Immediate 6-Digit PIN Prompt on iPhone -> Pairing -> Paired LANVid Video
        // -----------------------------------------------------------------------------------------
        try await waitUntil(timeoutSeconds: 10.0, description: "Mac discovers iPhone over live Bonjour (_iphonestudio._tcp)") {
            macController.discoveredIPhonePeers.contains(where: { $0.id == iosController.deviceID })
        }
        let discoveredPeer = try XCTUnwrap(
            macController.discoveredIPhonePeers.first(where: { $0.id == iosController.deviceID })
        )
        XCTAssertEqual(discoveredPeer.displayName, "Studio E2E iPhone")

        await macController.connectToDiscoveredPeer(discoveredPeer)

        // Defect 2 verification: Selecting untrusted iPhone on Mac MUST immediately trigger PIN modal on iPhone BEFORE user types PIN!
        try await waitUntil(timeoutSeconds: 5.0, description: "iPhone immediately displays 6-digit PIN modal") {
            iosController.pendingPairingRequest != nil && iosController.isPairingModalPresented
        }
        XCTAssertTrue(macController.isShowingPINPairingSheet, "Mac PIN pairing sheet must be open")
        let generatedPIN = try XCTUnwrap(iosController.pendingPairingRequest?.pinCode)
        XCTAssertEqual(generatedPIN.count, 6)
        XCTAssertTrue(generatedPIN.allSatisfy(\.isNumber))

        // Complete 6-digit PIN pairing from Mac
        macController.pinInputText = generatedPIN
        await macController.submitPairingPIN()

        XCTAssertFalse(macController.isShowingPINPairingSheet)
        XCTAssertEqual(
            macController.peerConnectionStatus,
            .connected(peerDeviceID: iosController.deviceID, peerDisplayName: "Studio E2E iPhone")
        )
        try await waitUntil(timeoutSeconds: 5.0, description: "iPhone connection status == .connected & Paired LANVid negotiated") {
            iosController.isConnected && iosController.pairedLANVidActive && iosController.pairedLANVidUDPPort > 0
        }

        // Feed synthetic Rec.709 frames on iPhone -> LANVid LVSP v1 UDP stream -> Zero-Copy LANVidReceiverEngine decode on Mac!
        for frameIndex in 0..<30 {
            let pb = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
            let pts = CMTime(value: Int64(frameIndex), timescale: 60)
            await iosController.ingestCaptureFrameForPipeline(pb, presentationTime: pts)
            if macController.currentFullFrameCGImage != nil,
               macController.previewTelemetry.transportMode == .lanvidPrivate {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        try await waitUntil(timeoutSeconds: 6.0, description: "Mac decodes live LANVid video frame & updates LANVid telemetry") {
            macController.currentFullFrameCGImage != nil
                && macController.previewTelemetry.transportMode == .lanvidPrivate
        }
        XCTAssertGreaterThanOrEqual(
            macController.previewDecoder?.decodedLANVidFrameCount ?? 0,
            1,
            "Mac LANVidPreviewVideoDecoder must decode live LVSP v1 frames"
        )
        XCTAssertEqual(macController.currentLanguage, .uk, "Mac language must remain Ukrainian")
        XCTAssertEqual(iosController.selectedLanguage, .en, "iPhone language must remain English")

        // -----------------------------------------------------------------------------------------
        // 2. Authoritative Mac Mixer/Metronome Preservation + Live iPhone Rename + Bidirectional Sync
        // -----------------------------------------------------------------------------------------
        XCTAssertEqual(
            macController.metronomeConfig.activeBPM,
            144,
            "Mac's 144 BPM metronome must NOT be overwritten by iPhone's initial .stateSnapshot"
        )
        XCTAssertEqual(macController.metronomeConfig.beatsPerBar, 5)
        XCTAssertEqual(macController.metronomeConfig.sound, .hiHat)
        XCTAssertEqual(macController.mixerState.sources.count, expectedMacSourceCountBeforeConnect)

        try await waitUntil(timeoutSeconds: 5.0, description: "Mac pushes authoritative Mixer & 144 BPM Metronome to iPhone") {
            iosController.metronomeConfig.activeBPM == 144
                && iosController.metronomeConfig.beatsPerBar == 5
                && iosController.metronomeConfig.sound == .hiHat
                && iosController.mixerState.sources.count == expectedMacSourceCountBeforeConnect
        }

        // Live iPhone rename while connected -> immediately updates Mac connection status & active source descriptor!
        iosController.updateDisplayName("A-Cam Cinema 16 Pro")
        try await waitUntil(timeoutSeconds: 5.0, description: "Live iPhone rename propagates to Mac") {
            macController.peerConnectionStatus == .connected(
                peerDeviceID: iosController.deviceID,
                peerDisplayName: "A-Cam Cinema 16 Pro"
            ) && macController.activeSourceDescriptor?.displayName == "A-Cam Cinema 16 Pro"
        }

        // Bidirectional Camera Parameter Sync (Mac -> iPhone, then iPhone -> Mac)
        macController.setPhysicalLens("back.tele.3x")
        macController.setCaptureResolution(.r1080p)
        macController.setCaptureFPS(30)
        macController.setCaptureCodec(.h264)
        try await waitUntil(timeoutSeconds: 5.0, description: "Mac camera parameter change syncs to iPhone") {
            iosController.captureParameters.lensID == "back.tele.3x"
                && iosController.captureParameters.resolution == .r1080p
                && iosController.captureParameters.codec == .h264
        }

        iosController.selectLens(PhysicalLens.defaultIPhoneWide.id)
        iosController.selectResolution(.r720p)
        iosController.selectFPS(30)
        iosController.selectCodec(.h264)
        iosController.selectTargetBitrateMbps(10)
        try await waitUntil(timeoutSeconds: 5.0, description: "iPhone camera parameter change syncs to Mac") {
            macController.captureParameters.lensID == PhysicalLens.defaultIPhoneWide.id
                && macController.captureParameters.resolution == .r720p
                && macController.captureParameters.fps == 30
                && macController.captureParameters.codec == .h264
                && macController.captureParameters.targetBitrateMbps == 10
        }

        // Remote Mixer Control from iPhone -> Mac
        iosController.setRemoteMixerMasterVolume(0.88)
        iosController.setRemoteMixerSourceDelayMs(sourceID: iphoneMicStrip.id, delayMs: 35)
        try await waitUntil(timeoutSeconds: 5.0, description: "iPhone Remote Mixer edits apply to Mac Mixer engine") {
            abs(macController.mixerState.masterVolume - 0.88) < 0.001
                && macController.mixerState.sources.first(where: { $0.id == iphoneMicStrip.id })?.delayMilliseconds == 35
        }
        // Reset delay to 0 ms before recording
        macController.setSourceDelayMilliseconds(sourceID: iphoneMicStrip.id, delayMs: 0)

        // -----------------------------------------------------------------------------------------
        // 3A. End-to-End Connected Recording Mode 1: Save to `.macFolder` (with Lossless Backup Stem + Stems + Bitrate)
        // -----------------------------------------------------------------------------------------
        macController.setSaveDestination(.macFolder)
        macController.setCustomFileNamePrefix("LiveMacTake")
        macController.setSaveSeparateSourceStems(true)
        macController.setMasterSampleRate(.hz48000)
        macController.setMasterAudioFormat(.aac160k)
        try await waitUntil(timeoutSeconds: 5.0, description: "Save destination .macFolder syncs to iPhone") {
            iosController.saveOptions.destination == .macFolder
                && iosController.saveOptions.customFileNamePrefix == "LiveMacTake"
        }

        let startedMacTake = await macController.startRecording()
        XCTAssertTrue(startedMacTake)
        try await waitUntil(timeoutSeconds: 5.0, description: "iPhone localRecorder enters .recording") {
            iosController.cameraManager.localRecorder.state == .recording
        }

        // Feed 20 video frames (~0.67s @ 30fps) + synthetic 48kHz speech-like tone into iPhone Mic & Mac Mixer
        let sampleCount = 32_000
        let speechTone: [Float] = (0..<sampleCount).map { idx in
            let t = Double(idx) / 48_000.0
            return Float(0.35 * sin(2.0 * .pi * 220.0 * t))
        }
        iosController.micStreamer.ingestExternalPCMFrames(speechTone, sampleRate: 48_000.0)

        let macLocalDevID = macController.mixerState.sources.first?.deviceID ?? "mac.mic"
        let macDeviceAudio = MultiChannelDeviceAudioBlock(
            deviceID: macLocalDevID,
            nonInterleavedChannels: [speechTone]
        )
        _ = macController.mixerEngine.processRealTimeQuantum(
            frameCount: sampleCount,
            deviceBlocks: [macLocalDevID: macDeviceAudio]
        )

        for f in 0..<20 {
            let pb = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
            await iosController.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }

        _ = await macController.stopRecording()

        try await waitUntil(timeoutSeconds: 15.0, description: "Original iPhone MOV + 24-bit backup stem transfer & assemble on Mac") {
            macController.latestTake != nil
                && macController.lifecycleState == .idle
                && iosController.lifecycleState == .idle
        }

        let assembledMacTake = try XCTUnwrap(macController.latestTake)
        XCTAssertTrue(FileManager.default.fileExists(atPath: assembledMacTake.outputFileURLPath))
        XCTAssertTrue(assembledMacTake.outputFileURLPath.hasPrefix(macSaveFolderURL.path))
        XCTAssertEqual(assembledMacTake.resolutionWidth, 1280)
        XCTAssertEqual(assembledMacTake.resolutionHeight, 720)
        XCTAssertGreaterThan(assembledMacTake.durationSeconds, 0.45)
        XCTAssertGreaterThan(assembledMacTake.measuredVideoAverageBitrateMbps, 0.05)
        XCTAssertFalse(assembledMacTake.stemFilePaths.isEmpty, "Separate 48kHz/24-bit WAV stems must be saved")
        for stem in assembledMacTake.stemFilePaths {
            XCTAssertTrue(FileManager.default.fileExists(atPath: stem.filePath))
            let wavMeta = try StemFileWriter.inspectWAVHeader(at: URL(fileURLWithPath: stem.filePath))
            XCTAssertEqual(wavMeta.sampleRate, 48_000)
            XCTAssertEqual(wavMeta.bitsPerSample, 24)
        }
        XCTAssertTrue(iosController.incompleteTakes.isEmpty, "Completed transfer must clear IncompleteTakesJournal on iPhone")

        // -----------------------------------------------------------------------------------------
        // 3B. End-to-End Connected Recording Mode 2: Save to `.iPhonePhotos` (Mac Stereo Out -> iPhone Mux -> Photos)
        // -----------------------------------------------------------------------------------------
        iosController.setSaveDestination(.iPhonePhotos)
        iosController.setCustomFileNamePrefix("LiveGalleryTake")
        try await waitUntil(timeoutSeconds: 5.0, description: "Save destination .iPhonePhotos syncs to Mac") {
            macController.saveOptions.destination == .iPhonePhotos
                && macController.saveOptions.customFileNamePrefix == "LiveGalleryTake"
        }

        // Initiate recording directly from iPhone to verify symmetric remote transport control!
        iosController.startRecording()
        try await waitUntil(timeoutSeconds: 5.0, description: "Mac enters .recording when iPhone starts take") {
            macController.lifecycleState.canStop && iosController.cameraManager.localRecorder.state == .recording
        }

        iosController.micStreamer.ingestExternalPCMFrames(speechTone, sampleRate: 48_000.0)
        _ = macController.mixerEngine.processRealTimeQuantum(
            frameCount: sampleCount,
            deviceBlocks: [macLocalDevID: macDeviceAudio]
        )
        for f in 0..<20 {
            let pb = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
            await iosController.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }

        await iosController.stopRecording()

        try await waitUntil(timeoutSeconds: 15.0, description: "Mac sends Master Stereo Out WAV to iPhone & iPhone muxes into Photos") {
            iosController.latestCompletedTake != nil
                && iosController.lifecycleState == .idle
                && macController.lifecycleState == .idle
        }

        let galleryTake = try XCTUnwrap(iosController.latestCompletedTake)
        XCTAssertEqual(galleryTake.savedToIPhonePhotosAssetID, "mock-photos-asset-001")
        XCTAssertGreaterThan(galleryTake.durationSeconds, 0.45)
        let savedPhotosFileURL = try XCTUnwrap(photosTracker.latestSavedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPhotosFileURL.path))
        let galleryAsset = AVURLAsset(url: savedPhotosFileURL)
        let galleryVideoTracks = try await galleryAsset.loadTracks(withMediaType: .video)
        let galleryAudioTracks = try await galleryAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(galleryVideoTracks.count, 1, "Finalized iPhone Photos MOV must contain original video track")
        XCTAssertEqual(galleryAudioTracks.count, 1, "Finalized iPhone Photos MOV must contain Mac's mixed stereo audio track")

        // -----------------------------------------------------------------------------------------
        // 4. User-Initiated Disconnect Suppression vs Fresh Relaunch Trusted Auto-Reconnect over Bonjour
        // -----------------------------------------------------------------------------------------
        iosController.disconnectFromMac()
        try await waitUntil(timeoutSeconds: 5.0, description: "User-initiated disconnect on iPhone transitions Mac to .disconnected") {
            macController.peerConnectionStatus == .disconnected
        }
        XCTAssertTrue(
            macController.peerNode.isAutoReconnectSuppressedByUser,
            "User-initiated disconnect from iPhone MUST suppress automatic background reconnect on Mac"
        )

        // Mutate Bonjour TXT while disconnected so browser emits peer updates -> Mac MUST stay disconnected!
        iosController.updateDisplayName("A-Cam Cinema 16 Pro Idle")
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(
            macController.peerConnectionStatus,
            .disconnected,
            "Mac must NOT auto-reconnect right after user tapped Disconnect on iPhone"
        )

        // Tear down initial controllers completely
        macController.shutdown()
        iosController.shutdown()
        macControllerOpt = nil
        iosControllerOpt = nil
        try await Task.sleep(nanoseconds: 350_000_000)

        // Relaunch fresh MacStudioController & IOSCameraStudioController sharing the same persisted PairingTrustStore!
        let relaunchedIOS = IOSCameraStudioController(
            userDefaults: iosDefaults,
            storageDirectoryURL: iosStorageURL,
            diskSpaceMonitor: healthyDiskMonitor,
            photosService: makePhotosService(),
            bonjourPort: 0,
            autoStartNetworkServices: true,
            autoStartHardwareCapture: false
        )
        let relaunchedMac = MacStudioController(
            userDefaults: macDefaults,
            storageDirectoryURL: macStorageURL,
            defaultSaveFolderURL: macSaveFolderURL,
            enableHardwareCapture: false,
            enableNetworkServices: true,
            diskSpaceMonitor: healthyDiskMonitor
        )
        defer {
            relaunchedMac.shutdown()
            relaunchedIOS.shutdown()
        }

        // Defect 4 verification: Freshly launched Mac automatically discovers & reconnects to trusted iPhone WITHOUT PIN!
        try await waitUntil(timeoutSeconds: 10.0, description: "Freshly relaunched Mac auto-discovers & auto-connects to trusted iPhone without PIN") {
            if case .connected(let connectedID, _) = relaunchedMac.peerConnectionStatus {
                return connectedID == relaunchedIOS.deviceID && relaunchedIOS.isConnected
            }
            return false
        }
        XCTAssertFalse(relaunchedMac.isShowingPINPairingSheet, "Trusted auto-reconnect must NEVER prompt for a PIN")
        XCTAssertFalse(relaunchedIOS.isPairingModalPresented, "Trusted auto-reconnect must NEVER present PIN modal on iPhone")
    }
}

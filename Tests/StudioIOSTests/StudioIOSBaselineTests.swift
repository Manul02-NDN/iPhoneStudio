import XCTest
import AVFoundation
import CoreMedia
import CryptoKit
import StudioCore
import StudioLANVid
import StudioMedia
@testable import StudioIOSUI

@MainActor
final class StudioIOSBaselineTests: XCTestCase {
    private var tempRootURL: URL!
    private var testSuiteName: String!
    private var testDefaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        let unique = UUID().uuidString
        tempRootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioIOSTests_\(unique)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRootURL, withIntermediateDirectories: true)

        testSuiteName = "com.pashamac.iphonestudio.iostests.\(unique)"
        testDefaults = UserDefaults(suiteName: testSuiteName)!
        testDefaults.removePersistentDomain(forName: testSuiteName)
    }

    override func tearDown() async throws {
        if let suite = testSuiteName {
            testDefaults?.removePersistentDomain(forName: suite)
        }
        if let dir = tempRootURL {
            try? FileManager.default.removeItem(at: dir)
        }
        try await super.tearDown()
    }

    private func makeIsolatedController(
        customPhotosSaver: PhotosMediaService.PhotoLibrarySaverClosure? = nil,
        diskSpaceMonitor: DiskSpaceMonitor = DiskSpaceMonitor(),
        autoStartNetwork: Bool = false
    ) -> IOSCameraStudioController {
        let l10n = LocalizationManager(userDefaults: testDefaults)
        let photos = PhotosMediaService(customSaver: customPhotosSaver)
        return IOSCameraStudioController(
            userDefaults: testDefaults,
            localizationManager: l10n,
            storageDirectoryURL: tempRootURL.appendingPathComponent("IOSStorage", isDirectory: true),
            diskSpaceMonitor: diskSpaceMonitor,
            photosService: photos,
            bonjourPort: 0,
            autoStartNetworkServices: autoStartNetwork,
            autoStartHardwareCapture: false
        )
    }

    private func waitUntil(
        timeoutSeconds: Double = 5.0,
        pollIntervalMs: UInt64 = 20,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(nanoseconds: pollIntervalMs * 1_000_000)
        }
        XCTFail("Timed out after \(timeoutSeconds)s waiting for condition.")
    }

    // MARK: - 1. View Hierarchy Instantiation

    func testIOSRootViewAndAllScreensInstantiate() {
        let defaultRoot = StudioIOSRootView()
        XCTAssertNotNil(defaultRoot)

        let controller = makeIsolatedController()
        defer { controller.shutdown() }

        let customRoot = StudioIOSRootView(controller: controller, startHardwareOnAppear: false)
        let bottomPanel = LiquidGlassBottomPanel(controller: controller, containerSize: CGSize(width: 393, height: 852))
        let settingsSheet = IOSSettingsSheet(controller: controller)
        let pairingSheet = IOSPairingConfirmationSheet(controller: controller)
        let remoteMixerView = IOSRemoteMixerSectionView(controller: controller)

        XCTAssertNotNil(customRoot)
        XCTAssertNotNil(bottomPanel)
        XCTAssertNotNil(settingsSheet)
        XCTAssertNotNil(pairingSheet)
        XCTAssertNotNil(remoteMixerView)
        XCTAssertEqual(IOSSettingsSection.allCases.count, 5)
    }

    // MARK: - 2. Default English & Independent iPhone Language Persistence (Section 10.6)

    func testDefaultEnglishAndIndependentIPhoneLanguagePersistence() {
        let controller1 = makeIsolatedController()
        XCTAssertEqual(controller1.selectedLanguage, .en, "Default language MUST be English (.en)")
        XCTAssertEqual(controller1.l10n.tr(.settingsTitle), "Settings")

        controller1.selectLanguage(.uk)
        XCTAssertEqual(controller1.selectedLanguage, .uk)
        XCTAssertEqual(controller1.l10n.tr(.settingsTitle), "Налаштування")

        // Incoming PeerDeviceStateSnapshot from Mac MUST NEVER overwrite iPhone's selected language
        let macSnapshot = PeerDeviceStateSnapshot(
            deviceID: "mac-studio-1",
            displayName: "Mac Studio",
            captureParameters: CaptureParameters(lensID: "back.wide.1x", resolution: .r2160p, fps: 60)
        )
        controller1.handleInboundControlEnvelope(.stateSnapshot(macSnapshot))
        XCTAssertEqual(controller1.selectedLanguage, .uk, "Peer state sync must never overwrite iPhone language")

        controller1.selectLanguage(.ru)
        XCTAssertEqual(controller1.selectedLanguage, .ru)
        XCTAssertEqual(controller1.l10n.tr(.settingsTitle), "Настройки")
        controller1.shutdown()

        // Re-instantiate with same UserDefaults to prove persistence across app launches
        let controller2 = makeIsolatedController()
        defer { controller2.shutdown() }
        XCTAssertEqual(controller2.selectedLanguage, .ru)
    }

    // MARK: - 3. Constant-Width / Dynamic-Height Liquid Glass Panel Layout (Section 10.2)

    func testConstantWidthDynamicHeightBottomPanelLayoutCalculator() {
        let portraitPhone = CGSize(width: 393, height: 852)
        let landscapePhone = CGSize(width: 852, height: 393)

        let offlinePortrait = LiquidGlassBottomPanelLayoutCalculator.computeMetrics(
            containerSize: portraitPhone,
            connectionStatus: .disconnected,
            hasPendingPairingPrompt: false,
            isPublicLANVidEnabled: false,
            lifecycleState: .idle,
            hasActiveStatusBanner: false
        )
        let pairingPortrait = LiquidGlassBottomPanelLayoutCalculator.computeMetrics(
            containerSize: portraitPhone,
            connectionStatus: .awaitingPIN,
            hasPendingPairingPrompt: true,
            isPublicLANVidEnabled: false,
            lifecycleState: .idle,
            hasActiveStatusBanner: false
        )
        let connectedPortrait = LiquidGlassBottomPanelLayoutCalculator.computeMetrics(
            containerSize: portraitPhone,
            connectionStatus: .connected(peerDeviceID: "mac-1", peerDisplayName: "Studio Mac"),
            hasPendingPairingPrompt: false,
            isPublicLANVidEnabled: true,
            lifecycleState: .recording(takeID: UUID(), elapsedSeconds: 12.4),
            hasActiveStatusBanner: true
        )

        // Strict Section 10.2 Rule: horizontal width stays 100% constant (393 - 24 = 369)
        XCTAssertEqual(offlinePortrait.panelWidth, 369.0, accuracy: 0.001)
        XCTAssertEqual(pairingPortrait.panelWidth, offlinePortrait.panelWidth, accuracy: 0.001)
        XCTAssertEqual(connectedPortrait.panelWidth, offlinePortrait.panelWidth, accuracy: 0.001)

        // Vertical height dynamically adapts to active rows
        XCTAssertLessThan(offlinePortrait.estimatedNaturalHeight, pairingPortrait.estimatedNaturalHeight)
        XCTAssertLessThan(pairingPortrait.estimatedNaturalHeight, connectedPortrait.estimatedNaturalHeight)
        XCTAssertTrue(connectedPortrait.visibleRows.contains(.connectedMacSummary))
        XCTAssertTrue(connectedPortrait.visibleRows.contains(.statusOrTakeBanner))
        XCTAssertFalse(offlinePortrait.visibleRows.contains(.connectedMacSummary))

        // Verify landscape constant width rule as well
        let offlineLandscape = LiquidGlassBottomPanelLayoutCalculator.computeMetrics(
            containerSize: landscapePhone,
            connectionStatus: .disconnected
        )
        let connectedLandscape = LiquidGlassBottomPanelLayoutCalculator.computeMetrics(
            containerSize: landscapePhone,
            connectionStatus: .connected(peerDeviceID: "mac-1", peerDisplayName: "Studio Mac"),
            lifecycleState: .paused(takeID: UUID(), elapsedSeconds: 5.0)
        )
        XCTAssertEqual(offlineLandscape.panelWidth, connectedLandscape.panelWidth, accuracy: 0.001)
        XCTAssertGreaterThan(connectedLandscape.estimatedNaturalHeight, offlineLandscape.estimatedNaturalHeight)
    }

    // MARK: - 4. Editable Display Name & Bonjour TXT Propagation (Section 1.3 & 10.5)

    func testEditableDisplayNamePersistsAndUpdatesBonjourAdvertiserMetadata() {
        let controller = makeIsolatedController(autoStartNetwork: true)
        let initialDeviceID = controller.deviceID
        XCTAssertFalse(initialDeviceID.isEmpty)

        controller.updateDisplayName("  Cinema Rig iPhone 16 Pro  ")
        XCTAssertEqual(controller.displayName, "Cinema Rig iPhone 16 Pro")
        XCTAssertEqual(controller.peerNode.displayName, "Cinema Rig iPhone 16 Pro")
        XCTAssertEqual(controller.advertiser.metadata.displayName, "Cinema Rig iPhone 16 Pro")
        XCTAssertEqual(controller.advertiser.metadata.deviceID, initialDeviceID)
        controller.shutdown()

        let reloaded = makeIsolatedController(autoStartNetwork: false)
        defer { reloaded.shutdown() }
        XCTAssertEqual(reloaded.deviceID, initialDeviceID)
        XCTAssertEqual(reloaded.displayName, "Cinema Rig iPhone 16 Pro")
    }

    // MARK: - 5. Camera Parameters, Physical Lenses, Bitrate Tiers & Optical Zoom Clamping (Section 2 & 4.1)

    func testCameraLensesResolutionsFPSCodecsBitratesAndZoomClamping() {
        let controller = makeIsolatedController()
        defer { controller.shutdown() }

        let lensIDs = Set(controller.capabilityMatrix.lenses.map(\.id))
        XCTAssertTrue(lensIDs.contains("back.ultrawide.0_5x"))
        XCTAssertTrue(lensIDs.contains("back.wide.1x"))
        XCTAssertTrue(lensIDs.contains("front.1x"))

        controller.selectLens("back.wide.1x")
        controller.selectResolution(.r2160p)
        controller.selectFPS(60)
        controller.selectCodec(.hevc)
        controller.selectOrientation(.portrait)

        XCTAssertEqual(controller.captureParameters.lensID, "back.wide.1x")
        XCTAssertEqual(controller.captureParameters.resolution, .r2160p)
        XCTAssertEqual(controller.captureParameters.fps, 60)
        XCTAssertEqual(controller.captureParameters.codec, .hevc)
        XCTAssertEqual(controller.captureParameters.orientation, .portrait)
        XCTAssertTrue(controller.captureParameters.sdrColorPipelineEnabled)
        XCTAssertEqual(controller.captureParameters.outputDimensions.width, 2160)
        XCTAssertEqual(controller.captureParameters.outputDimensions.height, 3840)

        let validHEVC4K60Bitrates = BitrateTable.availableMbps(codec: .hevc, resolution: .r2160p, fps: 60)
        XCTAssertTrue(validHEVC4K60Bitrates.contains(controller.captureParameters.targetBitrateMbps))

        // Switch to H.264 Compatibility Mode
        controller.selectCodec(.h264Compatible)
        XCTAssertEqual(controller.captureParameters.codec, .h264Compatible)

        // Verify zoom clamping to lens bounds
        controller.selectLens("front.1x")
        let frontMaxZoom = controller.activePhysicalLens.maxZoomFactor
        controller.setCameraZoomFactor(99.0)
        XCTAssertEqual(controller.captureParameters.cameraZoomFactor, frontMaxZoom, accuracy: 0.001)
        controller.setCameraZoomFactor(0.1)
        XCTAssertEqual(controller.captureParameters.cameraZoomFactor, controller.activePhysicalLens.minZoomFactor, accuracy: 0.001)
    }

    // MARK: - 6. End-to-End 6-Digit PIN Pairing + Paired 60fps LANVid Loopback + Disconnect + Unpair

    func testFirstTimePINPairingPairedLANVidNegotiationDisconnectAndUnpair() async throws {
        let controller = makeIsolatedController(autoStartNetwork: true)
        defer { controller.shutdown() }

        try await waitUntil {
            controller.advertiser.listeningPort != nil
        }
        let iosTCPPort = try XCTUnwrap(controller.advertiser.listeningPort)

        // Pre-generate 6-digit PIN on iPhone server so client & server verify deterministic PIN handshake
        let serverPIN = controller.regeneratePairingPIN()
        XCTAssertEqual(serverPIN.count, 6)

        let macDir = tempRootURL.appendingPathComponent("MacPeer", isDirectory: true)
        let macTrust = PairingTrustStore(directoryURL: macDir, enableSystemKeychain: false)
        let macJournal = IncompleteTakesJournal(directoryURL: macDir)
        let macNode = StudioPeerNode(
            deviceID: "mac-pro-test",
            displayName: "Studio MacBook Pro",
            trustStore: macTrust,
            incompleteJournal: macJournal,
            destinationDirectoryURL: macDir.appendingPathComponent("MacDownloads", isDirectory: true)
        )
        defer { macNode.stopAll() }

        final class MacControlCollector: @unchecked Sendable {
            private let lock = NSLock()
            var negotiatedLANVid: LANVidSessionNegotiation?
            var snapshots: [PeerDeviceStateSnapshot] = []
            var mixerUpdates: [MixerState] = []

            func record(_ env: ControlEnvelope) {
                lock.withLock {
                    switch env {
                    case .negotiateLANVidSession(let neg):
                        negotiatedLANVid = neg
                    case .stateSnapshot(let snap):
                        snapshots.append(snap)
                    case .updateMixerState(let m):
                        mixerUpdates.append(m)
                    default:
                        break
                    }
                }
            }

            var latestNegotiation: LANVidSessionNegotiation? { lock.withLock { negotiatedLANVid } }
            var snapshotCount: Int { lock.withLock { snapshots.count } }
            var latestMixer: MixerState? { lock.withLock { mixerUpdates.last } }
        }
        let collector = MacControlCollector()
        macNode.onControlMessageReceived = { env in
            collector.record(env)
        }

        var observedPromptDuringHandshake: PendingPairingPrompt?
        // Connect Mac -> iPhone using the 6-digit PIN
        try await macNode.connectWithPIN(
            host: "127.0.0.1",
            port: iosTCPPort,
            expectedPeerDeviceID: controller.deviceID,
            sixDigitPIN: serverPIN
        )
        if let p = controller.pendingPairingRequest {
            observedPromptDuringHandshake = p
        }
        _ = observedPromptDuringHandshake

        try await waitUntil {
            controller.isConnected && collector.snapshotCount >= 1
        }
        XCTAssertEqual(controller.connectedMacDisplayName, "Studio MacBook Pro")
        XCTAssertTrue(controller.trustStore.isTrusted(deviceID: "mac-pro-test"))
        XCTAssertTrue(macTrust.isTrusted(deviceID: controller.deviceID))

        // Negotiate Paired Zero-Copy LVSP v1 LANVid session (Mac runs LANVidReceiverEngine, iPhone runs LANVidSenderEngine)
        let macReceiver = LANVidReceiverEngine(requestedPreset: .p720Smooth)
        try macReceiver.start(
            configuration: LANVidReceiverConfiguration(
                bindIP: "127.0.0.1",
                bindPort: 0,
                enableDiscovery: false,
                deviceName: "Studio MacBook Pro",
                adaptiveWiFiJitter: false
            )
        )
        defer { macReceiver.stop() }
        XCTAssertGreaterThan(macReceiver.localPort, 0)

        let macDecoder = LANVidPreviewVideoDecoder(receiverEngine: macReceiver)
        final class DecodedFrameCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            var allRec709 = true
            func record(_ frame: DecodedPreviewFrame) {
                let rec709 = SDRRec709Pipeline.hasRec709Attachments(frame.pixelBuffer)
                lock.withLock {
                    count += 1
                    allRec709 = allRec709 && rec709 && (frame.transportMode == .lanvidPrivate)
                }
            }
            var value: Int { lock.withLock { count } }
            var verifiedRec709: Bool { lock.withLock { allRec709 } }
        }
        let decodedCounter = DecodedFrameCounter()
        macDecoder.onDecodedPreviewFrame = { decodedFrame in
            decodedCounter.record(decodedFrame)
        }

        macNode.activeSession?.sendControl(
            .negotiateLANVidSession(
                LANVidSessionNegotiation(
                    streamID: "paired.primary",
                    senderUDPPort: 0,
                    receiverUDPPort: macReceiver.localPort,
                    preset: .p720Smooth,
                    codec: .h264,
                    candidateHosts: ["127.0.0.1"],
                    adaptiveWiFiJitter: false
                )
            )
        )

        try await waitUntil {
            controller.pairedLANVidActive && (collector.latestNegotiation?.senderUDPPort ?? 0) > 0
        }
        let replyNeg = try XCTUnwrap(collector.latestNegotiation)
        XCTAssertGreaterThan(replyNeg.senderUDPPort, 0)
        XCTAssertEqual(replyNeg.receiverUDPPort, macReceiver.localPort)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.adaptiveQuality, false)

        // Feed synthetic Rec.709 60fps camera frames on iPhone -> verify LVSP v1 UDP delivery & zero-copy decode on Mac!
        controller.selectResolution(.r720p)
        controller.selectFPS(60)
        for i in 0..<18 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: i)
            let pts = CMTime(value: Int64(i), timescale: 60)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: pts)
            if decodedCounter.value >= 3 {
                break
            }
            try await Task.sleep(nanoseconds: 16_000_000)
        }

        try await waitUntil {
            decodedCounter.value >= 2
        }
        XCTAssertTrue(decodedCounter.verifiedRec709)
        controller.refreshLiveTelemetryAndDiskHealth()
        XCTAssertEqual(controller.pairedLANVidTelemetry.transportMode, .lanvidPrivate)
        XCTAssertEqual(controller.pairedLANVidTelemetry.effectivePreset, .p720Smooth)

        // Test Remote Mac Mixer Control mutations over the live encrypted connection (Section 6.12)
        let eightChInterface = AudioDeviceDescriptor.makeWithChannelCount(
            id: "usb.8ch",
            name: "Studio 8-Pre Interface",
            channelCount: 8,
            systemChannelNames: (1...8).map { "Mic/Line \($0)" }
        )
        let initialMacMixer = MixerState(
            sources: [],
            masterVolume: 1.0,
            masterSampleRate: .hz48000,
            masterAudioFormat: .aac160k,
            availableInputDevices: [.defaultIPhoneMicrophone, eightChInterface]
        )
        controller.handleInboundControlEnvelope(.updateMixerState(initialMacMixer))
        XCTAssertEqual(eightChInterface.stereoInputs.count, 7) // 1-2, 2-3, 3-4, 4-5, 5-6, 6-7, 7-8

        controller.addRemoteMixerSource(preferredDeviceID: "usb.8ch")
        let addedSourceID = try XCTUnwrap(controller.mixerState.sources.first?.id)
        let pair2_3 = eightChInterface.stereoInputs[1] // 2–3 overlapping stereo pair
        controller.selectRemoteMixerSourceInput(sourceID: addedSourceID, input: pair2_3)
        controller.setRemoteMixerSourceVolume(sourceID: addedSourceID, volume: 1.25)
        controller.setRemoteMixerSourcePanOrBalance(sourceID: addedSourceID, value: -0.45)
        controller.toggleRemoteMixerSourceMute(sourceID: addedSourceID)
        controller.toggleRemoteMixerSourceSolo(sourceID: addedSourceID)
        controller.toggleRemoteMixerSourceKeepSpeech(sourceID: addedSourceID)
        controller.setRemoteMixerSourceDelayMs(sourceID: addedSourceID, delayMs: -35)
        controller.setRemoteMixerMasterSampleRate(.hz44100)
        controller.setRemoteMixerMasterAudioFormat(.pcm24)
        controller.resetRemoteMixerSourcePanToCenter(sourceID: addedSourceID)

        try await waitUntil {
            collector.latestMixer?.masterAudioFormat == .pcm24
                && collector.latestMixer?.sources.first?.panOrBalance == 0.0
        }
        let syncedMixer = try XCTUnwrap(collector.latestMixer)
        let syncedChannel = try XCTUnwrap(syncedMixer.sources.first)
        XCTAssertEqual(syncedChannel.inputSelection, pair2_3)
        XCTAssertEqual(syncedChannel.volume, 1.25, accuracy: 0.001)
        XCTAssertTrue(syncedChannel.isMuted)
        XCTAssertTrue(syncedChannel.isSoloed)
        XCTAssertTrue(syncedChannel.keepSpeechEnabled)
        XCTAssertEqual(syncedChannel.delayMilliseconds, -35)
        XCTAssertEqual(syncedMixer.masterSampleRate, .hz44100)

        // Test Disconnect from Mac initiated directly on iPhone
        controller.disconnectFromMac()
        try await waitUntil {
            !controller.isConnected && macNode.status == .disconnected
        }
        XCTAssertFalse(controller.pairedLANVidActive)

        // Reconnect as Trusted Pair (without PIN!) -> then Reset Pairing / Unpair on iPhone
        try await macNode.connectTrustedPeer(
            host: "127.0.0.1",
            port: iosTCPPort,
            peerDeviceID: controller.deviceID
        )
        try await waitUntil {
            controller.isConnected
        }

        controller.resetTrustedPairing()
        try await waitUntil {
            !controller.isConnected
                && !controller.trustStore.isTrusted(deviceID: "mac-pro-test")
                && !macTrust.isTrusted(deviceID: controller.deviceID)
        }
    }

    // MARK: - 7. Standalone Public LANVid Broadcast Lifecycle (Explicit Target + UDP Auto-Discovery, Section 3.6)

    func testPublicLANVidBroadcastLifecycleDirectTargetAndAutoDiscoveryDelivery() async throws {
        let controller = makeIsolatedController()
        defer { controller.shutdown() }

        final class ReceiverFrameCounter: @unchecked Sendable {
            private let lock = NSLock()
            var frames = 0
            var allRec709 = true
            func record(_ pb: CVPixelBuffer) {
                let rec709 = LANVidPixelBufferHelpers.hasRec709Attachments(pb)
                lock.withLock {
                    frames += 1
                    allRec709 = allRec709 && rec709
                }
            }
            var count: Int { lock.withLock { frames } }
            var verifiedRec709: Bool { lock.withLock { allRec709 } }
        }

        // Part A: Explicit `targetHost` & `targetPort` delivery to third-party LANVidReceiverEngine
        let thirdPartyReceiver = LANVidReceiverEngine(requestedPreset: .p480Light)
        try thirdPartyReceiver.start(
            configuration: LANVidReceiverConfiguration(
                bindIP: "127.0.0.1",
                bindPort: 0,
                enableDiscovery: false,
                deviceName: "ThirdPartyExplicitMonitor",
                adaptiveWiFiJitter: false
            )
        )
        defer { thirdPartyReceiver.stop() }
        XCTAssertGreaterThan(thirdPartyReceiver.localPort, 0)

        let directCounter = ReceiverFrameCounter()
        thirdPartyReceiver.onVideoFrame = { pb, _, _, _ in
            directCounter.record(pb)
        }

        controller.setPublicLANVidPreset(.p480Light)
        controller.setPublicLANVidEnabled(
            true,
            targetHost: "127.0.0.1",
            targetPort: thirdPartyReceiver.localPort
        )

        XCTAssertTrue(controller.publicLANVidConfig.isEnabled)
        XCTAssertEqual(controller.publicLANVidConfig.targetHost, "127.0.0.1")
        XCTAssertEqual(controller.publicLANVidConfig.targetPort, thirdPartyReceiver.localPort)
        XCTAssertEqual(controller.publicLANVidConfig.activeClientCount, 1)
        let copiedURL = controller.copyPublicLANVidURLToPasteboard()
        XCTAssertEqual(copiedURL, "lanvid://127.0.0.1:\(thirdPartyReceiver.localPort)")
        XCTAssertEqual(controller.lastCopiedLANVidURL, copiedURL)

        for i in 0..<14 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 854, height: 480, frameIndex: i)
            let pts = CMTime(value: Int64(i), timescale: 30)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: pts)
            if directCounter.count >= 2 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        try await waitUntil {
            directCounter.count >= 1
        }
        XCTAssertTrue(directCounter.verifiedRec709)

        controller.setPublicLANVidEnabled(false)
        XCTAssertFalse(controller.publicLANVidConfig.isEnabled)
        XCTAssertEqual(controller.publicLANVidConfig.activeClientCount, 0)

        // Part B: UDP Auto-Discovery via `discoveryPort` -> live decoded frames to discovered third-party receiver!
        let isolatedDiscoveryPort = UInt16.random(in: 16_200...16_900)
        let autoDiscoveredReceiver = LANVidReceiverEngine(requestedPreset: .p480Light)
        try autoDiscoveredReceiver.start(
            configuration: LANVidReceiverConfiguration(
                bindIP: "0.0.0.0",
                bindPort: 0,
                discoveryPort: isolatedDiscoveryPort,
                enableDiscovery: true,
                deviceName: "AutoDiscoveredMonitor",
                adaptiveWiFiJitter: false
            )
        )
        defer { autoDiscoveredReceiver.stop() }

        let autoCounter = ReceiverFrameCounter()
        autoDiscoveredReceiver.onVideoFrame = { pb, _, _, _ in
            autoCounter.record(pb)
        }

        controller.publicBroadcaster.discoveryPort = isolatedDiscoveryPort
        controller.setPublicLANVidTarget(host: "", port: 5000)
        let discovered = await controller.scanPublicLANVidReceivers(discoveryPort: isolatedDiscoveryPort)
        XCTAssertTrue(
            discovered.contains(where: { $0.port == autoDiscoveredReceiver.localPort || $0.name == "AutoDiscoveredMonitor" }),
            "Expected AutoDiscoveredMonitor on port \(autoDiscoveredReceiver.localPort) via discoveryPort \(isolatedDiscoveryPort), got \(discovered)"
        )

        controller.setPublicLANVidEnabled(true)
        XCTAssertTrue(controller.publicLANVidConfig.isEnabled)
        XCTAssertGreaterThanOrEqual(controller.publicLANVidConfig.activeClientCount, 1)

        for i in 20..<34 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 854, height: 480, frameIndex: i)
            let pts = CMTime(value: Int64(i), timescale: 30)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: pts)
            if autoCounter.count >= 2 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        try await waitUntil {
            autoCounter.count >= 1
        }
        XCTAssertTrue(autoCounter.verifiedRec709)

        controller.setPublicLANVidEnabled(false)
        XCTAssertFalse(controller.publicLANVidConfig.isEnabled)
        XCTAssertEqual(controller.publicLANVidConfig.activeClientCount, 0)
    }

    // MARK: - 8. Cancel Recording Confirmation Flow During Preparing & Active Recording (Section 5.2)

    func testCancelRecordingRequiresConfirmationBeforeDeletingMedia() async throws {
        let controller = makeIsolatedController()
        defer { controller.shutdown() }

        // A. Cancel during `.preparing`
        controller.beginPreparingTakeForPreview()
        guard case .preparing(let prepID) = controller.lifecycleState else {
            XCTFail("Expected preparing state")
            return
        }
        controller.requestCancelRecording()
        XCTAssertEqual(controller.lifecycleState, .cancellingConfirmation(takeID: prepID))
        XCTAssertTrue(controller.isShowingCancelTakeConfirmation)

        // Dismiss keeps preparing state intact
        controller.dismissCancelConfirmation()
        XCTAssertEqual(controller.lifecycleState, .preparing(takeID: prepID))
        XCTAssertFalse(controller.isShowingCancelTakeConfirmation)

        // Confirm discards and returns to `.idle`
        controller.requestCancelRecording()
        controller.confirmCancelRecording()
        XCTAssertEqual(controller.lifecycleState, .idle)

        // B. Cancel during active `.recording` preserves temp MOV until confirmed
        controller.selectResolution(.r720p)
        controller.startRecording()
        let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 0)
        await controller.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: 0, timescale: 30))

        let tempMOVURL = try XCTUnwrap(controller.cameraManager.localRecorder.outputURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempMOVURL.path))

        controller.requestCancelRecording()
        XCTAssertTrue(controller.isShowingCancelTakeConfirmation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempMOVURL.path), "Must NOT delete temp MOV before confirmation!")

        controller.dismissCancelConfirmation()
        XCTAssertTrue(controller.lifecycleState.canStop)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempMOVURL.path))

        controller.requestCancelRecording()
        controller.confirmCancelRecording()
        XCTAssertEqual(controller.lifecycleState, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempMOVURL.path), "Temp MOV must be deleted upon confirmation")
    }

    // MARK: - 9. Standalone Photos Recording + Connected Mac-Mixed Photos + Connected Mac Folder & Photos Import

    func testStandalonePhotosAndConnectedMacMixedAndMacFolderWorkflows() async throws {
        final class SavedPhotosRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var savedVideoURLs: [URL] = []
            func append(_ url: URL, copyDir: URL) throws -> String {
                let copyURL = copyDir.appendingPathComponent("SavedAsset_\(UUID().uuidString.prefix(6)).mov")
                try FileManager.default.copyItem(at: url, to: copyURL)
                let count = lock.withLock { () -> Int in
                    savedVideoURLs.append(copyURL)
                    return savedVideoURLs.count
                }
                return "phasset-local-\(count)"
            }
            var urls: [URL] { lock.withLock { savedVideoURLs } }
        }

        let savedCopyDir = tempRootURL.appendingPathComponent("VerifiedPhotosAssets", isDirectory: true)
        try FileManager.default.createDirectory(at: savedCopyDir, withIntermediateDirectories: true)
        let photosRecorder = SavedPhotosRecorder()

        let controller = makeIsolatedController(
            customPhotosSaver: { fileURL in
                try photosRecorder.append(fileURL, copyDir: savedCopyDir)
            },
            autoStartNetwork: true
        )
        defer { controller.shutdown() }

        controller.selectResolution(.r720p)
        controller.selectFPS(30)
        controller.selectCodec(.h264)

        // --- MODE 1: Standalone (Disconnected) Recording with Pause/Resume -> Saved to iPhone Photos ---
        controller.startRecording()
        for f in 0..<5 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        let micTone = (0..<9_600).map { Float(sin(2.0 * .pi * 440.0 * Double($0) / 48_000.0)) * 0.4 }
        controller.micStreamer.ingestExternalPCMFrames(micTone, sampleRate: 48_000, captureTimeSeconds: 0.0)

        controller.pauseRecording()
        XCTAssertTrue(controller.lifecycleState.canResume)
        // Paused frames & paused mic samples must be ignored
        let pausedPB = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 99)
        await controller.ingestCaptureFrameForPipeline(pausedPB, presentationTime: CMTime(value: 30, timescale: 30))
        controller.micStreamer.ingestExternalPCMFrames(micTone, sampleRate: 48_000, captureTimeSeconds: 1.0)

        controller.resumeRecording()
        for f in 0..<5 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: 10 + f)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(60 + f), timescale: 30))
        }
        controller.micStreamer.ingestExternalPCMFrames(micTone, sampleRate: 48_000, captureTimeSeconds: 2.0)

        await controller.stopRecording()
        XCTAssertEqual(controller.lifecycleState, .idle)
        XCTAssertEqual(photosRecorder.urls.count, 1)

        let standaloneAsset = AVURLAsset(url: photosRecorder.urls[0])
        let standaloneVideoTracks = try await standaloneAsset.loadTracks(withMediaType: .video)
        let standaloneAudioTracks = try await standaloneAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(standaloneVideoTracks.count, 1)
        XCTAssertEqual(standaloneAudioTracks.count, 1)

        // --- Connect Simulated Mac for MODE 2 & MODE 3 ---
        try await waitUntil { controller.advertiser.listeningPort != nil }
        let iosPort = try XCTUnwrap(controller.advertiser.listeningPort)
        let pin = controller.regeneratePairingPIN()

        let macDir = tempRootURL.appendingPathComponent("MacMode23", isDirectory: true)
        let macNode = StudioPeerNode(
            deviceID: "mac-studio-m23",
            displayName: "Mac Studio Desk",
            trustStore: PairingTrustStore(directoryURL: macDir, enableSystemKeychain: false),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir.appendingPathComponent("ReceivedFromIOS", isDirectory: true)
        )
        defer { macNode.stopAll() }

        final class MacFileInbox: @unchecked Sendable {
            private let lock = NSLock()
            var received: [(FileTransferOffer, URL)] = []
            func append(_ offer: FileTransferOffer, _ url: URL) {
                lock.withLock { received.append((offer, url)) }
            }
            var items: [(FileTransferOffer, URL)] { lock.withLock { received } }
        }
        let macInbox = MacFileInbox()
        macNode.onCompletedFileReceived = { offer, url, _ in
            macInbox.append(offer, url)
        }

        try await macNode.connectWithPIN(host: "127.0.0.1", port: iosPort, sixDigitPIN: pin)
        try await waitUntil { controller.isConnected }

        // --- MODE 2 (Section 5.6): Connected to Mac + Destination == .iPhonePhotos (Mac Stereo Mix -> iPhone Photos) ---
        controller.setSaveDestination(.iPhonePhotos)
        controller.startRecording()
        for f in 0..<8 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        await controller.stopRecording()

        // Create Mac's finished stereo mix WAV and send to iPhone with `.macMixedStereoAudioToIPhone`
        let macMixWAVURL = macDir.appendingPathComponent("MacMasterMix.wav")
        let leftCh = (0..<12_000).map { Float(sin(2.0 * .pi * 523.25 * Double($0) / 48_000.0)) * 0.5 }
        let rightCh = (0..<12_000).map { Float(sin(2.0 * .pi * 659.25 * Double($0) / 48_000.0)) * 0.5 }
        try StemFileWriter.writeWAVFile(channels: [leftCh, rightCh], sampleRate: 48_000, bitDepth: 24, to: macMixWAVURL)

        _ = try await macNode.sendFileWithResumablePipeline(
            fileURL: macMixWAVURL,
            takeName: "StudioTake",
            purpose: .macMixedStereoAudioToIPhone
        )

        try await waitUntil {
            photosRecorder.urls.count == 2 && controller.lifecycleState == .idle
        }
        let macMixedGalleryAsset = AVURLAsset(url: photosRecorder.urls[1])
        let macMixedAudioTracks = try await macMixedGalleryAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(macMixedAudioTracks.count, 1)

        // --- MODE 3 (Section 5.7): Connected to Mac + Destination == .macFolder + Photos-to-Mac Editor Import ---
        controller.setSaveDestination(.macFolder)
        controller.startRecording()
        for f in 0..<8 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        controller.micStreamer.ingestExternalPCMFrames(micTone, sampleRate: 48_000, captureTimeSeconds: 0.0)
        await controller.stopRecording()

        try await waitUntil {
            macInbox.items.contains(where: { $0.0.purpose == .originalTakeVideoToMac })
        }
        XCTAssertTrue(macInbox.items.contains(where: { $0.0.purpose == .backupAudioStemToMac }))

        // Section 8.5: Send existing video from Photos to Mac Editor
        let importedMetrics = try await controller.sendImportedVideoFileToMacEditor(
            fileURL: photosRecorder.urls[0],
            displayTitle: "ImportedGalleryClip"
        )
        XCTAssertGreaterThan(importedMetrics.totalFileBytes, 0)
        try await waitUntil {
            macInbox.items.contains(where: { $0.0.purpose == .importedPhotosVideoForMacEditor })
        }
    }

    // MARK: - 10. Disk Space Guard, Incomplete Takes Journal (Retry/Defer/Delete) & Disconnect Fallback

    func testCriticalDiskSpaceGuardIncompleteTakesRetryDeferDeleteAndDisconnectFallback() async throws {
        final class SimulatedCapacityBox: @unchecked Sendable {
            private let lock = NSLock()
            var freeBytes: Int64 = 100_000_000 // Start critical: 100 MB < 500 MB threshold
            func set(_ bytes: Int64) { lock.withLock { freeBytes = bytes } }
            func get() -> Int64 { lock.withLock { freeBytes } }
        }
        let capBox = SimulatedCapacityBox()
        let monitor = DiskSpaceMonitor(
            warningThresholdBytes: 2_000_000_000,
            criticalStopThresholdBytes: 500_000_000,
            capacityQuery: { _ in capBox.get() }
        )

        final class FallbackPhotosCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func inc() -> String {
                lock.withLock {
                    count += 1
                    return "fallback-asset-\(count)"
                }
            }
            var value: Int { lock.withLock { count } }
        }
        let fallbackPhotos = FallbackPhotosCounter()

        let controller = makeIsolatedController(
            customPhotosSaver: { _ in fallbackPhotos.inc() },
            diskSpaceMonitor: monitor,
            autoStartNetwork: true
        )
        defer { controller.shutdown() }

        // 1. Critical disk space blocks recording start and displays critical error banner
        controller.startRecording()
        XCTAssertEqual(controller.lifecycleState, .idle, "Critical disk space must prevent recording start")
        XCTAssertNotNil(controller.statusBanner)

        // Restore healthy 25 GB disk space
        capBox.set(25_000_000_000)
        controller.statusBanner = nil

        // 2. Verify IncompleteTakesJournal Defer & Delete actions on iPhone
        let tempOrphanVideo = controller.recordingsStagingDirectoryURL.appendingPathComponent("OrphanTake.mov")
        try Data("orphan-video-payload".utf8).write(to: tempOrphanVideo)
        let entryID = UUID()
        controller.incompleteJournal.upsert(
            IncompleteTakeEntry(
                id: entryID,
                takeName: "OrphanTake",
                sourceDeviceID: controller.deviceID,
                destination: .macFolder,
                remoteTempVideoPath: tempOrphanVideo.path,
                expectedBytes: 20,
                transferredBytes: 8,
                status: .interrupted
            )
        )
        controller.deferIncompleteTake(id: entryID)
        XCTAssertEqual(controller.incompleteTakes.first(where: { $0.id == entryID })?.status, .deferred)

        controller.deleteIncompleteTake(id: entryID)
        XCTAssertFalse(controller.incompleteTakes.contains(where: { $0.id == entryID }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempOrphanVideo.path))

        // 3. Verify Section 5.6 Resilience: if Mac disconnects while iPhone is waiting for `.macMixedStereoAudioToIPhone`,
        // iPhone automatically falls back to saving the local video + local iPhone mic stem into Photos!
        try await waitUntil { controller.advertiser.listeningPort != nil }
        let iosPort = try XCTUnwrap(controller.advertiser.listeningPort)
        let pin = controller.regeneratePairingPIN()

        let macDir = tempRootURL.appendingPathComponent("MacDropPeer", isDirectory: true)
        let macNode = StudioPeerNode(
            deviceID: "mac-drop-test",
            displayName: "Dropping Mac",
            trustStore: PairingTrustStore(directoryURL: macDir, enableSystemKeychain: false),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir
        )
        defer { macNode.stopAll() }

        try await macNode.connectWithPIN(host: "127.0.0.1", port: iosPort, sixDigitPIN: pin)
        try await waitUntil { controller.isConnected }

        controller.selectResolution(.r720p)
        controller.setSaveDestination(.iPhonePhotos)
        controller.startRecording()
        for f in 0..<5 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            await controller.ingestCaptureFrameForPipeline(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        let micTone = (0..<4_800).map { Float(sin(2.0 * .pi * 330.0 * Double($0) / 48_000.0)) * 0.3 }
        controller.micStreamer.ingestExternalPCMFrames(micTone, sampleRate: 48_000, captureTimeSeconds: 0.0)

        await controller.stopRecording()
        // Now kill Mac connection BEFORE Mac sends `.macMixedStereoAudioToIPhone`!
        macNode.stopAll()

        try await waitUntil {
            fallbackPhotos.value == 1 && controller.lifecycleState == .idle
        }
    }

    // MARK: - 11. Auto-Rotate Orientation, Manual Lock & Deferred Recording Rotation

    func testAutoRotateToggleManualLockAndDeferredRecordingRotation() async throws {
        let controller = makeIsolatedController(autoStartNetwork: true)
        defer { controller.shutdown() }

        XCTAssertTrue(controller.captureParameters.autoRotateOrientation)
        XCTAssertEqual(controller.captureParameters.orientation, .landscape)

        try await waitUntil { controller.advertiser.listeningPort != nil }
        let iosPort = try XCTUnwrap(controller.advertiser.listeningPort)
        let pin = controller.regeneratePairingPIN()

        let macDir = tempRootURL.appendingPathComponent("MacAutoRotatePeer", isDirectory: true)
        let macNode = StudioPeerNode(
            deviceID: "mac-autorotate-test",
            displayName: "Mac AutoRotate",
            trustStore: PairingTrustStore(directoryURL: macDir, enableSystemKeychain: false),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir
        )
        defer { macNode.stopAll() }

        final class ParamUpdateCollector: @unchecked Sendable {
            private let lock = NSLock()
            var updates: [CaptureParameters] = []
            func append(_ params: CaptureParameters) { lock.withLock { updates.append(params) } }
            var latest: CaptureParameters? { lock.withLock { updates.last } }
            var count: Int { lock.withLock { updates.count } }
        }
        let collector = ParamUpdateCollector()
        macNode.onControlMessageReceived = { env in
            if case .updateCaptureParameters(let p) = env {
                collector.append(p)
            }
        }

        try await macNode.connectWithPIN(host: "127.0.0.1", port: iosPort, sixDigitPIN: pin)
        try await waitUntil { controller.isConnected }

        // 1. Hardware orientation angle change while idle rotates controller & broadcasts to Mac
        controller.cameraManager.applyPhysicalDeviceRotationAngle(90)
        try await waitUntil {
            controller.captureParameters.orientation == .portrait && collector.latest?.orientation == .portrait
        }
        XCTAssertTrue(controller.captureParameters.autoRotateOrientation)

        // 2. Rotation during active recording is deferred until recording returns to `.idle`
        controller.selectResolution(.r720p)
        controller.startRecording()
        XCTAssertFalse(controller.lifecycleState.canStartRecording)

        controller.handleHardwareAutoRotatedOrientation(.landscape)
        XCTAssertEqual(controller.captureParameters.orientation, .portrait, "Orientation must remain locked during recording")

        controller.requestCancelRecording()
        controller.confirmCancelRecording()
        XCTAssertEqual(controller.lifecycleState, .idle)
        XCTAssertEqual(controller.captureParameters.orientation, .landscape, "Deferred auto-rotation must apply on return to .idle")

        // 3. Manual selectOrientation sets autoRotateOrientation = false (manual lock)
        controller.selectOrientation(.portrait)
        XCTAssertEqual(controller.captureParameters.orientation, .portrait)
        XCTAssertFalse(controller.captureParameters.autoRotateOrientation)

        controller.handleHardwareAutoRotatedOrientation(.landscape)
        controller.cameraManager.applyPhysicalDeviceRotationAngle(0)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.captureParameters.orientation, .portrait, "Manual lock must ignore hardware auto-rotate")

        // 4. Re-enabling auto-rotate allows hardware orientation changes again
        controller.setAutoRotateOrientation(true)
        XCTAssertTrue(controller.captureParameters.autoRotateOrientation)
        controller.cameraManager.applyPhysicalDeviceRotationAngle(0)
        try await waitUntil {
            controller.captureParameters.orientation == .landscape
        }
    }

    // MARK: - 12. No Auto-Quality, Match Recording, Latency Config Sync & Explicit Mixer Device Picker

    func testLANVidNoAutoQualityMatchRecordingLatencySyncAndExplicitMixerAdd() async throws {
        let controller = makeIsolatedController(autoStartNetwork: true)
        defer { controller.shutdown() }

        try await waitUntil { controller.advertiser.listeningPort != nil }
        let iosPort = try XCTUnwrap(controller.advertiser.listeningPort)
        let pin = controller.regeneratePairingPIN()

        let macDir = tempRootURL.appendingPathComponent("MacPreviewSyncPeer", isDirectory: true)
        let macNode = StudioPeerNode(
            deviceID: "mac-sync-test",
            displayName: "Mac Sync",
            trustStore: PairingTrustStore(directoryURL: macDir, enableSystemKeychain: false),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir
        )
        defer { macNode.stopAll() }

        final class MacSyncCollector: @unchecked Sendable {
            private let lock = NSLock()
            var matchUpdates: [Bool] = []
            var negReplies: [LANVidSessionNegotiation] = []
            var refreshAudioDeviceRequests: Int = 0
            func record(_ env: ControlEnvelope) {
                lock.withLock {
                    switch env {
                    case .updatePreviewMatchRecording(let m): matchUpdates.append(m)
                    case .negotiateLANVidSession(let n): negReplies.append(n)
                    case .requestRefreshAudioDevices: refreshAudioDeviceRequests += 1
                    default: break
                    }
                }
            }
            var latestMatchUpdate: Bool? { lock.withLock { matchUpdates.last } }
            var latestNeg: LANVidSessionNegotiation? { lock.withLock { negReplies.last } }
            var refreshRequests: Int { lock.withLock { refreshAudioDeviceRequests } }
        }
        let collector = MacSyncCollector()
        macNode.onControlMessageReceived = { env in collector.record(env) }

        try await macNode.connectWithPIN(host: "127.0.0.1", port: iosPort, sixDigitPIN: pin)
        try await waitUntil { controller.isConnected }

        controller.selectResolution(.r1080p)
        controller.selectFPS(60)
        controller.selectCodec(.hevc)

        let macReceiver = LANVidReceiverEngine(requestedPreset: .p1080Detailed)
        try macReceiver.start(
            configuration: LANVidReceiverConfiguration(
                bindIP: "127.0.0.1",
                bindPort: 0,
                enableDiscovery: false,
                deviceName: "MacSyncRX",
                adaptiveWiFiJitter: false
            )
        )
        defer { macReceiver.stop() }

        let manualLatency = PreviewLatencyConfig(mode: .manual, manualMilliseconds: 75)
        macNode.activeSession?.sendControl(
            .negotiateLANVidSession(
                LANVidSessionNegotiation(
                    streamID: "paired.primary",
                    senderUDPPort: 0,
                    receiverUDPPort: macReceiver.localPort,
                    preset: .p2160_4K,
                    codec: .hevc,
                    candidateHosts: ["127.0.0.1"],
                    adaptiveWiFiJitter: true,
                    previewMatchesRecordingQuality: true,
                    recordingResolution: .r1080p,
                    recordingFPS: 60,
                    recordingBitrateMbps: controller.captureParameters.targetBitrateMbps,
                    latencyConfig: manualLatency
                )
            )
        )

        try await waitUntil {
            controller.pairedLANVidActive && collector.latestNeg != nil
        }

        // Verify clamped preset, zero adaptive quality, match-recording overrides & latency sync
        XCTAssertEqual(controller.pairedPreviewPreset, .p1080Detailed, "4K preset must clamp to 1080p recording resolution")
        XCTAssertTrue(controller.previewMatchesRecordingQuality)
        XCTAssertEqual(controller.previewLatencyConfig, manualLatency)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.adaptiveQuality, false)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.matchRecordingExactProfile, true)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.overrideWidth, 1920)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.overrideHeight, 1080)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.overrideFPS, 60.0)
        XCTAssertEqual(
            controller.pairedLANVidConfiguration?.overrideBitrateKbps,
            UInt32(max(500, controller.captureParameters.targetBitrateMbps * 1000))
        )
        XCTAssertEqual(controller.pairedLANVidSender?.matchRecordingExactProfile, true)

        let snapshot = controller.makeCurrentStateSnapshot()
        XCTAssertTrue(snapshot.previewMatchesRecordingQuality)
        XCTAssertEqual(snapshot.previewLatencyConfig, manualLatency)

        // Verify .updateEffectivePreviewPreset does NOT auto-downgrade sender preset
        controller.handleInboundControlEnvelope(.updateEffectivePreviewPreset(.p480Light))
        XCTAssertEqual(controller.pairedPreviewPreset, .p1080Detailed)
        XCTAssertEqual(controller.pairedLANVidSender?.activePreset, .p1080Detailed)

        // Verify .updatePreviewMatchRecording + .updatePreviewLatencyConfig + resolution clamping
        controller.handleInboundControlEnvelope(.updatePreviewMatchRecording(false))
        XCTAssertFalse(controller.previewMatchesRecordingQuality)
        XCTAssertEqual(controller.pairedLANVidSender?.matchRecordingExactProfile, false)

        let autoLatency = PreviewLatencyConfig(mode: .auto, manualMilliseconds: 40)
        controller.handleInboundControlEnvelope(.updatePreviewLatencyConfig(autoLatency))
        XCTAssertEqual(controller.previewLatencyConfig, autoLatency)

        controller.handleInboundControlEnvelope(.updatePreviewMatchRecording(true))
        XCTAssertTrue(controller.previewMatchesRecordingQuality)
        XCTAssertEqual(controller.pairedLANVidSender?.matchRecordingExactProfile, true)

        controller.setPreviewMatchesRecordingQuality(false)
        try await waitUntil { collector.latestMatchUpdate == false }

        controller.selectResolution(.r720p)
        XCTAssertEqual(controller.pairedPreviewPreset, .p720Smooth)

        controller.selectCodec(.h264)
        XCTAssertEqual(controller.pairedLANVidConfiguration?.adaptiveQuality, false)

        // Verify explicit preferredDeviceID selection in Remote Mixer + foreground recovery helper
        let twoChDev = AudioDeviceDescriptor.makeWithChannelCount(
            id: "usb.2ch",
            name: "Desk 2i2",
            channelCount: 2
        )
        let fourChDev = AudioDeviceDescriptor.makeWithChannelCount(
            id: "usb.4ch",
            name: "Studio 4-Pre",
            channelCount: 4
        )
        controller.handleInboundControlEnvelope(
            .updateMixerState(
                MixerState(
                    sources: [],
                    availableInputDevices: [.defaultIPhoneMicrophone, twoChDev, fourChDev]
                )
            )
        )
        controller.addRemoteMixerSource(preferredDeviceID: "usb.4ch")
        controller.addRemoteMixerSource(preferredDeviceID: "usb.2ch")
        XCTAssertEqual(controller.mixerState.sources.map(\.deviceID), ["usb.4ch", "usb.2ch"])
        XCTAssertEqual(controller.mixerState.sources.map(\.deviceName), ["Studio 4-Pre", "Desk 2i2"])

        controller.refreshRemoteMixerAudioDevices()
        try await waitUntil { collector.refreshRequests >= 1 }

        await controller.refreshNetworkAndHardwareOnForeground()
        XCTAssertNotNil(controller.advertiser.listeningPort)
    }
}

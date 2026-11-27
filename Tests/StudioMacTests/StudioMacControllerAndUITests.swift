import XCTest
import AppKit
import CoreMedia
import CoreVideo
@testable import StudioCore
@testable import StudioLANVid
@testable import StudioMedia
@testable import StudioMacUI

@MainActor
final class StudioMacControllerAndUITests: XCTestCase {

    private var tempDir: URL!
    private var suiteName: String!
    private var testDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let id = UUID().uuidString
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMacTests_\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "com.pashamac.iphonestudio.mactests.\(id)"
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
        storageSubfolder: String = "AppSupport",
        saveSubfolder: String = "SaveMovies",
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

    // MARK: - 1. Independent Mac Language Persistence (`EN` default, `UK`, `RU`) & Peer Sync Isolation

    func testLanguageDefaultPersistenceAndImmunityToPeerStateSnapshots() {
        let controller = makeController()
        defer { controller.shutdown() }

        // Default language MUST be English (`en`) per Section 10.6
        XCTAssertEqual(controller.currentLanguage, .en)
        XCTAssertEqual(controller.tr(.panelCaptureTitle), "Capture")
        XCTAssertEqual(controller.tr(.previewBitrateUnavailable), "Unavailable")

        // Switch to Ukrainian (`uk`) and verify UI translation & UserDefaults persistence
        controller.setLanguage(.uk)
        XCTAssertEqual(controller.currentLanguage, .uk)
        XCTAssertEqual(controller.tr(.panelCaptureTitle), "Зйомка")
        XCTAssertEqual(controller.tr(.previewBitrateUnavailable), "Недоступно")

        // Switch to Russian (`ru`) and verify persistence across a fresh MacStudioController instance
        controller.setLanguage(.ru)
        XCTAssertEqual(controller.tr(.mixerKeepSpeechToggle), "Оставить речь")

        let reloadedController = makeController()
        defer { reloadedController.shutdown() }
        XCTAssertEqual(reloadedController.currentLanguage, .ru, "Selected Mac language must persist independently across restarts")
        XCTAssertEqual(reloadedController.macDeviceID, controller.macDeviceID, "Persistent Mac deviceID must remain stable")

        // Inbound peer state snapshot from iPhone MUST NEVER overwrite Mac's selected language or Mac's local save folder!
        let localSavePath = reloadedController.saveOptions.macSaveFolderPath
        let remoteSnap = PeerDeviceStateSnapshot(
            deviceID: "iphone-pro-01",
            displayName: "Cinema iPhone",
            capabilityMatrix: .defaultIPhoneProMatrix(sourceID: "iphone-pro-01"),
            captureParameters: CaptureParameters(
                lensID: "back.ultrawide.0_5x",
                resolution: .r2160p,
                fps: 60,
                codec: .hevc,
                targetBitrateMbps: 65,
                orientation: .portrait,
                cameraZoomFactor: 1.5
            ),
            previewPreset: .p720Smooth,
            publicLANVidConfig: PublicLANVidBroadcastConfig(
                isEnabled: true,
                preset: .p1080Detailed,
                codec: .hevc,
                targetHost: "192.168.1.50",
                targetPort: 5000,
                activeClientCount: 2
            ),
            cropRect: NormalizedCropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5),
            saveOptions: RecordingSaveOptions(
                destination: .iPhonePhotos,
                customFileNamePrefix: "RemoteScene",
                macSaveFolderPath: "/var/mobile/Containers/Data/Application/FakeIOSPath/Documents"
            )
        )
        reloadedController.handleInboundControlEnvelope(.stateSnapshot(remoteSnap))

        XCTAssertEqual(reloadedController.currentLanguage, .ru, "Peer state snapshot must NEVER overwrite Mac language")
        XCTAssertEqual(reloadedController.saveOptions.macSaveFolderPath, localSavePath, "Mac local save folder path must not be clobbered by iOS container path")
        XCTAssertEqual(reloadedController.saveOptions.destination, .iPhonePhotos)
        XCTAssertEqual(reloadedController.saveOptions.customFileNamePrefix, "RemoteScene")
        XCTAssertEqual(reloadedController.captureParameters.lensID, "back.ultrawide.0_5x")
        XCTAssertEqual(reloadedController.captureParameters.resolution, .r2160p)
        XCTAssertEqual(reloadedController.captureParameters.fps, 60)
        XCTAssertEqual(reloadedController.captureParameters.codec, .hevc)
        XCTAssertEqual(reloadedController.previewPreset, .p720Smooth)
        XCTAssertTrue(reloadedController.remotePublicLANVidConfig.isEnabled)
    }

    // MARK: - 2. Metronome Enter-Only BPM Commit, 1–8 Beats, Arbitrary Beat Accents & 9 Sounds

    func testMetronomeEnterOnlyBPMCommitBeatAccentsResetAndNineSounds() {
        let controller = makeController()
        defer { controller.shutdown() }

        XCTAssertEqual(controller.metronomeConfig.activeBPM, 120)
        XCTAssertEqual(controller.metronomeEngine.configuration.activeBPM, 120)

        // Typing "148" into draft text field WITHOUT pressing Enter MUST leave activeBPM at 120!
        controller.metronomeBPMDraftText = "148"
        XCTAssertEqual(controller.metronomeConfig.activeBPM, 120, "Typing without Enter must NOT change activeBPM")
        XCTAssertEqual(controller.metronomeEngine.configuration.activeBPM, 120)
        XCTAssertEqual(controller.metronomeBPMDraftText, "148")

        // Pressing Enter commits 148 BPM to both UI state and StudioMetronomeEngine!
        XCTAssertTrue(controller.commitMetronomeBPMOnEnter())
        XCTAssertEqual(controller.metronomeConfig.activeBPM, 148)
        XCTAssertEqual(controller.metronomeEngine.configuration.activeBPM, 148)

        // Out-of-bounds clamping (1...999) & invalid text rejection on Enter
        controller.metronomeBPMDraftText = "2500"
        XCTAssertTrue(controller.commitMetronomeBPMOnEnter())
        XCTAssertEqual(controller.metronomeConfig.activeBPM, 999)

        controller.metronomeBPMDraftText = "0"
        XCTAssertTrue(controller.commitMetronomeBPMOnEnter())
        XCTAssertEqual(controller.metronomeConfig.activeBPM, 1)

        controller.metronomeBPMDraftText = "not_a_number"
        XCTAssertFalse(controller.commitMetronomeBPMOnEnter())
        XCTAssertEqual(controller.metronomeConfig.activeBPM, 1)
        XCTAssertEqual(controller.metronomeBPMDraftText, "1")

        // Beats 1..8, arbitrary accent bitmask & Reset All Accents
        controller.setMetronomeBeatsPerBar(7)
        XCTAssertEqual(controller.metronomeConfig.beatsPerBar, 7)
        XCTAssertEqual(controller.metronomeConfig.accentedBeats.count, 7)

        controller.resetAllMetronomeAccents()
        XCTAssertEqual(controller.metronomeConfig.accentedBeats, Array(repeating: false, count: 7))

        controller.toggleMetronomeBeatAccent(indexZeroBased: 0)
        controller.toggleMetronomeBeatAccent(indexZeroBased: 2)
        controller.toggleMetronomeBeatAccent(indexZeroBased: 5)
        XCTAssertEqual(controller.metronomeConfig.accentedBeats, [true, false, true, false, false, true, false])

        controller.resetAllMetronomeAccents()
        XCTAssertTrue(controller.metronomeConfig.accentedBeats.allSatisfy { !$0 })

        // Verify all 9 sounds & volume/mix toggles propagate to engine
        for sound in MetronomeSound.allCases {
            controller.setMetronomeSound(sound)
            XCTAssertEqual(controller.metronomeEngine.configuration.sound, sound)
            XCTAssertFalse(sound.localizedName(using: controller.l10n).isEmpty)
        }
        controller.setMetronomeVolume(0.65)
        controller.setMetronomeRecordInMasterMix(true)
        controller.setMetronomeRunning(true)
        XCTAssertTrue(controller.metronomeEngine.configuration.isRunning)
        XCTAssertTrue(controller.metronomeEngine.configuration.recordInMasterMix)
        XCTAssertEqual(controller.metronomeEngine.configuration.volume, 0.65, accuracy: 1e-5)
    }

    // MARK: - 3. Aspect-Locked Crop Marquee, Double-Click Point Zoom, Minimap Visibility Rule (`isCropped` ONLY) & 4-Corner Snapping

    func testInteractiveCropMarqueeDoubleClickEscapeResetMinimapVisibilityAndFourCornerSnapping() throws {
        let controller = makeController()
        defer { controller.shutdown() }

        // Inject a 4-quadrant color test frame (Top-Left=Red, Top-Right=Green, Bottom-Left=Blue, Bottom-Right=Yellow)
        let colorPB = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
        controller.injectSyntheticCameraFrame(colorPB, presentationTime: CMTime(value: 0, timescale: 30))

        // 1. Uncropped full frame -> Minimap MUST NOT be visible (Section 9.10)
        XCTAssertEqual(controller.cropRect, .fullFrame)
        XCTAssertFalse(controller.isMinimapVisible, "Minimap must NEVER be visible when uncropped")
        XCTAssertEqual(controller.currentCroppedMonitorCGImage?.width, 1280)
        XCTAssertEqual(controller.currentCroppedMonitorCGImage?.height, 720)

        // 2. Mouse drag marquee selection with asymmetric drag vector -> MUST preserve source aspect ratio (normalized width == height)
        controller.applyViewportMarqueeCrop(
            start: CGPoint(x: 0.55, y: 0.55),
            current: CGPoint(x: 0.95, y: 0.72) // dx = 0.40, dy = 0.17 -> span = 0.40
        )
        XCTAssertTrue(controller.cropRect.isCropped)
        XCTAssertTrue(controller.isMinimapVisible, "Minimap MUST appear immediately when cropped")
        XCTAssertEqual(controller.cropRect.width, controller.cropRect.height, accuracy: 1e-9, "Aspect ratio must be locked")
        XCTAssertEqual(controller.cropRect.width, 0.40, accuracy: 1e-6)

        // Verify cropped monitor CGImage dimensions match 40% of 1280x720 = 512x288 (exact 16:9!)
        let croppedCG = try XCTUnwrap(controller.currentCroppedMonitorCGImage)
        XCTAssertEqual(croppedCG.width, 512)
        XCTAssertEqual(croppedCG.height, 288)

        // 3. Reset via `resetCrop()` (Escape / Reset button) -> Minimap disappears immediately!
        controller.resetCrop()
        XCTAssertFalse(controller.cropRect.isCropped)
        XCTAssertFalse(controller.isMinimapVisible, "Minimap must hide immediately when crop resets to full frame")

        // 4. Double-click point zoom at Top-Right quadrant (0.75, 0.25) -> zooms 2x centered on (0.75, 0.25)
        controller.doubleClickZoom(atViewportNormalizedPoint: CGPoint(x: 0.75, y: 0.25), factor: 2.0)
        XCTAssertTrue(controller.isMinimapVisible)
        XCTAssertEqual(controller.cropRect.width, 0.50, accuracy: 1e-6)
        XCTAssertEqual(controller.cropRect.x, 0.50, accuracy: 1e-6)
        XCTAssertEqual(controller.cropRect.y, 0.00, accuracy: 1e-6)

        // Pan & +/- step zoom buttons
        controller.zoomCropIn(stepFactor: 1.25) // 0.50 / 1.25 = 0.40
        XCTAssertEqual(controller.cropRect.width, 0.40, accuracy: 1e-6)
        controller.panCrop(deltaX: -0.20, deltaY: 0.35)
        XCTAssertGreaterThanOrEqual(controller.cropRect.x, 0.0)
        XCTAssertLessThanOrEqual(controller.cropRect.y + controller.cropRect.height, 1.0)
        controller.zoomCropOut(stepFactor: 10.0) // Large step out clamps cleanly back to fullFrame
        XCTAssertEqual(controller.cropRect, .fullFrame)
        XCTAssertFalse(controller.isMinimapVisible)

        // 5. Minimap 4-Corner Magnetic Snapping & Edge Resize Clamping (140...360 pt) + Persistence
        let container = CGSize(width: 1000, height: 600)
        controller.snapMinimap(forDropPoint: CGPoint(x: 120, y: 80), in: container)
        XCTAssertEqual(controller.minimapLayout.pinnedCorner, .topLeading)

        controller.snapMinimap(forDropPoint: CGPoint(x: 880, y: 90), in: container)
        XCTAssertEqual(controller.minimapLayout.pinnedCorner, .topTrailing)

        controller.snapMinimap(forDropPoint: CGPoint(x: 90, y: 510), in: container)
        XCTAssertEqual(controller.minimapLayout.pinnedCorner, .bottomLeading)

        controller.snapMinimap(forDropPoint: CGPoint(x: 890, y: 520), in: container)
        XCTAssertEqual(controller.minimapLayout.pinnedCorner, .bottomTrailing)

        controller.resizeMinimap(toWidth: 60.0)
        XCTAssertEqual(controller.minimapLayout.widthPoints, MinimapLayoutState.minWidthPoints, accuracy: 1e-6)
        controller.resizeMinimap(toWidth: 920.0)
        XCTAssertEqual(controller.minimapLayout.widthPoints, MinimapLayoutState.maxWidthPoints, accuracy: 1e-6)
        controller.resizeMinimap(toWidth: 275.0)
        controller.snapMinimap(to: .topLeading)

        let reloaded = makeController()
        defer { reloaded.shutdown() }
        XCTAssertEqual(reloaded.minimapLayout.pinnedCorner, .topLeading)
        XCTAssertEqual(reloaded.minimapLayout.widthPoints, 275.0, accuracy: 1e-6)
    }

    // MARK: - 4. Named Shooting Setups, Full State Restoration & Ghost Frame («Призрак кадра») Lifecycle

    func testNamedSetupsFullStateRestorationAndGhostFrameCaptureOverlayLifecycle() throws {
        let controller = makeController()
        defer { controller.shutdown() }

        // Configure rich studio state for Setup A ("Interview Close-Up")
        controller.setPreviewPreset(.p720Smooth)
        controller.setCaptureResolution(.r720p)
        controller.setTargetBitrateMbps(16)
        controller.setCameraZoomFactor(2.2)
        controller.doubleClickZoom(atViewportNormalizedPoint: CGPoint(x: 0.35, y: 0.45), factor: 2.0)

        let fourChDevice = AudioDeviceDescriptor.makeWithChannelCount(
            id: "mac.studio.4ch",
            name: "Studio 4Ch Interface",
            channelCount: 4,
            systemChannelNames: ["Host Mic", "Guest Mic", "Boom L", "Boom R"]
        )
        var customMixer = controller.mixerState
        customMixer.availableInputDevices.append(fourChDevice)
        customMixer.sources = [
            MixerSourceChannel(
                deviceID: fourChDevice.id,
                deviceName: fourChDevice.name,
                inputSelection: fourChDevice.stereoInputs[1], // Overlapping stereo pair 2–3!
                volume: 1.15,
                panOrBalance: -0.25,
                delayMilliseconds: -45,
                isMuted: false,
                isSoloed: true,
                keepSpeechEnabled: true
            )
        ]
        customMixer.masterSampleRate = .hz44100
        customMixer.masterAudioFormat = .pcm24
        controller.mixerEngine.applyRemoteOrSetupMixerState(customMixer)

        controller.setCustomFileNamePrefix("InterviewCamA")
        controller.setSaveSeparateSourceStems(true)
        controller.setKeepFullFrameWhenCropped(true)

        let setupA = controller.createNewSetup(name: "Interview Close-Up")
        XCTAssertEqual(controller.activeSetupID, setupA.id)

        // Inject live camera frame and capture Ghost Frame («Призрак кадра») for Setup A
        let framePB = try SDRRec709Pipeline.makeColorQuadrantRec709Frame(width: 1280, height: 720)
        controller.injectSyntheticCameraFrame(framePB, presentationTime: CMTime(value: 1, timescale: 30))

        XCTAssertTrue(controller.captureReferenceFrameForActiveSetup())
        let updatedSetupA = try XCTUnwrap(controller.activeSetup)
        XCTAssertNotNil(updatedSetupA.referenceGhostImagePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(updatedSetupA.referenceGhostImagePath)))
        XCTAssertTrue(updatedSetupA.ghostOverlayEnabled)
        XCTAssertNotNil(controller.activeGhostFrameCGImage)

        controller.setGhostOverlayOpacity(0.68)
        XCTAssertEqual(controller.activeSetup?.ghostOverlayOpacity ?? 0, 0.68, accuracy: 1e-5)

        // Create Setup B ("Wide Master") with completely different settings
        controller.resetCrop()
        controller.setPreviewPreset(.p2160_4K)
        controller.setCompactH264AACMode(true)
        controller.setCustomFileNamePrefix("WideMaster")
        let setupB = controller.createNewSetup(name: "Wide Master")
        XCTAssertEqual(controller.activeSetupID, setupB.id)
        XCTAssertNil(controller.activeGhostFrameCGImage)
        XCTAssertFalse(controller.cropRect.isCropped)
        XCTAssertEqual(controller.mixerState.masterAudioFormat, .aac160k, "Compact mode must lock AAC 160 kbps")

        // Switch back to Setup A and verify every parameter + Ghost Frame restores accurately!
        controller.activateSetup(id: setupA.id)
        XCTAssertEqual(controller.activeSetupID, setupA.id)
        XCTAssertEqual(controller.previewPreset, .p720Smooth)
        XCTAssertTrue(controller.cropRect.isCropped)
        XCTAssertEqual(controller.saveOptions.customFileNamePrefix, "InterviewCamA")
        XCTAssertTrue(controller.saveOptions.saveSeparateSourceStems48k24bit)
        XCTAssertTrue(controller.saveOptions.keepFullFrameWhenCropped)
        XCTAssertEqual(controller.mixerState.masterSampleRate, .hz44100)
        XCTAssertEqual(controller.mixerState.masterAudioFormat, .pcm24)
        XCTAssertEqual(controller.mixerState.sources.first?.delayMilliseconds, -45)
        XCTAssertEqual(controller.mixerState.sources.first?.keepSpeechEnabled, true)
        XCTAssertNotNil(controller.activeGhostFrameCGImage)
        XCTAssertEqual(controller.activeSetup?.ghostOverlayOpacity ?? 0, 0.68, accuracy: 1e-5)

        // Clear Ghost Frame & Delete Setup B with confirmation workflow
        controller.clearActiveSetupGhostFrame()
        XCTAssertNil(controller.activeGhostFrameCGImage)
        XCTAssertFalse(controller.activeSetup?.ghostOverlayEnabled ?? true)

        controller.requestDeleteSetup(setupB)
        XCTAssertEqual(controller.setupPendingDeleteConfirmation?.id, setupB.id)
        controller.confirmDeleteSetup()
        XCTAssertEqual(controller.setups.count, 1)
    }

    // MARK: - 5. Mixer Source Card Mutations (`+` / `×`, Mono vs Overlapping Stereo Meters, Red Mute, Yellow Solo, Delay Clamping)

    func testMixerSourceCardOperationsMetersDelayClampingAndCompactModeLock() {
        let controller = makeController()
        defer { controller.shutdown() }

        let initialCount = controller.mixerState.sources.count
        let added = controller.addAudioSource(deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id)
        XCTAssertEqual(controller.mixerState.sources.count, initialCount + 1)
        XCTAssertEqual(added.deviceID, AudioDeviceDescriptor.defaultIPhoneMicrophone.id)

        // Delay clamping strictly within -150 ... +150 ms
        controller.setSourceDelayMilliseconds(sourceID: added.id, delayMs: -999)
        XCTAssertEqual(controller.mixerState.sources.first(where: { $0.id == added.id })?.delayMilliseconds, -150)
        controller.setSourceDelayMilliseconds(sourceID: added.id, delayMs: 420)
        XCTAssertEqual(controller.mixerState.sources.first(where: { $0.id == added.id })?.delayMilliseconds, 150)
        controller.setSourceDelayMilliseconds(sourceID: added.id, delayMs: 37)
        XCTAssertEqual(controller.mixerState.sources.first(where: { $0.id == added.id })?.delayMilliseconds, 37)

        // Pan / Balance + Center Reset, Mute, Solo, Keep Speech, Expand inside card
        controller.setSourcePanOrBalance(sourceID: added.id, value: -0.72)
        XCTAssertEqual(controller.mixerState.sources.first(where: { $0.id == added.id })?.panOrBalance ?? 0, -0.72, accuracy: 1e-6)
        controller.resetSourcePanToCenter(sourceID: added.id)
        XCTAssertEqual(controller.mixerState.sources.first(where: { $0.id == added.id })?.panOrBalance ?? 1, 0.0, accuracy: 1e-6)

        controller.toggleSourceMute(sourceID: added.id)
        controller.toggleSourceSolo(sourceID: added.id)
        controller.setSourceKeepSpeech(sourceID: added.id, enabled: true)
        controller.toggleSourceExpandedInInspector(sourceID: added.id)

        let mutated = controller.mixerState.sources.first(where: { $0.id == added.id })
        XCTAssertEqual(mutated?.isMuted, true)
        XCTAssertEqual(mutated?.isSoloed, true)
        XCTAssertEqual(mutated?.keepSpeechEnabled, true)
        XCTAssertEqual(mutated?.isExpandedInInspector, true)

        // Remove source (`×` button)
        controller.removeAudioSource(id: added.id)
        XCTAssertFalse(controller.mixerState.sources.contains(where: { $0.id == added.id }))
    }

    // MARK: - 6. Preview Preset Capping & Clamping, Match Recording Quality, Latency Config, Auto-Rotate & Zero-Copy IOSurface Bridge

    func testPreviewCappingClampingMatchRecordingLatencyAutoRotateExplicitAudioSourceAndIOSurfaceBridge() throws {
        let controller = makeController()
        defer { controller.shutdown() }

        // 1. Default 1080p recording resolution caps allowed preview presets to <= 1080p
        XCTAssertEqual(controller.captureParameters.resolution, .r1080p)
        XCTAssertEqual(controller.allowedPreviewPresets, [.p480Light, .p720Smooth, .p1080Detailed])

        // Dropping recording resolution to 720p caps presets & automatically clamps previewPreset!
        controller.setPreviewPreset(.p1080Detailed)
        XCTAssertEqual(controller.previewPreset, .p1080Detailed)
        controller.setCaptureResolution(.r720p)
        XCTAssertEqual(controller.allowedPreviewPresets, [.p480Light, .p720Smooth])
        XCTAssertEqual(controller.previewPreset, .p720Smooth)

        // Dropping recording resolution to 480p caps presets to [480p Light] & clamps previewPreset!
        controller.setCaptureResolution(.r480p)
        XCTAssertEqual(controller.allowedPreviewPresets, [.p480Light])
        XCTAssertEqual(controller.previewPreset, .p480Light)

        // Trying to set a higher previewPreset than recording resolution clamps cleanly
        controller.setPreviewPreset(.p2160_4K)
        XCTAssertEqual(controller.previewPreset, .p480Light)

        // Switching to a 4K-capable iPhone capability matrix unlocks all 5 presets
        let remote4KSnap = PeerDeviceStateSnapshot(
            deviceID: "iphone-4k-cap",
            displayName: "4K iPhone",
            capabilityMatrix: .defaultIPhoneProMatrix(sourceID: "iphone-4k-cap"),
            captureParameters: CaptureParameters(resolution: .r2160p, fps: 60, codec: .hevc, targetBitrateMbps: 55),
            previewPreset: .p1440_2K
        )
        controller.handleInboundControlEnvelope(.stateSnapshot(remote4KSnap))
        XCTAssertEqual(controller.allowedPreviewPresets, PreviewPreset.allCases)
        XCTAssertEqual(controller.previewPreset, .p1440_2K)

        // 2. Match Recording Quality & Manual/Auto Latency Buffer Config
        XCTAssertFalse(controller.previewMatchesRecordingQuality)
        controller.setPreviewMatchesRecordingQuality(true)
        XCTAssertTrue(controller.previewMatchesRecordingQuality)

        XCTAssertEqual(controller.previewLatencyConfig.mode, .auto)
        controller.setPreviewLatencyMode(.manual)
        XCTAssertEqual(controller.previewLatencyConfig.mode, .manual)
        controller.setPreviewManualLatencyMs(65)
        XCTAssertEqual(controller.previewLatencyConfig.manualMilliseconds, 65)
        controller.setPreviewManualLatencyMs(1)
        XCTAssertEqual(controller.previewLatencyConfig.manualMilliseconds, PreviewLatencyConfig.minManualMilliseconds)
        controller.setPreviewManualLatencyMs(999)
        XCTAssertEqual(controller.previewLatencyConfig.manualMilliseconds, PreviewLatencyConfig.maxManualMilliseconds)

        // 3. Auto-Rotate with iPhone toggle & manual orientation override
        controller.setAutoRotateOrientation(false)
        XCTAssertFalse(controller.captureParameters.autoRotateOrientation)
        controller.setAutoRotateOrientation(true)
        XCTAssertTrue(controller.captureParameters.autoRotateOrientation)
        controller.setCaptureOrientation(.portrait)
        XCTAssertEqual(controller.captureParameters.orientation, .portrait)
        XCTAssertFalse(controller.captureParameters.autoRotateOrientation, "Manual orientation switch must disable autoRotateOrientation")

        // 4. Explicit device selection via `addAudioSource(deviceID:)`
        let customDev = AudioDeviceDescriptor.makeWithChannelCount(
            id: "usb.studio.2ch",
            name: "USB Studio Preamp",
            channelCount: 2
        )
        var st = controller.mixerState
        st.availableInputDevices.append(customDev)
        controller.mixerEngine.applyRemoteOrSetupMixerState(st)

        let added = controller.addAudioSource(deviceID: customDev.id)
        XCTAssertEqual(added.deviceID, customDev.id)
        XCTAssertEqual(added.deviceName, customDev.name)
        XCTAssertTrue(controller.mixerState.sources.contains(where: { $0.id == added.id && $0.deviceID == customDev.id }))

        // 5. MacMonitorRenderBridge + FlippedLayerHostNSView zero-copy IOSurface attachment & top-left crop mapping
        let hostView = FlippedLayerHostNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        XCTAssertTrue(hostView.isFlipped)
        let layer = try XCTUnwrap(hostView.layer)
        XCTAssertTrue(layer.isGeometryFlipped)

        let bgraPool = try XCTUnwrap(LANVidPixelBufferHelpers.makePixelBufferPool(width: 128, height: 72, pixelFormat: kCVPixelFormatType_32BGRA))
        var pbOut: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, bgraPool, &pbOut), kCVReturnSuccess)
        let bgraPB = try XCTUnwrap(pbOut)

        let crop = NormalizedCropRect(x: 0.25, y: 0.125, width: 0.5, height: 0.5)
        controller.monitorRenderBridge.attach(layer: layer, cropRect: .fullFrame)
        controller.monitorRenderBridge.enqueuePixelBuffer(bgraPB, cropRect: crop)
        XCTAssertTrue(controller.monitorRenderBridge.hasActiveSurface)
        XCTAssertNotNil(layer.contents)
        XCTAssertEqual(layer.contentsRect.origin.x, 0.25, accuracy: 1e-6)
        XCTAssertEqual(layer.contentsRect.origin.y, 0.125, accuracy: 1e-6)
        XCTAssertEqual(layer.contentsRect.width, 0.5, accuracy: 1e-6)
        XCTAssertEqual(layer.contentsRect.height, 0.5, accuracy: 1e-6)

        controller.monitorRenderBridge.clear()
        XCTAssertFalse(controller.monitorRenderBridge.hasActiveSurface)
        XCTAssertNil(layer.contents)
    }
}

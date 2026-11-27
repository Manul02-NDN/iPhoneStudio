import XCTest
import CoreGraphics
@testable import StudioCore

final class StudioCoreDomainAndLocalizationTests: XCTestCase {

    // MARK: - 1. EN / UK / RU Localization Completeness & Per-Device Persistence

    func testDefaultEnglishAndZeroMissingKeysAcrossAllThreeLanguages() {
        let suiteName = "com.pashamac.test.l10n.\(UUID().uuidString)"
        guard let isolatedDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let manager = LocalizationManager(userDefaults: isolatedDefaults)
        XCTAssertEqual(manager.language, .en, "Default language MUST be English (.en)")

        // Every single L10nKey MUST exist in EN, UK, and RU catalogs with non-empty text
        for key in L10nKey.allCases {
            let enVal = LocalizationManager.englishCatalog[key]
            let ukVal = LocalizationManager.ukrainianCatalog[key]
            let ruVal = LocalizationManager.russianCatalog[key]

            XCTAssertNotNil(enVal, "Missing English translation for \(key.rawValue)")
            XCTAssertNotNil(ukVal, "Missing Ukrainian translation for \(key.rawValue)")
            XCTAssertNotNil(ruVal, "Missing Russian translation for \(key.rawValue)")

            XCTAssertFalse(enVal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true, "Empty EN for \(key)")
            XCTAssertFalse(ukVal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true, "Empty UK for \(key)")
            XCTAssertFalse(ruVal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true, "Empty RU for \(key)")
        }

        // Verify all 9 Metronome sounds resolve localized names in all 3 languages
        XCTAssertEqual(MetronomeSound.allCases.count, 9)
        for lang in StudioLanguage.allCases {
            manager.language = lang
            var distinctNames = Set<String>()
            for sound in MetronomeSound.allCases {
                let name = sound.localizedName(using: manager)
                XCTAssertFalse(name.isEmpty)
                distinctNames.insert(name)
            }
            XCTAssertEqual(distinctNames.count, 9, "All 9 metronome sounds must have distinct labels in \(lang)")
        }
    }

    func testIndependentMacAndIPhoneLanguagePersistenceUnaffectedByPeerSync() throws {
        let macSuite = "com.pashamac.test.mac.\(UUID().uuidString)"
        let iosSuite = "com.pashamac.test.ios.\(UUID().uuidString)"
        let macDefaults = try XCTUnwrap(UserDefaults(suiteName: macSuite))
        let iosDefaults = try XCTUnwrap(UserDefaults(suiteName: iosSuite))
        defer {
            macDefaults.removePersistentDomain(forName: macSuite)
            iosDefaults.removePersistentDomain(forName: iosSuite)
        }

        let macL10n = LocalizationManager(userDefaults: macDefaults)
        let iosL10n = LocalizationManager(userDefaults: iosDefaults)

        macL10n.language = .uk
        iosL10n.language = .ru

        // Reload managers from their suites
        let macReloaded = LocalizationManager(userDefaults: macDefaults)
        let iosReloaded = LocalizationManager(userDefaults: iosDefaults)
        XCTAssertEqual(macReloaded.language, .uk)
        XCTAssertEqual(iosReloaded.language, .ru)

        // Verify PeerDeviceStateSnapshot JSON wire payload never carries or mutates language
        let snapshot = PeerDeviceStateSnapshot(deviceID: "iphone-1", displayName: "Studio iPhone")
        let jsonString = String(data: try JSONEncoder().encode(snapshot), encoding: .utf8) ?? ""
        XCTAssertFalse(jsonString.contains("selectedLanguage"))
        XCTAssertEqual(macReloaded.tr(.previewBitrateUnavailable), "Недоступно")
        XCTAssertEqual(iosReloaded.tr(.mixerKeepSpeechToggle), "Оставить речь")
    }

    // MARK: - 2. Overlapping Stereo Pairs & Mixer DSP Channel Logic

    func testOverlappingStereoPairsGenerationForMultiChannelAudioDevice() {
        let channelNames = [
            "Mic/Line 1", "Mic/Line 2", "Inst 3", "Inst 4",
            "ADAT 5", "ADAT 6", "ADAT 7", "ADAT 8"
        ]
        let device = AudioDeviceDescriptor.makeWithChannelCount(
            id: "coreaudio.interface.8ch",
            name: "Studio 8Pre Interface",
            channelCount: 8,
            systemChannelNames: channelNames
        )

        XCTAssertEqual(device.monoInputs.count, 8)
        XCTAssertEqual(device.stereoInputs.count, 7, "8-channel device must produce 7 overlapping pairs: 1-2..7-8")

        let expectedPairs: [(Int, Int)] = [
            (1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 8)
        ]
        for (idx, expected) in expectedPairs.enumerated() {
            guard case let .stereoOverlapPair(left, right, label) = device.stereoInputs[idx] else {
                XCTFail("Expected stereoOverlapPair at index \(idx)")
                return
            }
            XCTAssertEqual(left, expected.0)
            XCTAssertEqual(right, expected.1)
            XCTAssertTrue(label.contains("\(expected.0)–\(expected.1)"))
            XCTAssertTrue(label.contains(channelNames[expected.0 - 1]))
            XCTAssertTrue(label.contains(channelNames[expected.1 - 1]))
        }

        // Single-channel iPhone mic should have 1 mono input and 0 stereo pairs
        let monoMic = AudioDeviceDescriptor.defaultIPhoneMicrophone
        XCTAssertEqual(monoMic.monoInputs.count, 1)
        XCTAssertEqual(monoMic.stereoInputs.count, 0)
    }

    func testMixerChannelDelayClampingCenterResetAndMuteSoloTruthTable() {
        var ch1 = MixerSourceChannel(
            deviceID: "iphone.mic",
            deviceName: "iPhone Mic",
            inputSelection: .mono(channelIndex1Based: 1, systemName: "Mic"),
            volume: 1.0,
            panOrBalance: -0.75,
            delayMilliseconds: -250 // Out of bounds -> should clamp to -150
        )
        XCTAssertEqual(ch1.delayMilliseconds, -150)
        ch1.setDelayMilliseconds(210)
        XCTAssertEqual(ch1.delayMilliseconds, 150)
        ch1.setDelayMilliseconds(-42)
        XCTAssertEqual(ch1.delayMilliseconds, -42)

        ch1.resetPanToCenter()
        XCTAssertEqual(ch1.panOrBalance, 0.0, accuracy: 1e-9)

        var ch2 = MixerSourceChannel(
            deviceID: "mac.usb",
            deviceName: "USB Mic",
            inputSelection: .stereoOverlapPair(leftChannel1Based: 1, rightChannel1Based: 2, systemName: "1–2"),
            isSoloed: true
        )

        var mixer = MixerState(sources: [ch1, ch2])
        XCTAssertTrue(mixer.hasAnySoloedChannel)
        XCTAssertFalse(ch1.isAudibleInMix(anyChannelSoloed: mixer.hasAnySoloedChannel))
        XCTAssertTrue(ch2.isAudibleInMix(anyChannelSoloed: mixer.hasAnySoloedChannel))

        // Muting a soloed channel silences it even when soloed
        ch2.isMuted = true
        mixer.updateSource(id: ch2.id) { $0.isMuted = true }
        XCTAssertFalse(ch2.isAudibleInMix(anyChannelSoloed: mixer.hasAnySoloedChannel))
    }

    // MARK: - 3. Bitrate Table, Camera Capability Validation & Preview Presets

    func testBitrateTableAndPreviewPresetsContract() {
        XCTAssertEqual(BitrateTable.availableMbps(codec: .h264, resolution: .r480p, fps: 30), [2, 4, 6, 8])
        XCTAssertEqual(BitrateTable.availableMbps(codec: .hevc, resolution: .r1080p, fps: 60), [15, 25, 40, 55])
        XCTAssertEqual(BitrateTable.availableMbps(codec: .h264, resolution: .r2160p, fps: 120), [90, 140, 200])
        XCTAssertEqual(BitrateTable.availableMbps(codec: .hevc, resolution: .r2160p, fps: 120), [70, 110, 160])

        let presets = PreviewPreset.allCases
        XCTAssertEqual(presets.map(\.displayLabel), [
            "480p Light",
            "720p Smooth",
            "1080p Detailed",
            "1440p 2K",
            "2160p 4K"
        ])
        XCTAssertEqual(PreviewPreset.p480Light.maxFPS, 30)
        XCTAssertEqual(PreviewPreset.p2160_4K.maxFPS, 60)

        // Verify LANVid networkBitrate & public broadcast domain invariants
        let unmeasuredLANVidTelemetry = PreviewTelemetry(
            transportMode: .lanvidPrivate,
            requestedPreset: .p2160_4K,
            effectivePreset: .p1080Detailed,
            networkBitrate: .measuredJpegBitsPerSecond(9_999_999)
        )
        XCTAssertEqual(unmeasuredLANVidTelemetry.networkBitrate, .unavailableForLANVid)
        XCTAssertTrue(unmeasuredLANVidTelemetry.isAutoDowngraded)

        let measuredLANVidTelemetry = PreviewTelemetry(
            transportMode: .lanvidPrivate,
            requestedPreset: .p1080Detailed,
            effectivePreset: .p1080Detailed,
            networkBitrate: .measuredLANVidMbps(12.75)
        )
        XCTAssertEqual(measuredLANVidTelemetry.networkBitrate, .measuredLANVidMbps(12.75))

        let receiverInfo = DiscoveredLANVidReceiverInfo(
            ip: "192.168.1.42",
            port: 5000,
            rttMs: 2,
            name: "Studio Mac",
            os: "macOS",
            simd: "NEON"
        )
        XCTAssertEqual(receiverInfo.id, "192.168.1.42:5000")
        let pubCfg = PublicLANVidBroadcastConfig(
            isEnabled: true,
            preset: .p1080Detailed,
            codec: .hevc,
            targetHost: "192.168.1.42",
            targetPort: 5000,
            activeClientCount: 1,
            discoveredReceivers: [receiverInfo],
            advertisedURLs: ["lanvid://192.168.1.42:5000"]
        )
        XCTAssertEqual(pubCfg.codec, .hevc)
        XCTAssertEqual(pubCfg.targetPort, 5000)
        XCTAssertEqual(pubCfg.discoveredReceivers.first?.simd, "NEON")

        // Verify CameraCapabilityMatrix clamps invalid combinations cleanly
        let macMatrix = CameraCapabilityMatrix.defaultMacFaceTimeMatrix()
        let rawParams = CaptureParameters(
            lensID: "nonexistent.lens",
            resolution: .r2160p, // FaceTime matrix maxes at 1080p
            fps: 120,            // 1080p maxes at 30fps on FaceTime matrix
            codec: .hevc,
            targetBitrateMbps: 999,
            orientation: .portrait,
            cameraZoomFactor: 25.0
        )
        let validated = macMatrix.validatedParameters(rawParams)
        XCTAssertEqual(validated.lensID, PhysicalLens.defaultMacPrimary.id)
        XCTAssertEqual(validated.resolution, .r1080p)
        XCTAssertEqual(validated.fps, 30)
        XCTAssertEqual(validated.targetBitrateMbps, 35)
        XCTAssertEqual(validated.cameraZoomFactor, 4.0)
        XCTAssertEqual(validated.outputDimensions.width, 1080)
        XCTAssertEqual(validated.outputDimensions.height, 1920)
    }

    // MARK: - 4. Crop, Zoom, Keyframe Interpolation & Minimap Snap

    func testNormalizedCropAspectLockZoomPanAndMinimap() throws {
        XCTAssertFalse(NormalizedCropRect.fullFrame.isCropped)

        // Aspect-locked marquee selection
        let marquee = try XCTUnwrap(
            NormalizedCropRect.fromAspectLockedMarquee(
                start: CGPoint(x: 0.20, y: 0.25),
                current: CGPoint(x: 0.60, y: 0.45)
            )
        )
        XCTAssertEqual(marquee.width, 0.40, accuracy: 1e-6)
        XCTAssertEqual(marquee.height, 0.40, accuracy: 1e-6, "Normalized width and height must match to preserve aspect ratio")
        XCTAssertTrue(marquee.isCropped)

        // Double-click zoom near bottom-right corner clamps cleanly within [0, 1]
        let cornerZoom = NormalizedCropRect.fullFrame.zoomIn(around: CGPoint(x: 0.95, y: 0.92), factor: 2.0)
        XCTAssertEqual(cornerZoom.width, 0.50, accuracy: 1e-6)
        XCTAssertEqual(cornerZoom.x + cornerZoom.width, 1.0, accuracy: 1e-6)
        XCTAssertEqual(cornerZoom.y + cornerZoom.height, 1.0, accuracy: 1e-6)

        // Pan clamping & +/- step zoom back to fullFrame
        let panned = cornerZoom.panned(deltaX: -2.0, deltaY: -2.0)
        XCTAssertEqual(panned.x, 0.0, accuracy: 1e-6)
        XCTAssertEqual(panned.y, 0.0, accuracy: 1e-6)

        let zoomedOut = panned.stepZoomOut(stepFactor: 2.5)
        XCTAssertEqual(zoomedOut, .fullFrame)
        XCTAssertFalse(zoomedOut.isCropped)

        // Keyframe interpolation
        let kf0 = CropKeyframe(timeSeconds: 1.0, crop: .fullFrame)
        let kf1 = CropKeyframe(timeSeconds: 3.0, crop: NormalizedCropRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let mid = NormalizedCropRect.interpolate(keyframes: [kf0, kf1], at: 2.0)
        XCTAssertEqual(mid.width, 0.75, accuracy: 1e-3)
        XCTAssertTrue(mid.isCropped)

        // Minimap corner snapping & width bounds
        let container = CGSize(width: 1280, height: 720)
        XCTAssertEqual(MinimapCorner.nearestCorner(for: CGPoint(x: 100, y: 80), in: container), .topLeading)
        XCTAssertEqual(MinimapCorner.nearestCorner(for: CGPoint(x: 1100, y: 90), in: container), .topTrailing)
        XCTAssertEqual(MinimapCorner.nearestCorner(for: CGPoint(x: 120, y: 650), in: container), .bottomLeading)
        XCTAssertEqual(MinimapCorner.nearestCorner(for: CGPoint(x: 1150, y: 620), in: container), .bottomTrailing)

        let layout = MinimapLayoutState(pinnedCorner: .topLeading, widthPoints: 900)
        XCTAssertEqual(layout.widthPoints, MinimapLayoutState.maxWidthPoints)
        XCTAssertEqual(layout.resized(toWidth: 50).widthPoints, MinimapLayoutState.minWidthPoints)
    }

    // MARK: - 5. Metronome Enter-Only Tempo & Built-In NLE Ripple Splice + Undo

    func testMetronomeEnterCommitAndAccentsReset() {
        var metro = MetronomeConfiguration(activeBPM: 120, beatsPerBar: 5)
        XCTAssertEqual(metro.accentedBeats.count, 5)

        // Typing pending text does NOT alter activeBPM until Enter commit!
        metro.pendingBPMText = "168"
        XCTAssertEqual(metro.activeBPM, 120)
        XCTAssertTrue(metro.commitPendingBPMOnEnter())
        XCTAssertEqual(metro.activeBPM, 168)

        // Out-of-range BPM clamps to 1...999
        metro.pendingBPMText = "2500"
        XCTAssertTrue(metro.commitPendingBPMOnEnter())
        XCTAssertEqual(metro.activeBPM, 999)

        metro.toggleAccent(beatIndexZeroBased: 2)
        metro.toggleAccent(beatIndexZeroBased: 4)
        XCTAssertTrue(metro.accentedBeats[2])
        XCTAssertTrue(metro.accentedBeats[4])

        metro.resetAllAccents()
        XCTAssertEqual(metro.accentedBeats, [false, false, false, false, false])
    }

    func testNLERippleCutTrimUndoAndRevertToOriginal() {
        var nle = NLEProjectModel(sourceVideoPath: "/tmp/take.mov", originalDurationSeconds: 20.0)
        XCTAssertEqual(nle.totalEditedDurationSeconds, 20.0, accuracy: 1e-6)

        // 1. Trim Start by 2.0s -> [2.0 .. 20.0] (18.0s)
        XCTAssertTrue(nle.trimStart(at: 2.0))
        XCTAssertEqual(nle.totalEditedDurationSeconds, 18.0, accuracy: 1e-6)
        XCTAssertEqual(nle.editedTimeToSourceTime(0.0), 2.0, accuracy: 1e-6)

        // 2. Trim End at 15.0s on edited timeline -> [2.0 .. 17.0] (15.0s)
        XCTAssertTrue(nle.trimEnd(at: 15.0))
        XCTAssertEqual(nle.totalEditedDurationSeconds, 15.0, accuracy: 1e-6)

        // 3. Cut Middle [4.0 .. 9.0] on edited timeline -> source [2..6] + [11..17] (10.0s ripple spliced!)
        nle.setInPoint(4.0)
        nle.setOutPoint(9.0)
        XCTAssertTrue(nle.cutMiddle())
        XCTAssertEqual(nle.keptSegments.count, 2)
        XCTAssertEqual(nle.totalEditedDurationSeconds, 10.0, accuracy: 1e-6)
        XCTAssertEqual(nle.editedTimeToSourceTime(3.9), 5.9, accuracy: 1e-5)
        XCTAssertEqual(nle.editedTimeToSourceTime(4.1), 11.1, accuracy: 1e-5)

        // 4. Second overlapping Cut Middle [3.0 .. 6.0] spanning across the previous splice!
        // Removes [5..6] from seg0 and [11..13] from seg1 -> leaves [2..5] + [13..17] (7.0s)
        XCTAssertTrue(nle.cutMiddle(from: 3.0, to: 6.0))
        XCTAssertEqual(nle.totalEditedDurationSeconds, 7.0, accuracy: 1e-6)
        XCTAssertEqual(nle.keptSegments[0].startSeconds, 2.0, accuracy: 1e-6)
        XCTAssertEqual(nle.keptSegments[0].endSeconds, 5.0, accuracy: 1e-6)
        XCTAssertEqual(nle.keptSegments[1].startSeconds, 13.0, accuracy: 1e-6)
        XCTAssertEqual(nle.keptSegments[1].endSeconds, 17.0, accuracy: 1e-6)

        // 5. Undo Cut restores previous 10.0s state, then 15.0s state
        XCTAssertTrue(nle.undoCut())
        XCTAssertEqual(nle.totalEditedDurationSeconds, 10.0, accuracy: 1e-6)
        XCTAssertTrue(nle.undoCut())
        XCTAssertEqual(nle.totalEditedDurationSeconds, 15.0, accuracy: 1e-6)

        // 6. Revert to Original restores full [0 .. 20.0] and clears undo history
        nle.revertToOriginal()
        XCTAssertEqual(nle.totalEditedDurationSeconds, 20.0, accuracy: 1e-6)
        XCTAssertFalse(nle.canUndoCut)
    }

    // MARK: - 6. Persistence Stores & Disk Space Threshold Monitor

    func testSetupsGhostFrameIncompleteJournalAndDiskMonitor() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioCoreStoreTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // SetupStore + Ghost Frame
        let setupStore = SetupStore(directoryURL: tempDir)
        let setup = StudioSetup(name: "Talking Head 4K", previewPreset: .p1440_2K)
        setupStore.saveOrUpdate(setup, makeActive: true)
        let savedGhost = try XCTUnwrap(setupStore.saveReferenceGhostImageData(Data([0x89, 0x50, 0x4E, 0x47]), forSetupID: setup.id))
        XCTAssertTrue(savedGhost.ghostOverlayEnabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(savedGhost.referenceGhostImagePath)))

        let reloadedSetupStore = SetupStore(directoryURL: tempDir)
        XCTAssertEqual(reloadedSetupStore.setups.count, 1)
        XCTAssertEqual(reloadedSetupStore.activeSetup?.name, "Talking Head 4K")

        _ = reloadedSetupStore.clearReferenceGhostImage(forSetupID: setup.id)
        XCTAssertNil(reloadedSetupStore.activeSetup?.referenceGhostImagePath)

        // IncompleteTakesJournal Retry / Defer / Delete lifecycle
        let journal = IncompleteTakesJournal(directoryURL: tempDir)
        let partialPath = tempDir.appendingPathComponent("partial.mov.part")
        try Data(repeating: 0xAA, count: 1024).write(to: partialPath)
        let entry = IncompleteTakeEntry(
            takeName: "Take_01",
            sourceDeviceID: "iphone-pro",
            localPartialVideoPath: partialPath.path,
            expectedBytes: 4096,
            transferredBytes: 1024,
            status: .interrupted
        )
        journal.upsert(entry)
        XCTAssertEqual(journal.retryableEntries(forPeerDeviceID: "iphone-pro").count, 1)

        journal.markDeferred(id: entry.id)
        XCTAssertEqual(journal.retryableEntries(forPeerDeviceID: "iphone-pro").count, 0, "Deferred entries must pause auto-retry")

        journal.markRetrying(id: entry.id)
        XCTAssertEqual(journal.retryableEntries(forPeerDeviceID: "iphone-pro").count, 1)

        journal.deleteEntry(id: entry.id, removePartialFiles: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialPath.path))
        XCTAssertTrue(journal.entries.isEmpty)

        // DiskSpaceMonitor real volume query + simulated thresholds
        let realMonitor = DiskSpaceMonitor()
        let realStatus = realMonitor.evaluateStatus(forDirectoryURL: tempDir)
        XCTAssertGreaterThan(realStatus.availableBytes, 0)

        let lowMonitor = DiskSpaceMonitor(warningThresholdBytes: 2_000_000_000, criticalStopThresholdBytes: 500_000_000) { _ in
            1_200_000_000 // 1.2 GB -> warning
        }
        if case .lowSpaceWarning = lowMonitor.evaluateStatus(forDirectoryURL: tempDir) {
            // Expected
        } else {
            XCTFail("Expected lowSpaceWarning")
        }

        let criticalMonitor = DiskSpaceMonitor(warningThresholdBytes: 2_000_000_000, criticalStopThresholdBytes: 500_000_000) { _ in
            300_000_000 // 300 MB -> critical stop
        }
        XCTAssertFalse(criticalMonitor.evaluateStatus(forDirectoryURL: tempDir).canContinueRecording)
    }
}

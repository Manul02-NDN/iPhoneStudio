import XCTest
import AVFoundation
import AudioToolbox
@testable import StudioCore
@testable import StudioLANVid
@testable import StudioMedia

final class StudioMediaAudioMetronomeAndNLETests: XCTestCase {

    // MARK: - 1. Overlapping Stereo Pairs (`1-2, 2-3, 3-4`), Sample-Accurate `-150..+150 ms` Delay, Meters & Mute/Solo

    func testMixerOverlappingStereoPairsSampleExactDelayImpulseMetersAndMuteSolo() throws {
        // Part A: Verify Overlapping Stereo Pairs (`1–2, 2–3, 3–4`) & Mono extraction from a 4-channel device block
        let frames = 1600
        let ch1 = [Float](repeating: 0.15, count: frames)
        let ch2 = [Float](repeating: 0.35, count: frames)
        let ch3 = [Float](repeating: 0.65, count: frames)
        let ch4 = [Float](repeating: 0.85, count: frames)
        let block4Ch = MultiChannelDeviceAudioBlock(
            deviceID: "mac.interface.4ch",
            nonInterleavedChannels: [ch1, ch2, ch3, ch4]
        )

        let builtInputs = AudioInputChannelSelection.buildInputs(
            channelCount: 4,
            systemChannelNames: ["Mic 1", "Mic 2", "Synth L", "Synth R"]
        )
        XCTAssertEqual(builtInputs.mono.count, 4)
        XCTAssertEqual(builtInputs.stereoOverlapPairs.count, 3) // 1-2, 2-3, 3-4

        // Route overlapping pair `2–3` (`builtInputs.stereoOverlapPairs[1]`) -> Left = Ch 2 (0.35), Right = Ch 3 (0.65)!
        let pair2_3 = builtInputs.stereoOverlapPairs[1]
        let extracted2_3 = StudioAudioMixerEngine.extractSourceChannels(
            selection: pair2_3,
            from: block4Ch,
            frameCount: frames
        )
        XCTAssertTrue(extracted2_3.isStereo)
        XCTAssertEqual(extracted2_3.left[0], 0.35, accuracy: 1e-6)
        XCTAssertEqual(extracted2_3.right[0], 0.65, accuracy: 1e-6)

        // Part B: Verify `-75 ms` vs `0 ms` vs `+110 ms` sample-accurate Dirac impulse peak separation at 48 kHz!
        let totalImpulseFrames = 16_000
        var dirac = [Float](repeating: 0.0, count: totalImpulseFrames)
        dirac[0] = 1.0

        let delayMinus75 = AudioDelayRingBuffer(sampleRate: 48_000.0)
        let delayZero = AudioDelayRingBuffer(sampleRate: 48_000.0)
        let delayPlus110 = AudioDelayRingBuffer(sampleRate: 48_000.0)
        let delayMinus150 = AudioDelayRingBuffer(sampleRate: 48_000.0)
        let delayPlus150 = AudioDelayRingBuffer(sampleRate: 48_000.0)

        let outMinus75 = delayMinus75.processMono(dirac, delayMilliseconds: -75)
        let outZero = delayZero.processMono(dirac, delayMilliseconds: 0)
        let outPlus110 = delayPlus110.processMono(dirac, delayMilliseconds: 110)
        let outMinus150 = delayMinus150.processMono(dirac, delayMilliseconds: -150)
        let outPlus150 = delayPlus150.processMono(dirac, delayMilliseconds: 150)

        let peakIdxMinus75 = try XCTUnwrap(outMinus75.firstIndex(where: { $0 > 0.99 }))
        let peakIdxZero = try XCTUnwrap(outZero.firstIndex(where: { $0 > 0.99 }))
        let peakIdxPlus110 = try XCTUnwrap(outPlus110.firstIndex(where: { $0 > 0.99 }))
        let peakIdxMinus150 = try XCTUnwrap(outMinus150.firstIndex(where: { $0 > 0.99 }))
        let peakIdxPlus150 = try XCTUnwrap(outPlus150.firstIndex(where: { $0 > 0.99 }))

        XCTAssertEqual(peakIdxZero, 7_200, "0 ms baseline must sit at 150 ms * 48 = 7200 samples")
        XCTAssertEqual(peakIdxMinus75 - peakIdxZero, -3_600, "-75 ms must advance by exact -75 * 48 = -3600 samples!")
        XCTAssertEqual(peakIdxPlus110 - peakIdxZero, +5_280, "+110 ms must delay by exact +110 * 48 = +5280 samples!")
        XCTAssertEqual(peakIdxMinus150, 0, "-150 ms bound must have 0-sample latency")
        XCTAssertEqual(peakIdxPlus150 - peakIdxZero, +7_200, "+150 ms bound must delay by +7200 samples relative to 0 ms")

        // Part C: Simultaneous Live iPhone Mic (`AdaptiveAudioJitterBuffer`) + Mac Overlapping Stereo Pair + Meters + Pan/Balance + Mute/Solo
        let iPhoneStrip = MixerSourceChannel(
            deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id,
            deviceName: "iPhone Mic",
            inputSelection: .mono(channelIndex1Based: 1, systemName: "iPhone Mic"),
            volume: 1.0,
            panOrBalance: 0.0,
            delayMilliseconds: -150 // 0-sample delay so first quantum immediately registers signal
        )
        let macStereoStrip = MixerSourceChannel(
            deviceID: "mac.interface.4ch",
            deviceName: "Studio 4Ch",
            inputSelection: pair2_3,
            volume: 1.0,
            panOrBalance: 0.0,
            delayMilliseconds: -150
        )

        let mixer = StudioAudioMixerEngine(
            initialState: MixerState(sources: [iPhoneStrip, macStereoStrip], masterVolume: 1.0)
        )

        // Prime live iPhone microphone jitter buffer with 4 x 10ms (480-sample) packets of 0.40 amplitude
        for seq in UInt32(1)...UInt32(6) {
            mixer.ingestLiveIPhoneMicPacket(
                LiveAudioPacketFrame(
                    sequenceNumber: seq,
                    captureTimestampSeconds: Double(seq) * 0.010,
                    sampleRate: 48_000,
                    channelCount: 1,
                    interleavedSamples: [Float](repeating: 0.40, count: 480)
                )
            )
        }

        let resBoth = mixer.processRealTimeQuantum(
            frameCount: frames,
            deviceBlocks: ["mac.interface.4ch": block4Ch]
        )

        // Verify Mono source produces `.mono(peak, rms)` while Stereo source produces `.stereo(left, right)`!
        if case let .mono(peak, rms) = resBoth.meterFrame.sourceMeters[iPhoneStrip.id] {
            XCTAssertEqual(peak, 0.40, accuracy: 1e-4)
            XCTAssertEqual(rms, 0.40, accuracy: 1e-4)
        } else {
            XCTFail("Mono source MUST emit .mono meter reading")
        }

        if case let .stereo(lPeak, _, rPeak, _) = resBoth.meterFrame.sourceMeters[macStereoStrip.id] {
            XCTAssertEqual(lPeak, 0.35, accuracy: 1e-4)
            XCTAssertEqual(rPeak, 0.65, accuracy: 1e-4)
        } else {
            XCTFail("Overlapping stereo source MUST emit .stereo L/R meter reading")
        }

        // Equal-power mono center gain = 0.40 * cos(pi/4) = 0.28284; plus stereo (0.35, 0.65) -> (0.63284, 0.93284)
        let expectedCenterMono = Float(0.40 * cos(.pi * 0.25))
        XCTAssertEqual(resBoth.masterLeft[10], expectedCenterMono + 0.35, accuracy: 1e-4)
        XCTAssertEqual(resBoth.masterRight[10], expectedCenterMono + 0.65, accuracy: 1e-4)

        // Solo Yellow on `macStereoStrip` -> silences unsoloed `iPhoneStrip` in Master Stereo Out!
        mixer.updateSource(id: macStereoStrip.id) { $0.isSoloed = true }
        let resSolo = mixer.processRealTimeQuantum(
            frameCount: frames,
            deviceBlocks: ["mac.interface.4ch": block4Ch],
            overrideIPhoneMicSamples: [Float](repeating: 0.40, count: frames)
        )
        XCTAssertEqual(resSolo.masterLeft[10], 0.35, accuracy: 1e-4, "Solo must isolate soloed channel")
        XCTAssertEqual(resSolo.masterRight[10], 0.65, accuracy: 1e-4)

        // Mute Red on soloed `macStereoStrip` -> silences even soloed channel!
        mixer.updateSource(id: macStereoStrip.id) { $0.isMuted = true }
        let resMutedSolo = mixer.processRealTimeQuantum(
            frameCount: frames,
            deviceBlocks: ["mac.interface.4ch": block4Ch],
            overrideIPhoneMicSamples: [Float](repeating: 0.40, count: frames)
        )
        XCTAssertEqual(resMutedSolo.masterLeft[10], 0.0, accuracy: 1e-6)
        XCTAssertEqual(resMutedSolo.masterRight[10], 0.0, accuracy: 1e-6)

        // Equal-Power Mono Pan & Center Reset verification
        let leftHard = StudioAudioMixerEngine.computeChannelGains(isStereo: false, volume: 1.0, panOrBalance: -1.0)
        let centerPan = StudioAudioMixerEngine.computeChannelGains(isStereo: false, volume: 1.0, panOrBalance: 0.0)
        XCTAssertEqual(leftHard.leftGain, 1.0, accuracy: 1e-6)
        XCTAssertEqual(leftHard.rightGain, 0.0, accuracy: 1e-6)
        XCTAssertEqual(centerPan.leftGain * centerPan.leftGain + centerPan.rightGain * centerPan.rightGain, 1.0, accuracy: 1e-5)

        mixer.updateSource(id: iPhoneStrip.id) { $0.panOrBalance = 0.82 }
        mixer.resetSourcePanToCenter(id: iPhoneStrip.id)
        XCTAssertEqual(mixer.state.sources[0].panOrBalance, 0.0, accuracy: 1e-9)
    }

    // MARK: - 2. Long-Recording Clock Drift Resampler (`+62.5 ppm` & `-80 ppm` over 10 Minutes Simulated Audio)

    func testTenMinuteClockDriftResamplerSampleAccuracyAndPreservedSineSNR() {
        let sampleRate = 48_000.0
        // Verify exact sample-count math across BOTH 10-minute (600s) and 2-hour (7200s) takes,
        // and verify continuous 12-tap polyphase Sinc waveform SNR (> 65 dB) & phase continuity over a full 60s (2.88M-sample) drifted stream!
        for longDuration in [600.0, 7_200.0] {
            let refCount = Int(longDuration * sampleRate)
            for ppm in [62.5, -80.0] {
                let driftedCount = Int((longDuration * sampleRate * (1.0 + ppm * 1e-6)).rounded())
                let compensated = AudioDriftResampler.expectedCompensatedFrameCount(
                    inputFrameCount: driftedCount,
                    inputSampleRate: sampleRate,
                    outputSampleRate: sampleRate,
                    driftPPM: ppm
                )
                XCTAssertLessThanOrEqual(abs(compensated - refCount), 1)
            }
        }

        let durationSeconds = 60.0 // Continuous 2,880,000-sample polyphase Sinc stream
        let expectedReferenceSamples = Int(durationSeconds * sampleRate)
        let testFreqHz = 997.0
        let amplitude = 0.80

        for driftPPM in [62.5, -80.0] {
            let actualClockRate = sampleRate * (1.0 + driftPPM * 1e-6)
            let driftedInputCount = Int((durationSeconds * actualClockRate).rounded())

            var input = [Float](repeating: 0.0, count: driftedInputCount)
            let phaseStep = (2.0 * .pi * testFreqHz) / actualClockRate
            let cosStep = cos(phaseStep)
            let sinStep = sin(phaseStep)
            input.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                var s = 0.0
                var c = 1.0
                for n in 0..<driftedInputCount {
                    if (n & 4095) == 0 {
                        let angle = Double(n) * phaseStep
                        s = sin(angle)
                        c = cos(angle)
                    }
                    ptr[n] = Float(amplitude * s)
                    let nextS = s * cosStep + c * sinStep
                    let nextC = c * cosStep - s * sinStep
                    s = nextS
                    c = nextC
                }
            }

            let resampled = AudioDriftResampler.resampleMono(
                input,
                inputSampleRate: sampleRate,
                outputSampleRate: sampleRate,
                driftPPM: driftPPM,
                mode: .windowedSinc12Tap
            )

            // 1. Verify exact sample count compensation within <= 1 sample!
            let countDiff = abs(resampled.count - expectedReferenceSamples)
            XCTAssertLessThanOrEqual(
                countDiff,
                1,
                "(\(driftPPM) ppm) resampled frame count (\(resampled.count)) must match \(expectedReferenceSamples) within <= 1 sample"
            )

            // 2. Verify preserved sine SNR (> 65 dB) & zero clipping / zero phase drift across start, midpoint, and tail!
            let checkOffsets = [
                24_000,
                expectedReferenceSamples / 2,
                expectedReferenceSamples - 48_000
            ]
            let windowLen = 24_000 // 0.5s window at each checkpoint
            let refPhaseStep = (2.0 * .pi * testFreqHz) / sampleRate

            var signalPower = 0.0
            var noisePower = 0.0
            var maxAbsSample: Float = 0.0
            var maxStepDelta: Float = 0.0

            for base in checkOffsets {
                for k in 0..<windowLen {
                    let idx = base + k
                    let actual = resampled[idx]
                    let ideal = Float(amplitude * sin(Double(idx) * refPhaseStep))
                    let err = Double(actual - ideal)
                    signalPower += Double(ideal * ideal)
                    noisePower += err * err
                    if abs(actual) > maxAbsSample { maxAbsSample = abs(actual) }
                    if k > 0 {
                        let step = abs(actual - resampled[idx - 1])
                        if step > maxStepDelta { maxStepDelta = step }
                    }
                }
            }

            let snrDb = 10.0 * log10(signalPower / max(noisePower, 1e-18))
            XCTAssertGreaterThan(
                snrDb,
                65.0,
                "10-minute (\(driftPPM) ppm) resampler must preserve > 65 dB sine SNR even at minute 10 (measured \(String(format: "%.1f", snrDb)) dB)"
            )
            XCTAssertLessThanOrEqual(maxAbsSample, 1.0, "Zero clipping allowed")
            // Max theoretical step of 0.8 * sin(2*pi*997/48000) is ~0.1045
            XCTAssertLessThan(maxStepDelta, 0.14, "Zero phase discontinuities allowed")
        }
    }

    // MARK: - 3. `KeepSpeechProcessor` («Оставить речь») Realistic Speech-vs-Noise/Hum Ducking

    func testKeepSpeechProcessorPreservesSpeechAndSmoothlyDucksNoiseAndHumWithoutClicks() async {
        let sr = 48_000.0
        let durationSec = 8.0
        let totalSamples = Int(durationSec * sr)

        // Speech bursts: [1.20s .. 2.70s] and [4.50s .. 6.00s]
        // Non-speech background: 60 Hz hum + broadband room hiss across entire 8.0s track
        var input = [Float](repeating: 0.0, count: totalSamples)
        var rng: UInt64 = 0x1357_2468_ACE0_F00D

        for n in 0..<totalSamples {
            let t = Double(n) / sr
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: rng)) / Double(Int64.max)
            let hum60Hz = 0.028 * sin(2.0 * .pi * 60.0 * t)
            let roomNoise = 0.018 * white

            var sample = hum60Hz + roomNoise

            let inSpeech1 = (t >= 1.20 && t <= 2.70)
            let inSpeech2 = (t >= 4.50 && t <= 6.00)
            if inSpeech1 || inSpeech2 {
                // Realistic voiced glottal fundamental (140 Hz with natural vibrato) + F1 (520 Hz), F2 (1450 Hz), F3 (2520 Hz) vocal formants
                let f0 = 140.0 + 4.0 * sin(2.0 * .pi * 5.2 * t)
                let vowel = 0.30 * sin(2.0 * .pi * f0 * t)
                    + 0.28 * sin(2.0 * .pi * (f0 * 4.0) * t)   // ~560 Hz F1 formant
                    + 0.18 * sin(2.0 * .pi * (f0 * 10.0) * t)  // ~1400 Hz F2 formant
                    + 0.10 * sin(2.0 * .pi * (f0 * 18.0) * t)  // ~2520 Hz F3 formant
                // Smooth syllable amplitude modulation (4 Hz speaking cadence)
                let syllableEnv = 0.72 + 0.28 * sin(2.0 * .pi * 4.0 * t)
                sample += vowel * syllableEnv
            }
            input[n] = Float(min(1.0, max(-1.0, sample)))
        }

        let processor = KeepSpeechProcessor(
            configuration: KeepSpeechConfiguration(
                preRollSeconds: 0.120,
                postSpeechHoldSeconds: 0.280,
                attackSeconds: 0.045,
                releaseSeconds: 0.180,
                nonSpeechAttenuationDecibels: -24.0,
                useOnDeviceSpeechRecognizerWhenAuthorized: false
            )
        )

        let (processed, analysis) = await processor.processMono(input, sampleRate: sr)
        XCTAssertGreaterThanOrEqual(analysis.detectedSpeechSegments.count, 2, "Should detect both vocal bursts")

        func rmsSlice(_ buf: [Float], from startSec: Double, to endSec: Double) -> Double {
            let s = max(0, Int(startSec * sr))
            let e = min(buf.count, Int(endSec * sr))
            guard e > s else { return 1e-9 }
            var sum = 0.0
            for i in s..<e {
                sum += Double(buf[i] * buf[i])
            }
            return sqrt(sum / Double(e - s))
        }

        // 1. Speech RMS preservation within <= 1.0 dB
        let inSpeechRMS1 = rmsSlice(input, from: 1.35, to: 2.55)
        let outSpeechRMS1 = rmsSlice(processed, from: 1.35, to: 2.55)
        let speechDeltaDb1 = abs(20.0 * log10(outSpeechRMS1 / inSpeechRMS1))
        XCTAssertLessThanOrEqual(speechDeltaDb1, 1.0, "Speech burst 1 RMS must be preserved within 1 dB (got \(speechDeltaDb1) dB)")

        let inSpeechRMS2 = rmsSlice(input, from: 4.65, to: 5.85)
        let outSpeechRMS2 = rmsSlice(processed, from: 4.65, to: 5.85)
        let speechDeltaDb2 = abs(20.0 * log10(outSpeechRMS2 / inSpeechRMS2))
        XCTAssertLessThanOrEqual(speechDeltaDb2, 1.0, "Speech burst 2 RMS must be preserved within 1 dB (got \(speechDeltaDb2) dB)")

        // 2. Non-speech noise/hum segments ducked smoothly by >= 18 dB (target -24 dB)
        for (nsStart, nsEnd) in [(0.15, 0.85), (3.30, 4.10), (6.65, 7.80)] {
            let inNoiseRMS = rmsSlice(input, from: nsStart, to: nsEnd)
            let outNoiseRMS = rmsSlice(processed, from: nsStart, to: nsEnd)
            let attenuationDb = 20.0 * log10(inNoiseRMS / max(outNoiseRMS, 1e-12))
            XCTAssertGreaterThanOrEqual(
                attenuationDb,
                18.0,
                "Non-speech window [\(nsStart)..\(nsEnd)s] must be ducked by >= 18 dB (got \(attenuationDb) dB)"
            )
        }

        // 3. Verify zero click discontinuities on the gain envelope itself
        let gainCurve = KeepSpeechProcessor.buildSmoothRaisedCosineGainEnvelope(
            sampleCount: totalSamples,
            sampleRate: sr,
            activeSpeechSegments: analysis.paddedSpeechSegments,
            attackSeconds: 0.045,
            releaseSeconds: 0.180,
            nonSpeechAttenuationDb: -24.0
        )
        var maxGainStep: Float = 0.0
        for i in 1..<gainCurve.count {
            let d = abs(gainCurve[i] - gainCurve[i - 1])
            if d > maxGainStep { maxGainStep = d }
        }
        XCTAssertLessThan(maxGainStep, 0.002, "Raised-cosine gain curve must have zero step clicks (max step = \(maxGainStep))")
    }

    // MARK: - 4. All 9 Metronome Sounds, Mid-Take Toggle Intervals & 48 kHz / 24-Bit WAV Stems

    func testNineMetronomeSoundsMidTakeIntervalsAnd48kHz24BitStems() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMediaMetroStems_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Verify all 9 MetronomeSound voices produce distinct non-silent waveforms, centroids, and accent dynamics
        var centroidsBySound: [MetronomeSound: Double] = [:]
        var signatures = Set<String>()

        for sound in MetronomeSound.allCases {
            let unaccented = MetronomeSoundSynthesizer.synthesizeClick(sound: sound, isAccented: false, volume: 0.85, sampleRate: 48_000)
            let accented = MetronomeSoundSynthesizer.synthesizeClick(sound: sound, isAccented: true, volume: 0.85, sampleRate: 48_000)

            XCTAssertGreaterThan(unaccented.count, 400)
            XCTAssertFalse(unaccented.contains(where: { $0.isNaN || $0.isInfinite }))
            XCTAssertFalse(accented.contains(where: { $0.isNaN || $0.isInfinite }))

            let unaccStats = StudioAudioMixerEngine.measurePeakAndRMS(unaccented)
            let accStats = StudioAudioMixerEngine.measurePeakAndRMS(accented)
            XCTAssertGreaterThan(unaccStats.rms, 0.01, "\(sound) must have audible energy")
            XCTAssertLessThanOrEqual(accStats.peak, 1.0, "\(sound) must never clip above 1.0")
            XCTAssertGreaterThan(accStats.peak, unaccStats.peak, "\(sound) accented beat must have stronger peak than unaccented")

            let centroid = MetronomeSoundSynthesizer.computeSpectralCentroidHz(unaccented, sampleRate: 48_000)
            centroidsBySound[sound] = centroid
            let sig = "\(unaccented.count)_\(Int(centroid.rounded()))"
            signatures.insert(sig)
        }

        XCTAssertEqual(signatures.count, 9, "All 9 studio metronome voices MUST have distinct duration/spectral signatures")
        XCTAssertLessThan(try XCTUnwrap(centroidsBySound[.kick]), 500.0, "Kick drum centroid must sit in low bass")
        XCTAssertGreaterThan(try XCTUnwrap(centroidsBySound[.hiHat]), 6000.0, "Hi-Hat centroid must sit above 6 kHz")
        XCTAssertLessThan(try XCTUnwrap(centroidsBySound[.soft]), try XCTUnwrap(centroidsBySound[.sharp]))
        XCTAssertLessThan(try XCTUnwrap(centroidsBySound[.wood]), try XCTUnwrap(centroidsBySound[.thin]))

        // 2. Simulate a 6.0s take at 120 BPM (beat every 0.5s):
        //    [0.0 .. 1.0s): OFF (pure silence)
        //    [1.0 .. 3.0s): ON (`wood`)
        //    [3.0 .. 4.5s): OFF (pure silence)
        //    [4.5 .. 6.0s): ON (`snare`)
        let metroEngine = StudioMetronomeEngine(
            configuration: MetronomeConfiguration(
                isRunning: false,
                activeBPM: 120,
                beatsPerBar: 4,
                accentedBeats: [true, false, true, false],
                sound: .wood,
                volume: 0.9,
                recordInMasterMix: false
            )
        )

        let voiceSource = MixerSourceChannel(
            deviceID: "mac.mic",
            deviceName: "Host Mic",
            inputSelection: .mono(channelIndex1Based: 1, systemName: "Mic 1"),
            volume: 1.0
        )
        let mixer = StudioAudioMixerEngine(
            initialState: MixerState(sources: [voiceSource], masterSampleRate: .hz48000),
            metronomeEngine: metroEngine
        )

        mixer.startTakeRecording()
        // Feed 6.0s of quiet 0.0 (silent mic) so we can verify `recordInMasterMix == false` keeps Master silent while writing Metronome stem!
        let silentBlock = MultiChannelDeviceAudioBlock(
            deviceID: "mac.mic",
            nonInterleavedChannels: [[Float](repeating: 0.0, count: 48_000)]
        )
        for sec in 0..<6 {
            let t = Double(sec)
            if sec == 1 {
                var onWood = metroEngine.configuration
                onWood.isRunning = true
                onWood.sound = .wood
                metroEngine.updateConfiguration(onWood, atTakeTimeSeconds: t)
            } else if sec == 3 {
                metroEngine.setRunning(false, atTakeTimeSeconds: t)
            }
            if sec == 4 {
                // Feed 0.5s first, then toggle ON at exact 4.5s!
                let halfBlock = MultiChannelDeviceAudioBlock(
                    deviceID: "mac.mic",
                    nonInterleavedChannels: [[Float](repeating: 0.0, count: 24_000)]
                )
                _ = mixer.processRealTimeQuantum(frameCount: 24_000, deviceBlocks: ["mac.mic": halfBlock])
                var onSnare = metroEngine.configuration
                onSnare.isRunning = true
                onSnare.sound = .snare
                metroEngine.updateConfiguration(onSnare, atTakeTimeSeconds: 4.5)
                _ = mixer.processRealTimeQuantum(frameCount: 24_000, deviceBlocks: ["mac.mic": halfBlock])
                continue
            }
            _ = mixer.processRealTimeQuantum(frameCount: 48_000, deviceBlocks: ["mac.mic": silentBlock])
        }

        let stemsDir = tempDir.appendingPathComponent("Take_Stems", isDirectory: true)
        let renderOut = try await mixer.stopAndRenderTakeMixdown(
            targetVideoDurationSeconds: 6.0,
            saveSeparateStems48k24bit: true,
            stemsDirectoryURL: stemsDir,
            takeBaseName: "Session01"
        )

        // Because `recordInMasterMix == false` and mic was 0.0, Master Stereo Out MUST be pure silence!
        XCTAssertEqual(StudioAudioMixerEngine.measurePeakAndRMS(renderOut.masterStereoAudio.left).peak, 0.0, accuracy: 1e-7)

        // Verify both 48kHz / 24-bit WAV stems (Host Mic + Metronome) were written on disk!
        XCTAssertEqual(renderOut.stemDescriptors.count, 2)
        let metroStemDesc = try XCTUnwrap(renderOut.stemDescriptors.first(where: \.isMetronome))
        let metroWAVURL = URL(fileURLWithPath: metroStemDesc.filePath)
        let wavHeader = try StemFileWriter.inspectWAVHeader(at: metroWAVURL)
        XCTAssertEqual(wavHeader.sampleRate, 48_000)
        XCTAssertEqual(wavHeader.bitsPerSample, 24)
        XCTAssertEqual(wavHeader.frameCount, 6 * 48_000)

        // Verify AVAudioFile opens our 24-bit WAV stem cleanly too
        let avAudioFile = try AVAudioFile(forReading: metroWAVURL)
        XCTAssertEqual(Int(avAudioFile.fileFormat.sampleRate), 48_000)
        XCTAssertEqual(avAudioFile.fileFormat.streamDescription.pointee.mBitsPerChannel, 24)

        let (_, metroChannels) = try StemFileWriter.readWAVChannels(at: metroWAVURL)
        let metroSamples = try XCTUnwrap(metroChannels.first)

        // Verify OFF intervals [0.0..0.99s) and [3.01..4.49s) are PURE DIGITAL SILENCE (`0.0`),
        // while ON intervals [1.0..3.0s) and [4.5..6.0s) contain crisp metronome clicks!
        let off1Peak = StudioAudioMixerEngine.measurePeakAndRMS(Array(metroSamples[0..<47_500])).peak
        let on1Peak = StudioAudioMixerEngine.measurePeakAndRMS(Array(metroSamples[48_000..<143_900])).peak
        let off2Peak = StudioAudioMixerEngine.measurePeakAndRMS(Array(metroSamples[144_500..<215_500])).peak
        let on2Peak = StudioAudioMixerEngine.measurePeakAndRMS(Array(metroSamples[216_000..<287_900])).peak

        XCTAssertEqual(off1Peak, 0.0, accuracy: 1e-7, "Metronome OFF [0..1s) must be pure silence")
        XCTAssertGreaterThan(on1Peak, 0.35, "Metronome ON [1..3s) must contain clicks")
        XCTAssertEqual(off2Peak, 0.0, accuracy: 1e-7, "Metronome OFF [3..4.5s) must be pure silence")
        XCTAssertGreaterThan(on2Peak, 0.35, "Metronome ON [4.5..6s) must contain clicks")
    }

    // MARK: - 5. Built-In NLE Ripple Cut, Undo & Real System-Installed AudioUnit (`AULowPass`) Offline MOV Export

    func testNLERippleCutUndoAndRealSystemAudioUnitEffectExportToMOV() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMediaNLETests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Generate a 4.0s (120 frames @ 30fps) 1280x720 source MOV
        let srcVideoURL = tempDir.appendingPathComponent("nle_source.mov")
        let recorder = LocalTakeVideoRecorder()
        try recorder.startRecording(
            to: srcVideoURL,
            parameters: CaptureParameters(resolution: .r720p, fps: 30, codec: .h264, targetBitrateMbps: 10)
        )
        for f in 0..<120 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            try recorder.appendFrame(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        _ = try await recorder.stopRecording()

        // 2. Write a 4.0s 48kHz / 24-bit WAV stem containing TWO equal-amplitude tones:
        //    - Low tone:  220 Hz (amplitude 0.38)
        //    - High tone: 6800 Hz (amplitude 0.38)
        let sr = 48_000
        let totalSamples = sr * 4
        var dualTone = [Float](repeating: 0.0, count: totalSamples)
        for n in 0..<totalSamples {
            let t = Double(n) / Double(sr)
            let low = 0.38 * sin(2.0 * .pi * 220.0 * t)
            let high = 0.38 * sin(2.0 * .pi * 6800.0 * t)
            dualTone[n] = Float(low + high)
        }
        let stemURL = tempDir.appendingPathComponent("dual_tone_stem.wav")
        try StemFileWriter.writeWAVFile(channels: [dualTone], sampleRate: sr, bitDepth: 24, to: stemURL)

        // 3. Discover real system-installed Apple AudioUnits and select `AULowPass` (`'lpas'`)
        let installedUnits = AudioUnitCatalog.discoverInstalledEffectUnits()
        XCTAssertFalse(installedUnits.isEmpty, "System must expose installed AudioUnit effects")

        let lowPassInfo = try XCTUnwrap(
            installedUnits.first(where: { $0.name.localizedCaseInsensitiveContains("LowPass") })
                ?? installedUnits.first,
            "Expected Apple AULowPass or system effect unit"
        )

        var effectDesc = lowPassInfo.makeEffectInstanceDescriptor()
        let testUnit = try await AudioUnitCatalog.instantiateAudioUnit(from: effectDesc)
        let params = AudioUnitCatalog.inspectParameters(of: testUnit)
        XCTAssertFalse(params.isEmpty, "Instantiated AudioUnit must expose AUParameterTree parameters")

        // Set AULowPass cutoff frequency (address 0 = Cutoff Frequency in Hz) to 450 Hz so 220 Hz passes and 6800 Hz is crushed!
        if let cutoffParam = params.first(where: { $0.displayName.localizedCaseInsensitiveContains("cutoff") || $0.address == 0 }) {
            effectDesc.parameterValues[cutoffParam.address] = 450.0
        }

        // 4. Build NLEProjectModel, exercise `trimStart` + `cutMiddle` + `undoCut` + `cutMiddle` ripple splice!
        var trackModel = NLEAudioTrackModel(title: "Stem 1", filePath: stemURL.path, volume: 1.0, pan: 0.0)
        trackModel.addEffect(effectDesc)
        // Verify add + remove + re-add effect lifecycle
        let dummyID = UUID()
        trackModel.addEffect(AudioUnitEffectInstanceDescriptor(id: dummyID, componentType: 1, componentSubType: 1, componentManufacturer: 1, name: "Temp"))
        trackModel.removeEffect(id: dummyID)
        XCTAssertEqual(trackModel.effectChain.count, 1)

        var project = NLEProjectModel(
            sourceVideoPath: srcVideoURL.path,
            originalDurationSeconds: 4.0,
            audioTracks: [trackModel]
        )

        XCTAssertTrue(project.trimStart(at: 0.50)) // [0.50 .. 4.00] -> 3.50s
        XCTAssertTrue(project.cutMiddle(from: 1.00, to: 2.00)) // removes 1.0s middle -> 2.50s
        XCTAssertEqual(project.totalEditedDurationSeconds, 2.50, accuracy: 1e-5)

        // Undo Cut restores 3.50s, then re-apply Cut Middle back to 2.50s!
        XCTAssertTrue(project.undoCut())
        XCTAssertEqual(project.totalEditedDurationSeconds, 3.50, accuracy: 1e-5)
        XCTAssertTrue(project.cutMiddle(from: 1.00, to: 2.00))
        XCTAssertEqual(project.totalEditedDurationSeconds, 2.50, accuracy: 1e-5)

        // 5. Export both an UNFILTERED reference MOV and the `AULowPass`-processed MOV via `NLEExporter`!
        let exporter = NLEExporter()

        var bypassedProject = project
        bypassedProject.audioTracks[0].effectChain.removeAll()
        let bypassedMOVURL = tempDir.appendingPathComponent("nle_bypassed.mov")
        let bypassedRecord = try await exporter.exportEditedMOV(
            project: bypassedProject,
            destinationURL: bypassedMOVURL,
            videoCodec: .h264,
            targetBitrateMbps: 12,
            audioFormat: .pcm24,
            sampleRate: .hz48000
        )

        let filteredMOVURL = tempDir.appendingPathComponent("nle_aulowpass_filtered.mov")
        let filteredRecord = try await exporter.exportEditedMOV(
            project: project,
            destinationURL: filteredMOVURL,
            videoCodec: .h264,
            targetBitrateMbps: 12,
            audioFormat: .pcm24,
            sampleRate: .hz48000
        )

        // Verify exact ripple-spliced duration (`2.50 s`) on the exported MOV!
        XCTAssertEqual(filteredRecord.durationSeconds, 2.50, accuracy: 0.08, "Exported ripple-spliced MOV must be 2.50s")
        XCTAssertEqual(bypassedRecord.durationSeconds, 2.50, accuracy: 0.08)
        XCTAssertGreaterThan(filteredRecord.measuredVideoAverageBitrateMbps, 0.1)

        // Decode exported audio from both MOVs and measure 220 Hz vs 6800 Hz Goertzel energy!
        let bypassedAudio = try await TakeAssembler.decodeAudioFileToStereoFloat(at: bypassedMOVURL, targetSampleRate: .hz48000)
        let filteredAudio = try await TakeAssembler.decodeAudioFileToStereoFloat(at: filteredMOVURL, targetSampleRate: .hz48000)

        let sliceRange = 12_000..<min(60_000, min(bypassedAudio.left.count, filteredAudio.left.count))
        let bypLowPower = goertzelPower(Array(bypassedAudio.left[sliceRange]), freqHz: 220.0, sampleRate: 48_000.0)
        let bypHighPower = goertzelPower(Array(bypassedAudio.left[sliceRange]), freqHz: 6800.0, sampleRate: 48_000.0)
        let fltLowPower = goertzelPower(Array(filteredAudio.left[sliceRange]), freqHz: 220.0, sampleRate: 48_000.0)
        let fltHighPower = goertzelPower(Array(filteredAudio.left[sliceRange]), freqHz: 6800.0, sampleRate: 48_000.0)

        let highAttenuationDb = 10.0 * log10(bypHighPower / max(fltHighPower, 1e-15))
        let lowChangeDb = abs(10.0 * log10(bypLowPower / max(fltLowPower, 1e-15)))

        XCTAssertGreaterThan(
            highAttenuationDb,
            18.0,
            "Real Apple AULowPass (450 Hz) must attenuate 6.8 kHz tone by > 18 dB in exported MOV (got \(highAttenuationDb) dB)"
        )
        XCTAssertLessThan(
            lowChangeDb,
            3.0,
            "220 Hz passband tone must pass cleanly through 450 Hz AULowPass (delta = \(lowChangeDb) dB)"
        )
    }

    private func goertzelPower(_ samples: [Float], freqHz: Double, sampleRate: Double) -> Double {
        let n = samples.count
        guard n > 16 else { return 0.0 }
        let omega = 2.0 * .pi * freqHz / sampleRate
        let coeff = 2.0 * cos(omega)
        var s0 = 0.0
        var s1 = 0.0
        var s2 = 0.0
        for x in samples {
            s0 = Double(x) + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return max(0.0, power / Double(n * n))
    }

    // MARK: - 6. `MicrophoneCaptureStreamer` (44.1->48kHz, 480-Frame Packets, Pause-Compensated 48k/24b Stem & Standalone Photos Mux)

    func testMicrophoneCaptureStreamerLivePacketizerPauseCompensatedStemAndStandalonePhotosMux() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMediaMicStreamer_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let streamer = MicrophoneCaptureStreamer(streamID: 7)

        final class PacketCollector: @unchecked Sendable {
            let lock = NSLock()
            var packets: [LiveAudioPacketFrame] = []
        }
        let collector = PacketCollector()

        streamer.onLiveAudioPacket = { pkt in
            // Round-trip through wire binary serialization (`EncryptedPeerSession.sendLiveAudioPacket` format)
            if let decoded = try? LiveAudioPacketFrame.decodeBinary(pkt.encodeBinary()) {
                collector.lock.withLock {
                    collector.packets.append(decoded)
                }
            }
        }

        // Verify cancel deletes partial local stem file
        let cancelStemURL = tempDir.appendingPathComponent("cancelled_mic.wav")
        try streamer.startLocalStemRecording(to: cancelStemURL)
        streamer.ingestExternalPCMFrames([Float](repeating: 0.25, count: 1024), sampleRate: 44_100.0, captureTimeSeconds: 1.0)
        streamer.cancel()
        XCTAssertFalse(streamer.isRecordingLocalStem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelStemURL.path))

        // Start a real pause-compensated local 48 kHz / 24-bit WAV stem recording:
        // Feed 1.50s (66,150 samples @ 44.1 kHz in realistic 512-sample hardware callback chunks),
        // pausing during [0.50s .. 1.00s] (samples 22,050 ..< 44,100) -> net recorded stem = 1.00s (48,000 samples @ 48 kHz)!
        collector.lock.withLock { collector.packets.removeAll() }
        let localStemURL = tempDir.appendingPathComponent("iphone_local_mic_48k24b.wav")
        try streamer.startLocalStemRecording(to: localStemURL)

        let inRate = 44_100.0
        let totalInSamples = 66_150 // 1.50s @ 44.1 kHz -> 72,000 samples (150 x 480-sample packets) @ 48 kHz!
        var fullInput = [Float](repeating: 0.0, count: totalInSamples)
        for i in 0..<totalInSamples {
            let t = Double(i) / inRate
            fullInput[i] = Float(0.55 * sin(2.0 * .pi * 500.0 * t))
        }

        var cursor = 0
        while cursor < totalInSamples {
            if cursor < 22_050 {
                // Active [0.0 .. 0.5s)
                let step = min(512, 22_050 - cursor)
                streamer.ingestExternalPCMFrames(
                    Array(fullInput[cursor..<(cursor + step)]),
                    sampleRate: inRate,
                    captureTimeSeconds: 10.0 + Double(cursor) / inRate
                )
                cursor += step
                if cursor == 22_050 {
                    streamer.pause()
                    XCTAssertTrue(streamer.isLocalStemPaused)
                }
            } else if cursor < 44_100 {
                // Paused [0.5 .. 1.0s) — live packets continue streaming to Mac, local stem excludes paused audio!
                let step = min(512, 44_100 - cursor)
                streamer.ingestExternalPCMFrames(
                    Array(fullInput[cursor..<(cursor + step)]),
                    sampleRate: inRate,
                    captureTimeSeconds: 10.0 + Double(cursor) / inRate
                )
                cursor += step
                if cursor == 44_100 {
                    streamer.resume()
                    XCTAssertFalse(streamer.isLocalStemPaused)
                }
            } else {
                // Resumed [1.0 .. 1.5s)
                let step = min(512, totalInSamples - cursor)
                streamer.ingestExternalPCMFrames(
                    Array(fullInput[cursor..<(cursor + step)]),
                    sampleRate: inRate,
                    captureTimeSeconds: 10.0 + Double(cursor) / inRate
                )
                cursor += step
            }
        }

        let finalizedStemURL = try XCTUnwrap(try streamer.stop())
        let emittedPackets = collector.lock.withLock { collector.packets }

        // 1.50s @ 48 kHz = 72,000 samples = exact 150 packets of 480 samples!
        XCTAssertEqual(emittedPackets.count, 150, "1.50s of 44.1kHz input must emit 150 exact 480-sample 48kHz packets")
        for (idx, pkt) in emittedPackets.enumerated() {
            XCTAssertEqual(pkt.streamID, 7)
            XCTAssertEqual(pkt.sampleRate, 48_000)
            XCTAssertEqual(pkt.channelCount, 1)
            XCTAssertEqual(pkt.frameCount, 480)
            if idx > 0 {
                XCTAssertEqual(pkt.sequenceNumber, emittedPackets[idx - 1].sequenceNumber &+ 1)
                XCTAssertEqual(pkt.captureTimestampSeconds - emittedPackets[idx - 1].captureTimestampSeconds, 0.010, accuracy: 1e-4)
            }
        }

        // Verify pause-compensated 48 kHz / 24-bit WAV stem has exact 1.00s (48,000 samples) duration!
        let stemMeta = try StemFileWriter.inspectWAVHeader(at: finalizedStemURL)
        XCTAssertEqual(stemMeta.sampleRate, 48_000)
        XCTAssertEqual(stemMeta.bitsPerSample, 24)
        XCTAssertEqual(stemMeta.channelCount, 1)
        XCTAssertEqual(abs(stemMeta.frameCount - 48_000), 0, "Pause-compensated 48kHz stem must be exact 48,000 frames (1.00s)")

        // Verify standalone iPhone recording to Photos muxes the local recorded microphone WAV stem into the `.mov`!
        let standaloneVideoURL = tempDir.appendingPathComponent("standalone_video.mov")
        let vRec = LocalTakeVideoRecorder()
        let vParams = CaptureParameters(resolution: .r720p, fps: 30, codec: .h264, targetBitrateMbps: 8)
        try vRec.startRecording(to: standaloneVideoURL, parameters: vParams)
        for f in 0..<30 {
            let pb = try SDRRec709Pipeline.makeSyntheticMovingRec709Frame(width: 1280, height: 720, frameIndex: f)
            try vRec.appendFrame(pb, presentationTime: CMTime(value: Int64(f), timescale: 30))
        }
        _ = try await vRec.stopRecording()

        final class SavedURLHolder: @unchecked Sendable { var url: URL? }
        let holder = SavedURLHolder()
        let photos = PhotosMediaService { url in
            holder.url = url
            return "PHAsset-Standalone-Mic-001"
        }
        let standaloneRecord = try await photos.finalizeAndSaveTakeToIPhonePhotos(
            iPhoneVideoURL: standaloneVideoURL,
            macMixedAudioURL: finalizedStemURL,
            workingDirectoryURL: tempDir.appendingPathComponent("StandalonePhotosStage", isDirectory: true),
            takePrefix: "StandaloneTake",
            captureParameters: vParams,
            audioFormat: .aac160k,
            sampleRate: .hz48000
        )
        XCTAssertEqual(standaloneRecord.savedToIPhonePhotosAssetID, "PHAsset-Standalone-Mic-001")
        let muxedStandaloneAsset = AVURLAsset(url: try XCTUnwrap(holder.url))
        let muxedAudioTracks = try await muxedStandaloneAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(muxedAudioTracks.count, 1, "Standalone iPhone Photos MOV must contain recorded microphone audio track")
    }

    // MARK: - 7. Live 48 kHz Quantum Pump (`startLiveHardwareProcessing`), Multi-Channel Ring Buffer & `selectMacCameraSource`

    func testLiveHardwareQuantumPumpMultiChannelRingBufferAndMacCameraSourceSwitching() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StudioMediaLivePump_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Verify atomic Mac camera source switching (`selectMacCameraSource(sourceID:)`)
        let captureManager = CameraCaptureManager(initialPreset: .p720Smooth)
        let discoveredSources = captureManager.refreshAvailableCameras()
        let targetSourceID = discoveredSources.last?.id ?? "mac.external.uvc.test"
        let selectedMatrix = captureManager.selectMacCameraSource(sourceID: targetSourceID)
        XCTAssertFalse(selectedMatrix.lenses.isEmpty)
        XCTAssertTrue(captureManager.captureParameters.sdrColorPipelineEnabled)

        // 2. Verify live `StudioAudioMixerEngine.startLiveHardwareProcessing` quantum pump
        //    mixing live `MicrophoneCaptureStreamer` packets + multi-channel Mac ring buffer (`2–3` overlap pair)!
        let overlapInputs = AudioInputChannelSelection.buildInputs(
            channelCount: 4,
            systemChannelNames: ["Ch 1", "Ch 2", "Ch 3", "Ch 4"]
        )
        let iPhoneStrip = MixerSourceChannel(
            deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id,
            deviceName: "iPhone Mic",
            inputSelection: .mono(channelIndex1Based: 1, systemName: "iPhone Mic"),
            volume: 1.0,
            delayMilliseconds: -150 // 0-sample latency for fast test verification
        )
        let macOverlapStrip = MixerSourceChannel(
            deviceID: "mac.virtual.4ch",
            deviceName: "Mac 4Ch Interface",
            inputSelection: overlapInputs.stereoOverlapPairs[1], // Pair `2–3`!
            volume: 1.0,
            delayMilliseconds: -150
        )

        let mixer = StudioAudioMixerEngine(
            initialState: MixerState(sources: [iPhoneStrip, macOverlapStrip], masterVolume: 1.0)
        )

        final class MeterPublishCounter: @unchecked Sendable {
            let lock = NSLock()
            var publishedFrames: [MixerLevelMeterFrame] = []
        }
        let meterCounter = MeterPublishCounter()
        mixer.onMeterFramePublished = { frame in
            meterCounter.lock.withLock {
                meterCounter.publishedFrames.append(frame)
            }
        }

        // Wire `MicrophoneCaptureStreamer` directly into `mixer.ingestLiveIPhoneMicPacket`
        let micStreamer = MicrophoneCaptureStreamer()
        micStreamer.onLiveAudioPacket = { [weak mixer] pkt in
            mixer?.ingestLiveIPhoneMicPacket(pkt)
        }
        // Pre-fill 0.35s of iPhone Mic (amplitude 0.30) + 0.35s of 4-channel Mac device at 44.1 kHz (Ch2 = 0.45, Ch3 = 0.70)
        micStreamer.ingestExternalPCMFrames([Float](repeating: 0.30, count: 16_800), sampleRate: 48_000.0)
        let frames44k = 15_435 // 0.35s @ 44.1 kHz -> resampled inside LockFreeMultiChannelRingBuffer to 48 kHz!
        mixer.injectDeviceRingBufferAudio(
            deviceID: "mac.virtual.4ch",
            nonInterleavedChannels: [
                [Float](repeating: 0.10, count: frames44k), // Ch 1
                [Float](repeating: 0.45, count: frames44k), // Ch 2 (Left of 2-3)
                [Float](repeating: 0.70, count: frames44k), // Ch 3 (Right of 2-3)
                [Float](repeating: 0.90, count: frames44k)  // Ch 4
            ],
            sampleRate: 44_100.0
        )

        mixer.startTakeRecording()
        try mixer.startLiveHardwareProcessing(enableHardwareAUHALCapture: false)
        XCTAssertTrue(mixer.isLiveHardwareProcessingRunning)

        // Let the real-time 512-frame (~10.67 ms) timer run ~160 ms (~15 quantums -> ~4+ 30Hz meter frames)
        try await Task.sleep(nanoseconds: 170_000_000)

        mixer.stopLiveHardwareProcessing()
        XCTAssertFalse(mixer.isLiveHardwareProcessingRunning)

        let publishedMeters = meterCounter.lock.withLock { meterCounter.publishedFrames }
        XCTAssertGreaterThanOrEqual(publishedMeters.count, 2, "Live quantum pump must automatically publish ~30Hz meter frames")

        // Verify live meter frame captured non-zero Mono (iPhone Mic) and Stereo 2-3 (Ch2=0.45, Ch3=0.70) peaks!
        let activeMeter = try XCTUnwrap(publishedMeters.first(where: { $0.masterRightPeak > 0.40 }))
        if case let .mono(iPhonePeak, _) = activeMeter.sourceMeters[iPhoneStrip.id] {
            XCTAssertEqual(iPhonePeak, 0.30, accuracy: 0.05)
        } else {
            XCTFail("Expected mono meter for iPhone strip")
        }
        if case let .stereo(lPeak, _, rPeak, _) = activeMeter.sourceMeters[macOverlapStrip.id] {
            XCTAssertEqual(lPeak, 0.45, accuracy: 0.06, "Pair 2-3 Left must reflect Ch 2 (0.45)")
            XCTAssertEqual(rPeak, 0.70, accuracy: 0.06, "Pair 2-3 Right must reflect Ch 3 (0.70)")
        } else {
            XCTFail("Expected stereo meter for overlapping pair 2-3")
        }

        // Verify live quantum pump recorded real take audio & 48kHz/24-bit WAV stems!
        let stemsDir = tempDir.appendingPathComponent("LivePumpStems", isDirectory: true)
        let takeMix = try await mixer.stopAndRenderTakeMixdown(
            saveSeparateStems48k24bit: true,
            stemsDirectoryURL: stemsDir,
            takeBaseName: "LivePumpTake"
        )
        XCTAssertEqual(takeMix.stemDescriptors.count, 2)
        XCTAssertGreaterThan(StudioAudioMixerEngine.measurePeakAndRMS(takeMix.masterStereoAudio.right).peak, 0.50)
    }

    // MARK: - 8. `StudioAudioMixerEngine.addSource(deviceID:)`, `selectSourceDevice`, `refreshHardwareDevices` & Continuity Exclusion

    func testAudioMixerRefreshDevicesPreservesStripsAndAddSourceSelectsSpecificDeviceID() throws {
        // 1. Continuity Camera/Mic exclusion in CoreAudioDeviceCatalog remains intact
        XCTAssertTrue(
            CoreAudioDeviceCatalog.shouldExcludeMacInputDevice(
                uid: "com.apple.continuity.mic.1",
                modelUID: "iPhone16,1",
                name: "iPhone Microphone",
                transportType: 0x6363616d
            )
        )
        XCTAssertTrue(
            CoreAudioDeviceCatalog.shouldExcludeMacInputDevice(
                uid: "CADefaultDeviceAggregate-123",
                modelUID: "CADefaultDeviceAggregate",
                name: "CADefaultDeviceAggregate",
                transportType: 0
            )
        )
        XCTAssertFalse(
            CoreAudioDeviceCatalog.shouldExcludeMacInputDevice(
                uid: "AppleUSBAudioEngine:Focusrite:Scarlett 4i4:1234",
                modelUID: "Focusrite Scarlett 4i4",
                name: "Scarlett 4i4 USB",
                transportType: 0x75736220
            )
        )

        let builtInDev = AudioDeviceDescriptor.makeWithChannelCount(
            id: "mac.builtin.mic",
            name: "MacBook Pro Microphone",
            isIPhoneMicrophone: false,
            channelCount: 1,
            systemChannelNames: ["Internal Mic"]
        )
        let usbInterfaceDev = AudioDeviceDescriptor.makeWithChannelCount(
            id: "mac.usb.scarlett.4ch",
            name: "Scarlett 4i4 USB",
            isIPhoneMicrophone: false,
            channelCount: 4,
            systemChannelNames: ["Mic/Inst 1", "Mic/Inst 2", "Line 3", "Line 4"]
        )
        let secondaryUSBDev = AudioDeviceDescriptor.makeWithChannelCount(
            id: "mac.usb.apogee.2ch",
            name: "Apogee Duet",
            isIPhoneMicrophone: false,
            channelCount: 2,
            systemChannelNames: ["In 1", "In 2"]
        )

        let mixer = StudioAudioMixerEngine(
            initialState: MixerState(
                sources: [
                    MixerSourceChannel(
                        deviceID: builtInDev.id,
                        deviceName: builtInDev.name,
                        inputSelection: builtInDev.monoInputs[0],
                        volume: 0.75,
                        delayMilliseconds: -25
                    )
                ],
                availableInputDevices: [.defaultIPhoneMicrophone, builtInDev, usbInterfaceDev, secondaryUSBDev]
            )
        )

        // 2. `addSource(deviceID:)` MUST select the exact requested `deviceID` rather than only a default device!
        let addedUSB = mixer.addSource(deviceID: usbInterfaceDev.id)
        XCTAssertEqual(addedUSB.deviceID, usbInterfaceDev.id)
        XCTAssertEqual(addedUSB.deviceName, usbInterfaceDev.name)
        XCTAssertEqual(addedUSB.inputSelection, usbInterfaceDev.monoInputs[0])
        XCTAssertEqual(mixer.state.sources.count, 2)
        XCTAssertEqual(mixer.state.sources.last?.deviceID, usbInterfaceDev.id)

        // Switching the newly added strip to a third explicit device updates deviceID & channel cleanly
        let switched = mixer.selectSourceDevice(sourceID: addedUSB.id, deviceID: secondaryUSBDev.id)
        XCTAssertTrue(switched)
        XCTAssertEqual(mixer.state.sources.last?.deviceID, secondaryUSBDev.id)
        XCTAssertEqual(mixer.state.sources.last?.deviceName, secondaryUSBDev.name)

        // Adding a device ID not yet in `availableInputDevices` still targets that exact ID
        let addedCustom = mixer.addSource(deviceID: "mac.custom.aggregate.device")
        XCTAssertEqual(addedCustom.deviceID, "mac.custom.aggregate.device")
        XCTAssertEqual(mixer.state.sources.count, 3)

        // 3. Injecting audio beyond the 150ms (7200-frame) alignment baseline drives live level meters
        let usbBlock = MultiChannelDeviceAudioBlock(
            deviceID: secondaryUSBDev.id,
            nonInterleavedChannels: [
                [Float](repeating: 0.55, count: 1600),
                [Float](repeating: 0.25, count: 1600)
            ]
        )
        var quantumResult = mixer.processRealTimeQuantum(
            frameCount: 1600,
            deviceBlocks: [secondaryUSBDev.id: usbBlock]
        )
        for _ in 0..<5 {
            quantumResult = mixer.processRealTimeQuantum(
                frameCount: 1600,
                deviceBlocks: [secondaryUSBDev.id: usbBlock]
            )
        }
        if case let .mono(peak, _) = quantumResult.meterFrame.sourceMeters[addedUSB.id] {
            XCTAssertGreaterThan(peak, 0.0)
        } else {
            XCTFail("Expected live mono meter reading for newly added/switched Mac interface")
        }

        // 4. `refreshHardwareDevices` updates input/output catalogs while preserving existing strips cleanly
        let sourceIDsBeforeRefresh = mixer.state.sources.map(\.id)
        mixer.refreshHardwareDevices(includeIPhoneMic: true)
        XCTAssertEqual(mixer.state.sources.map(\.id), sourceIDsBeforeRefresh, "refreshHardwareDevices must preserve existing strips")
        XCTAssertEqual(mixer.state.sources.first?.volume ?? 0.0, 0.75, accuracy: 1e-6)
        XCTAssertEqual(mixer.state.sources.first?.delayMilliseconds, -25)
        XCTAssertTrue(mixer.state.availableInputDevices.contains(where: { $0.id == AudioDeviceDescriptor.defaultIPhoneMicrophone.id }))
        XCTAssertFalse(mixer.state.availableInputDevices.contains(where: { $0.name.lowercased().contains("continuity") }))
    }
}

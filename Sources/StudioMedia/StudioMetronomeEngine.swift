import Foundation
import StudioCore

// MARK: - 9-Sound Sample-Accurate Studio Percussion Synthesizer (`MetronomeSoundSynthesizer`)

public enum MetronomeSoundSynthesizer {
    /// Synthesizes a single sample-accurate studio metronome voice at `sampleRate` (`48 kHz` standard).
    /// Every one of the 9 `MetronomeSound` voices has a distinct acoustic synthesis model, envelope,
    /// and spectral centroid, with clear timbral & dynamic differentiation between accented and unaccented beats.
    public static func synthesizeClick(
        sound: MetronomeSound,
        isAccented: Bool,
        volume: Double = 1.0,
        sampleRate: Double = StudioMediaConstants.stemSampleRateHz
    ) -> [Float] {
        let sr = max(8_000.0, sampleRate)
        let baseGain = Float(min(max(volume, 0.0), 1.0)) * (isAccented ? 0.92 : 0.64)
        guard baseGain > 1e-6 else { return [] }

        switch sound {
        case .wood:
            // 1. Wood: Dual-mode pitched woodblock resonance (35 ms)
            let dur = 0.036
            let count = Int(dur * sr)
            let f1 = isAccented ? 1320.0 : 880.0
            let f2 = f1 * 1.56
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let attack = min(1.0, t / 0.0008)
                let env1 = exp(-t / 0.0075)
                let env2 = exp(-t / 0.0038)
                let mallet = exp(-t / 0.0006) * sin(2.0 * .pi * 2600.0 * t) * 0.22
                let body = sin(2.0 * .pi * f1 * t) * env1 * 0.75 + sin(2.0 * .pi * f2 * t) * env2 * 0.35
                out[n] = clampSample(Float(attack * (body + mallet)) * baseGain)
            }
            return out

        case .digital:
            // 2. Digital: Crisp quartz crystal sine + odd-harmonic ping (28 ms)
            let dur = 0.028
            let count = Int(dur * sr)
            let f0 = isAccented ? 1560.0 : 1040.0
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let attack = min(1.0, t / 0.0010)
                let decay = exp(-t / 0.0068)
                let wave = 0.84 * sin(2.0 * .pi * f0 * t) + 0.16 * sin(2.0 * .pi * (f0 * 3.0) * t)
                out[n] = clampSample(Float(attack * decay * wave) * baseGain)
            }
            return out

        case .soft:
            // 3. Soft: Warm low-passed rounded studio pulse (8 ms raised-cosine attack, 46 ms total)
            let dur = 0.046
            let count = Int(dur * sr)
            let f0 = isAccented ? 660.0 : 460.0
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let attack: Double
                if t < 0.008 {
                    attack = 0.5 * (1.0 - cos(.pi * (t / 0.008)))
                } else {
                    attack = 1.0
                }
                let tail = exp(-max(0.0, t - 0.005) / 0.0115)
                let wave = sin(2.0 * .pi * f0 * t)
                out[n] = clampSample(Float(attack * tail * wave) * baseGain)
            }
            return out

        case .sharp:
            // 4. Sharp: Transient high-definition studio UREI-style click (18 ms)
            let dur = 0.018
            let count = Int(dur * sr)
            let f0 = isAccented ? 3100.0 : 2250.0
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let snap = exp(-t / 0.00045) * cos(2.0 * .pi * 4800.0 * t) * 0.55
                let ping = exp(-t / 0.0028) * sin(2.0 * .pi * f0 * t) * 0.70
                out[n] = clampSample(Float(snap + ping) * baseGain)
            }
            return out

        case .thin:
            // 5. Thin: Ultra-tight high-Q needle tick (12 ms, ~3.8-4.8 kHz)
            let dur = 0.012
            let count = Int(dur * sr)
            let f0 = isAccented ? 4650.0 : 3750.0
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let attack = min(1.0, t / 0.0003)
                let env = exp(-t / 0.0019)
                let wave = sin(2.0 * .pi * f0 * t)
                out[n] = clampSample(Float(attack * env * wave) * baseGain)
            }
            return out

        case .wide:
            // 6. Wide: Broadband multi-tone chordal click (32 ms)
            let dur = 0.032
            let count = Int(dur * sr)
            let root = isAccented ? 1180.0 : 820.0
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let attack = min(1.0, t / 0.0007)
                let env = exp(-t / 0.0075)
                let w1 = sin(2.0 * .pi * root * t) * 0.45
                let w2 = sin(2.0 * .pi * (root * 1.498) * t) * 0.33
                let w3 = sin(2.0 * .pi * (root * 2.245) * t) * 0.22
                out[n] = clampSample(Float(attack * env * (w1 + w2 + w3)) * baseGain)
            }
            return out

        case .kick:
            // 7. Kick: Punchy studio bass drum with exponential pitch sweep (150 Hz -> 48 Hz, 110 ms)
            let dur = 0.110
            let count = Int(dur * sr)
            let fStart = isAccented ? 185.0 : 145.0
            let fEnd = isAccented ? 52.0 : 46.0
            var phase = 0.0
            var out = [Float](repeating: 0.0, count: count)
            for n in 0..<count {
                let t = Double(n) / sr
                let instFreq = fEnd + (fStart - fEnd) * exp(-t / 0.014)
                phase += (2.0 * .pi * instFreq) / sr
                let attack = min(1.0, t / 0.0012)
                let bodyEnv = exp(-t / 0.036)
                let beater = exp(-t / 0.0015) * sin(2.0 * .pi * 1600.0 * t) * 0.18
                out[n] = clampSample(Float(attack * (sin(phase) * bodyEnv * 0.90 + beater)) * baseGain)
            }
            return out

        case .snare:
            // 8. Snare: Tuned drum shell (190 Hz) + bandpass-filtered (1.8 kHz) crisp snare wire burst (95 ms)
            let dur = 0.095
            let count = Int(dur * sr)
            let bodyFreq = isAccented ? 215.0 : 185.0
            var rngState: UInt64 = isAccented ? 0xA5A5_1234_F00D_CAFE : 0x5A5A_8765_BEEF_1111

            // 2-pole resonant bandpass biquad centered at 2200 Hz (Q = 1.1) for realistic snare wires
            let w0 = 2.0 * .pi * 2200.0 / sr
            let alpha = sin(w0) / (2.0 * 1.1)
            let b0 = alpha
            let b1 = 0.0
            let b2 = -alpha
            let a0 = 1.0 + alpha
            let a1 = -2.0 * cos(w0)
            let a2 = 1.0 - alpha

            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            var out = [Float](repeating: 0.0, count: count)

            for n in 0..<count {
                let t = Double(n) / sr
                rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
                let white = (Double(Int64(bitPattern: rngState)) / Double(Int64.max))

                let bp = (b0 * white + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0
                x2 = x1; x1 = white
                y2 = y1; y1 = bp

                let attack = min(1.0, t / 0.0008)
                let shell = sin(2.0 * .pi * bodyFreq * t) * exp(-t / 0.016) * 0.45
                let wires = bp * exp(-t / (isAccented ? 0.026 : 0.020)) * 0.85
                out[n] = clampSample(Float(attack * (shell + wires)) * baseGain)
            }
            return out

        case .hiHat:
            // 9. Hi-Hat: 6-oscillator non-harmonic metallic square-wave bank high-passed at 6.8 kHz (45ms / 80ms)
            let dur = isAccented ? 0.080 : 0.045
            let count = Int(dur * sr)
            let freqs: [Double] = isAccented
                ? [245.0, 358.2, 436.7, 612.4, 748.9, 1015.3]
                : [218.0, 319.5, 389.1, 546.8, 667.2, 905.4]

            // 2-pole Butterworth high-pass biquad at 6800 Hz
            let cutoff = min(6800.0, sr * 0.40)
            let w0 = 2.0 * .pi * cutoff / sr
            let cosW = cos(w0)
            let alpha = sin(w0) / sqrt(2.0)
            let b0 = (1.0 + cosW) * 0.5
            let b1 = -(1.0 + cosW)
            let b2 = (1.0 + cosW) * 0.5
            let a0 = 1.0 + alpha
            let a1 = -2.0 * cosW
            let a2 = 1.0 - alpha

            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            var phases = [Double](repeating: 0.0, count: freqs.count)
            var out = [Float](repeating: 0.0, count: count)

            for n in 0..<count {
                let t = Double(n) / sr
                var metalSum = 0.0
                for idx in 0..<freqs.count {
                    phases[idx] += freqs[idx] / sr
                    if phases[idx] >= 1.0 { phases[idx] -= 1.0 }
                    metalSum += (phases[idx] < 0.5) ? 1.0 : -1.0
                }
                metalSum /= Double(freqs.count)

                let hp = (b0 * metalSum + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0
                x2 = x1; x1 = metalSum
                y2 = y1; y1 = hp

                let attack = min(1.0, t / 0.0006)
                let decayTau = isAccented ? 0.020 : 0.010
                let env = exp(-t / decayTau)
                out[n] = clampSample(Float(attack * env * hp * 1.45) * baseGain)
            }
            return out
        }
    }

    /// Computes the power-weighted FFT spectral centroid in Hz for automated timbral verification.
    public static func computeSpectralCentroidHz(_ samples: [Float], sampleRate: Double = 48_000.0) -> Double {
        guard samples.count >= 16 else { return 0.0 }
        let n = 2048
        var weightedFreqSum = 0.0
        var totalMagSum = 0.0
        let count = min(samples.count, n)
        let halfBins = n / 2

        for bin in 1..<halfBins {
            let omega = 2.0 * .pi * Double(bin) / Double(n)
            var re = 0.0
            var im = 0.0
            for k in 0..<count {
                let s = Double(samples[k])
                let angle = omega * Double(k)
                re += s * cos(angle)
                im -= s * sin(angle)
            }
            let power = re * re + im * im
            let freq = Double(bin) * sampleRate / Double(n)
            weightedFreqSum += freq * power
            totalMagSum += power
        }
        guard totalMagSum > 1e-12 else { return 0.0 }
        return weightedFreqSum / totalMagSum
    }

    @inline(__always)
    private static func clampSample(_ x: Float) -> Float {
        min(1.0, max(-1.0, x))
    }
}

// MARK: - Live & Take-Interval Sample-Accurate Metronome Engine (`StudioMetronomeEngine`)

public final class StudioMetronomeEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var configurationValue: MetronomeConfiguration

    // Live monitoring sample-accurate phase state
    private var liveSampleRate: Double
    private var samplesUntilNextBeat: Int = 0
    private var currentBeatIndexInBar: Int = 0
    private var activeVoiceTail: [Float] = []
    private var activeVoiceCursor: Int = 0

    // Active take interval tracking (`[MetronomeActiveInterval]`)
    private var isTrackingTake: Bool = false
    private var isTakePaused: Bool = false
    private var recordedIntervalsValue: [MetronomeActiveInterval] = []
    private var openIntervalStartIndex: Int?

    public init(
        configuration: MetronomeConfiguration = MetronomeConfiguration(),
        sampleRate: Double = StudioMediaConstants.stemSampleRateHz
    ) {
        self.configurationValue = configuration
        self.liveSampleRate = max(8_000.0, sampleRate)
    }

    public var configuration: MetronomeConfiguration {
        lock.withLock { configurationValue }
    }

    public var recordedTakeIntervals: [MetronomeActiveInterval] {
        lock.withLock { recordedIntervalsValue }
    }

    // MARK: - Live Configuration & Mid-Take Interval Recording

    public func updateConfiguration(
        _ newConfig: MetronomeConfiguration,
        atTakeTimeSeconds takeTimeSeconds: Double? = nil
    ) {
        lock.withLock {
            let previous = configurationValue
            configurationValue = newConfig

            if !newConfig.isRunning {
                samplesUntilNextBeat = 0
                currentBeatIndexInBar = 0
                activeVoiceTail.removeAll(keepingCapacity: true)
                activeVoiceCursor = 0
            } else if !previous.isRunning {
                // Starting fresh on Beat 1 immediately!
                samplesUntilNextBeat = 0
                currentBeatIndexInBar = 0
            }

            guard isTrackingTake, !isTakePaused, let t = takeTimeSeconds else { return }
            let clampedT = max(0.0, t)

            let musicalParamsChanged = (previous.activeBPM != newConfig.activeBPM)
                || (previous.beatsPerBar != newConfig.beatsPerBar)
                || (previous.accentedBeats != newConfig.accentedBeats)
                || (previous.sound != newConfig.sound)
                || (abs(previous.volume - newConfig.volume) > 1e-4)

            if previous.isRunning && !newConfig.isRunning {
                closeOpenIntervalLocked(at: clampedT)
            } else if !previous.isRunning && newConfig.isRunning {
                openNewIntervalLocked(at: clampedT, config: newConfig)
            } else if newConfig.isRunning && musicalParamsChanged {
                closeOpenIntervalLocked(at: clampedT)
                openNewIntervalLocked(at: clampedT, config: newConfig)
            }
        }
    }

    public func setRunning(_ running: Bool, atTakeTimeSeconds takeTimeSeconds: Double? = nil) {
        var updated = configuration
        updated.isRunning = running
        updateConfiguration(updated, atTakeTimeSeconds: takeTimeSeconds)
    }

    public func startTakeTracking(at initialTakeTimeSeconds: Double = 0.0) {
        lock.withLock {
            recordedIntervalsValue.removeAll()
            openIntervalStartIndex = nil
            isTrackingTake = true
            isTakePaused = false
            if configurationValue.isRunning {
                openNewIntervalLocked(at: max(0.0, initialTakeTimeSeconds), config: configurationValue)
            }
        }
    }

    public func pauseTakeTracking(at takeTimeSeconds: Double) {
        lock.withLock {
            guard isTrackingTake, !isTakePaused else { return }
            isTakePaused = true
            closeOpenIntervalLocked(at: max(0.0, takeTimeSeconds))
        }
    }

    public func resumeTakeTracking(at takeTimeSeconds: Double) {
        lock.withLock {
            guard isTrackingTake, isTakePaused else { return }
            isTakePaused = false
            if configurationValue.isRunning {
                openNewIntervalLocked(at: max(0.0, takeTimeSeconds), config: configurationValue)
            }
        }
    }

    @discardableResult
    public func finishTakeTracking(at finalTakeTimeSeconds: Double) -> [MetronomeActiveInterval] {
        lock.withLock {
            if isTrackingTake {
                closeOpenIntervalLocked(at: max(0.0, finalTakeTimeSeconds))
            }
            isTrackingTake = false
            isTakePaused = false
            return recordedIntervalsValue
        }
    }

    // MARK: - Live Real-Time Sample-Accurate Block Generator

    public func renderLiveFrames(frameCount: Int, sampleRate: Double? = nil) -> [Float] {
        guard frameCount > 0 else { return [] }
        return lock.withLock {
            if let sr = sampleRate, sr > 8_000.0, abs(sr - liveSampleRate) > 1.0 {
                liveSampleRate = sr
            }
            let cfg = configurationValue
            guard cfg.isRunning else {
                return [Float](repeating: 0.0, count: frameCount)
            }

            let samplesPerBeat = max(
                24,
                Int(((60.0 / Double(MetronomeConfiguration.clampBPM(cfg.activeBPM))) * liveSampleRate).rounded())
            )
            let beatsPerBar = MetronomeConfiguration.clampBeats(cfg.beatsPerBar)
            let accents = MetronomeConfiguration.normalizedAccents(cfg.accentedBeats, beatsPerBar: beatsPerBar)

            var output = [Float](repeating: 0.0, count: frameCount)
            for i in 0..<frameCount {
                if samplesUntilNextBeat <= 0 {
                    let beatIdx = currentBeatIndexInBar % beatsPerBar
                    let isAccented = accents[beatIdx]
                    activeVoiceTail = MetronomeSoundSynthesizer.synthesizeClick(
                        sound: cfg.sound,
                        isAccented: isAccented,
                        volume: cfg.volume,
                        sampleRate: liveSampleRate
                    )
                    activeVoiceCursor = 0
                    currentBeatIndexInBar = (beatIdx + 1) % beatsPerBar
                    samplesUntilNextBeat = samplesPerBeat
                }

                if activeVoiceCursor < activeVoiceTail.count {
                    output[i] = activeVoiceTail[activeVoiceCursor]
                    activeVoiceCursor += 1
                }
                samplesUntilNextBeat -= 1
            }
            return output
        }
    }

    // MARK: - Deterministic Sample-Exact Take Interval Track & 48kHz/24-Bit Stem Renderer

    /// Renders a complete sample-aligned mono metronome track over `[0, totalDurationSeconds)`
    /// honoring every `MetronomeActiveInterval` ON/OFF window with pure digital silence outside active intervals!
    public static func renderIntervalsTrack(
        intervals: [MetronomeActiveInterval],
        totalDurationSeconds: Double,
        sampleRate: Double = StudioMediaConstants.stemSampleRateHz
    ) -> [Float] {
        let sr = max(8_000.0, sampleRate)
        let totalSamples = max(0, Int((max(0.0, totalDurationSeconds) * sr).rounded()))
        guard totalSamples > 0, !intervals.isEmpty else {
            return [Float](repeating: 0.0, count: totalSamples)
        }

        var output = [Float](repeating: 0.0, count: totalSamples)

        for interval in intervals {
            let startSec = max(0.0, interval.startTakeTimeSeconds)
            let endSec = min(totalDurationSeconds, interval.endTakeTimeSeconds ?? totalDurationSeconds)
            guard endSec > startSec else { continue }

            let startSample = min(totalSamples, max(0, Int((startSec * sr).rounded())))
            let endSample = min(totalSamples, max(startSample, Int((endSec * sr).rounded())))
            guard endSample > startSample else { continue }

            let bpm = MetronomeConfiguration.clampBPM(interval.bpm)
            let beatsPerBar = MetronomeConfiguration.clampBeats(interval.beatsPerBar)
            let accents = MetronomeConfiguration.normalizedAccents(interval.accentedBeats, beatsPerBar: beatsPerBar)
            let beatPeriodSeconds = 60.0 / Double(bpm)

            // Pre-synthesize accented & unaccented clicks for this interval
            let accentedClick = MetronomeSoundSynthesizer.synthesizeClick(
                sound: interval.sound,
                isAccented: true,
                volume: interval.volume,
                sampleRate: sr
            )
            let unaccentedClick = MetronomeSoundSynthesizer.synthesizeClick(
                sound: interval.sound,
                isAccented: false,
                volume: interval.volume,
                sampleRate: sr
            )

            var beatNumber = 0
            while true {
                let beatTimeSec = startSec + Double(beatNumber) * beatPeriodSeconds
                let beatStartSample = Int((beatTimeSec * sr).rounded())
                if beatStartSample >= endSample {
                    break
                }

                let beatInBar = beatNumber % beatsPerBar
                let voice = accents[beatInBar] ? accentedClick : unaccentedClick
                // Hard-truncate click at `endSample` so toggling OFF mid-take produces immediate pure silence!
                let copyEnd = min(endSample, beatStartSample + voice.count)
                if copyEnd > beatStartSample {
                    for s in beatStartSample..<copyEnd {
                        let mixed = output[s] + voice[s - beatStartSample]
                        output[s] = min(1.0, max(-1.0, mixed))
                    }
                }
                beatNumber += 1
            }
        }

        return output
    }

    /// Writes a dedicated `48 kHz / 24-bit` `<TakeName>_Metronome.wav` stem file for the recorded take intervals.
    public static func writeMetronomeStem48k24Bit(
        intervals: [MetronomeActiveInterval],
        totalDurationSeconds: Double,
        destinationURL: URL
    ) throws -> TakeStemDescriptor {
        let samples48k = renderIntervalsTrack(
            intervals: intervals,
            totalDurationSeconds: totalDurationSeconds,
            sampleRate: StudioMediaConstants.stemSampleRateHz
        )
        try StemFileWriter.writeWAVFile(
            channels: [samples48k],
            sampleRate: Int(StudioMediaConstants.stemSampleRateHz),
            bitDepth: StudioMediaConstants.stemBitDepth,
            to: destinationURL
        )
        return TakeStemDescriptor(
            sourceName: "Metronome",
            filePath: destinationURL.path,
            isMetronome: true,
            sampleRateHz: 48_000,
            bitDepth: 24
        )
    }

    private func openNewIntervalLocked(at timeSec: Double, config: MetronomeConfiguration) {
        let interval = MetronomeActiveInterval(
            startTakeTimeSeconds: timeSec,
            endTakeTimeSeconds: nil,
            bpm: config.activeBPM,
            beatsPerBar: config.beatsPerBar,
            accentedBeats: config.accentedBeats,
            sound: config.sound,
            volume: config.volume
        )
        recordedIntervalsValue.append(interval)
        openIntervalStartIndex = recordedIntervalsValue.count - 1
    }

    private func closeOpenIntervalLocked(at timeSec: Double) {
        guard let idx = openIntervalStartIndex, idx >= 0, idx < recordedIntervalsValue.count else {
            openIntervalStartIndex = nil
            return
        }
        let clampedEnd = max(recordedIntervalsValue[idx].startTakeTimeSeconds, timeSec)
        recordedIntervalsValue[idx].endTakeTimeSeconds = clampedEnd
        if clampedEnd - recordedIntervalsValue[idx].startTakeTimeSeconds < 1e-4 {
            recordedIntervalsValue.remove(at: idx)
        }
        openIntervalStartIndex = nil
    }
}

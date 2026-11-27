import Foundation
@preconcurrency import Speech
import StudioCore

// MARK: - Post-Recording "Keep Speech" («Оставить речь») VAD & Smooth Ducking Processor (`KeepSpeechProcessor`)

public struct KeepSpeechConfiguration: Equatable, Sendable {
    public var preRollSeconds: Double
    public var postSpeechHoldSeconds: Double
    public var minGapMergeSeconds: Double
    public var attackSeconds: Double
    public var releaseSeconds: Double
    public var nonSpeechAttenuationDecibels: Double
    public var useOnDeviceSpeechRecognizerWhenAuthorized: Bool

    public init(
        preRollSeconds: Double = 0.120,
        postSpeechHoldSeconds: Double = 0.280,
        minGapMergeSeconds: Double = 0.160,
        attackSeconds: Double = 0.045,
        releaseSeconds: Double = 0.180,
        nonSpeechAttenuationDecibels: Double = -24.0,
        useOnDeviceSpeechRecognizerWhenAuthorized: Bool = true
    ) {
        self.preRollSeconds = max(0.0, preRollSeconds)
        self.postSpeechHoldSeconds = max(0.0, postSpeechHoldSeconds)
        self.minGapMergeSeconds = max(0.02, minGapMergeSeconds)
        self.attackSeconds = max(0.005, attackSeconds)
        self.releaseSeconds = max(0.010, releaseSeconds)
        self.nonSpeechAttenuationDecibels = min(-6.0, nonSpeechAttenuationDecibels)
        self.useOnDeviceSpeechRecognizerWhenAuthorized = useOnDeviceSpeechRecognizerWhenAuthorized
    }
}

public struct KeepSpeechAnalysisResult: Equatable, Sendable {
    public var detectedSpeechSegments: [TimeRangeSegment]
    public var paddedSpeechSegments: [TimeRangeSegment]
    public var usedSpeechRecognizerTimestamps: Bool

    public init(
        detectedSpeechSegments: [TimeRangeSegment],
        paddedSpeechSegments: [TimeRangeSegment],
        usedSpeechRecognizerTimestamps: Bool
    ) {
        self.detectedSpeechSegments = detectedSpeechSegments
        self.paddedSpeechSegments = paddedSpeechSegments
        self.usedSpeechRecognizerTimestamps = usedSpeechRecognizerTimestamps
    }
}

public final class KeepSpeechProcessor: @unchecked Sendable {
    public let configuration: KeepSpeechConfiguration

    public init(configuration: KeepSpeechConfiguration = KeepSpeechConfiguration()) {
        self.configuration = configuration
    }

    /// Detects speech intervals in a mono signal (fusing optional on-device `SFSpeechRecognizer` timestamps
    /// when `audioFileURL` is provided and Speech authorization is already granted) and applies a zero-click
    /// raised-cosine `-24 dB` soft ducking curve to non-speech segments.
    public func processMono(
        _ samples: [Float],
        sampleRate: Double = 48_000.0,
        audioFileURL: URL? = nil
    ) async -> (processedSamples: [Float], analysis: KeepSpeechAnalysisResult) {
        guard !samples.isEmpty, sampleRate > 1_000.0 else {
            return (samples, KeepSpeechAnalysisResult(detectedSpeechSegments: [], paddedSpeechSegments: [], usedSpeechRecognizerTimestamps: false))
        }

        let totalDuration = Double(samples.count) / sampleRate
        var rawSegments = Self.detectVocalFormantSpeechSegments(samples: samples, sampleRate: sampleRate)
        var usedSpeechFramework = false

        if configuration.useOnDeviceSpeechRecognizerWhenAuthorized,
           let fileURL = audioFileURL,
           let recognizerSegments = await Self.recognizeOnDeviceSpeechTimestampsIfAuthorized(at: fileURL),
           !recognizerSegments.isEmpty {
            rawSegments.append(contentsOf: recognizerSegments)
            usedSpeechFramework = true
        }

        let mergedCore = Self.mergeAndSortSegments(rawSegments, minGapSeconds: 0.06, totalDuration: totalDuration)
        let padded = Self.padAndCoalesceSegments(
            mergedCore,
            preRollSeconds: configuration.preRollSeconds,
            holdSeconds: configuration.postSpeechHoldSeconds,
            minGapSeconds: configuration.minGapMergeSeconds,
            totalDuration: totalDuration
        )

        let envelope = Self.buildSmoothRaisedCosineGainEnvelope(
            sampleCount: samples.count,
            sampleRate: sampleRate,
            activeSpeechSegments: padded,
            attackSeconds: configuration.attackSeconds,
            releaseSeconds: configuration.releaseSeconds,
            nonSpeechAttenuationDb: configuration.nonSpeechAttenuationDecibels
        )

        var output = [Float](repeating: 0.0, count: samples.count)
        for i in 0..<samples.count {
            output[i] = samples[i] * envelope[i]
        }

        let analysis = KeepSpeechAnalysisResult(
            detectedSpeechSegments: mergedCore,
            paddedSpeechSegments: padded,
            usedSpeechRecognizerTimestamps: usedSpeechFramework
        )
        return (output, analysis)
    }

    /// Processes a stereo source channel using a linked stereo speech detector so L/R stereo imaging never shifts.
    public func processStereo(
        left: [Float],
        right: [Float],
        sampleRate: Double = 48_000.0,
        audioFileURL: URL? = nil
    ) async -> (left: [Float], right: [Float], analysis: KeepSpeechAnalysisResult) {
        let count = min(left.count, right.count)
        guard count > 0 else {
            return (left, right, KeepSpeechAnalysisResult(detectedSpeechSegments: [], paddedSpeechSegments: [], usedSpeechRecognizerTimestamps: false))
        }

        var monoSum = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            monoSum[i] = 0.5 * (left[i] + right[i])
        }

        let totalDuration = Double(count) / sampleRate
        var rawSegments = Self.detectVocalFormantSpeechSegments(samples: monoSum, sampleRate: sampleRate)
        var usedSpeech = false

        if configuration.useOnDeviceSpeechRecognizerWhenAuthorized,
           let fileURL = audioFileURL,
           let recognizerSegments = await Self.recognizeOnDeviceSpeechTimestampsIfAuthorized(at: fileURL),
           !recognizerSegments.isEmpty {
            rawSegments.append(contentsOf: recognizerSegments)
            usedSpeech = true
        }

        let mergedCore = Self.mergeAndSortSegments(rawSegments, minGapSeconds: 0.06, totalDuration: totalDuration)
        let padded = Self.padAndCoalesceSegments(
            mergedCore,
            preRollSeconds: configuration.preRollSeconds,
            holdSeconds: configuration.postSpeechHoldSeconds,
            minGapSeconds: configuration.minGapMergeSeconds,
            totalDuration: totalDuration
        )

        let envelope = Self.buildSmoothRaisedCosineGainEnvelope(
            sampleCount: count,
            sampleRate: sampleRate,
            activeSpeechSegments: padded,
            attackSeconds: configuration.attackSeconds,
            releaseSeconds: configuration.releaseSeconds,
            nonSpeechAttenuationDb: configuration.nonSpeechAttenuationDecibels
        )

        var outL = left
        var outR = right
        for i in 0..<count {
            let g = envelope[i]
            outL[i] = left[i] * g
            outR[i] = right[i] * g
        }
        return (
            outL,
            outR,
            KeepSpeechAnalysisResult(
                detectedSpeechSegments: mergedCore,
                paddedSpeechSegments: padded,
                usedSpeechRecognizerTimestamps: usedSpeech
            )
        )
    }

    // MARK: - Spectral Vocal-Formant (`85 Hz – 3.4 kHz`) + Short-Time Energy + ZCR + Wiener Flatness VAD

    public static func detectVocalFormantSpeechSegments(
        samples: [Float],
        sampleRate: Double
    ) -> [TimeRangeSegment] {
        let frameLength = max(256, Int((0.020 * sampleRate).rounded())) // 20 ms
        let hopLength = max(128, Int((0.010 * sampleRate).rounded()))   // 10 ms
        guard samples.count >= frameLength else { return [] }

        let fftSize = 1024
        let binHz = sampleRate / Double(fftSize)
        let vocalMinBin = max(1, Int(ceil(85.0 / binHz)))
        let formantMinBin = max(vocalMinBin + 1, Int(ceil(260.0 / binHz)))
        let vocalMaxBin = min(fftSize / 2 - 1, Int(floor(3_400.0 / binHz)))
        let totalMaxBin = min(fftSize / 2 - 1, Int(floor(min(16_000.0, sampleRate * 0.45) / binHz)))

        var hann = [Float](repeating: 0.0, count: min(frameLength, fftSize))
        for i in 0..<hann.count {
            hann[i] = Float(0.5 * (1.0 - cos(2.0 * .pi * Double(i) / Double(max(1, hann.count - 1)))))
        }

        struct FrameFeatures {
            var timeSec: Double
            var rmsDb: Double
            var zcr: Double
            var vocalBandRatio: Double
            var formantBandRatio: Double
            var spectralFlatness: Double
        }

        var features: [FrameFeatures] = []
        features.reserveCapacity((samples.count - frameLength) / hopLength + 1)

        var real = [Float](repeating: 0.0, count: fftSize)
        var imag = [Float](repeating: 0.0, count: fftSize)

        var start = 0
        while start + frameLength <= samples.count {
            var sumSq: Double = 0.0
            var zeroCrossings = 0

            for i in 0..<frameLength {
                let s = samples[start + i]
                sumSq += Double(s * s)
                if i > 0 {
                    let prev = samples[start + i - 1]
                    if (s >= 0 && prev < 0) || (s < 0 && prev >= 0) {
                        zeroCrossings += 1
                    }
                }
            }

            let rms = sqrt(sumSq / Double(frameLength))
            let rmsDb = 20.0 * log10(max(rms, 1e-7))
            let zcr = Double(zeroCrossings) / Double(frameLength)

            for i in 0..<fftSize {
                if i < hann.count {
                    real[i] = samples[start + i] * hann[i]
                } else {
                    real[i] = 0.0
                }
                imag[i] = 0.0
            }

            FastRadix2FFT1024.forward(real: &real, imag: &imag)

            var totalEnergy = 1e-12
            var vocalEnergy = 0.0
            var formantEnergy = 0.0
            var logPowerSum = 0.0
            var arithmeticPowerSum = 0.0
            var vocalBinCount = 0

            for bin in 1...totalMaxBin {
                let p = Double(real[bin] * real[bin] + imag[bin] * imag[bin]) + 1e-14
                totalEnergy += p
                if bin >= vocalMinBin && bin <= vocalMaxBin {
                    vocalEnergy += p
                    logPowerSum += log(p)
                    arithmeticPowerSum += p
                    vocalBinCount += 1
                }
                if bin >= formantMinBin && bin <= vocalMaxBin {
                    formantEnergy += p
                }
            }

            let vocalRatio = vocalEnergy / totalEnergy
            let formantRatio = formantEnergy / totalEnergy
            let flatness: Double
            if vocalBinCount > 0 && arithmeticPowerSum > 1e-12 {
                let geomMean = exp(logPowerSum / Double(vocalBinCount))
                let arithMean = arithmeticPowerSum / Double(vocalBinCount)
                flatness = min(1.0, max(0.0, geomMean / arithMean))
            } else {
                flatness = 1.0
            }

            features.append(
                FrameFeatures(
                    timeSec: Double(start) / sampleRate,
                    rmsDb: rmsDb,
                    zcr: zcr,
                    vocalBandRatio: vocalRatio,
                    formantBandRatio: formantRatio,
                    spectralFlatness: flatness
                )
            )
            start += hopLength
        }

        guard !features.isEmpty else { return [] }

        // Estimate stationary background noise floor from bottom 20th percentile of frame RMS
        let sortedDb = features.map(\.rmsDb).sorted()
        let p20Index = min(sortedDb.count - 1, max(0, Int(Double(sortedDb.count) * 0.20)))
        let adaptiveNoiseFloorDb = min(-26.0, max(-65.0, sortedDb[p20Index]))

        var isSpeechFrame = [Bool](repeating: false, count: features.count)
        for (idx, f) in features.enumerated() {
            let snrDb = f.rmsDb - adaptiveNoiseFloorDb
            // Voiced vowel/nasal/approximant core: strong 85 Hz - 3.4 kHz formant band + harmonic structure
            let isVoicedFormant = snrDb >= 6.5
                && f.rmsDb >= -48.0
                && f.vocalBandRatio >= 0.48
                && f.formantBandRatio >= 0.10
                && f.spectralFlatness <= 0.56
                && f.zcr <= 0.35

            // Unvoiced consonant / fricative burst clearly above noise floor
            let isClearConsonant = snrDb >= 13.0
                && f.rmsDb >= -42.0
                && f.formantBandRatio >= 0.22
                && f.spectralFlatness <= 0.65
                && f.zcr >= 0.04 && f.zcr <= 0.45

            isSpeechFrame[idx] = isVoicedFormant || isClearConsonant
        }

        // Require at least 4 contiguous frames (~40 ms) to suppress single-frame clicks
        let minConsecutiveFrames = max(3, Int((0.040 * sampleRate) / Double(hopLength)))
        let frameDurSec = Double(frameLength) / sampleRate
        let hopDurSec = Double(hopLength) / sampleRate

        var segments: [TimeRangeSegment] = []
        var idx = 0
        while idx < isSpeechFrame.count {
            if isSpeechFrame[idx] {
                var endIdx = idx
                while endIdx + 1 < isSpeechFrame.count && isSpeechFrame[endIdx + 1] {
                    endIdx += 1
                }
                let runLength = endIdx - idx + 1
                if runLength >= minConsecutiveFrames {
                    let segStart = features[idx].timeSec
                    let segEnd = features[endIdx].timeSec + frameDurSec
                    segments.append(TimeRangeSegment(startSeconds: segStart, endSeconds: segEnd))
                }
                idx = endIdx + 1
            } else {
                idx += 1
            }
        }
        _ = hopDurSec
        return segments
    }

    // MARK: - Optional On-Device `SFSpeechRecognizer` Segment Fusion

    private static func recognizeOnDeviceSpeechTimestampsIfAuthorized(at audioURL: URL) async -> [TimeRangeSegment]? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return nil
        }
        guard let recognizer = SFSpeechRecognizer(),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            return nil
        }

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false

        return await withCheckedContinuation { continuation in
            final class ResumeGate: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func claim() -> Bool {
                    lock.withLock {
                        if resumed { return false }
                        resumed = true
                        return true
                    }
                }
            }
            let gate = ResumeGate()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    _ = error
                    if gate.claim() {
                        continuation.resume(returning: nil)
                    }
                    return
                }
                guard let result, result.isFinal else { return }
                let segs = result.bestTranscription.segments.map { seg in
                    TimeRangeSegment(
                        startSeconds: seg.timestamp,
                        endSeconds: seg.timestamp + max(0.05, seg.duration)
                    )
                }
                if gate.claim() {
                    continuation.resume(returning: segs)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
                if gate.claim() {
                    task.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Segment Merging & Smooth Raised-Cosine Gain Envelope (`45 ms` Attack / `180 ms` Release)

    public static func mergeAndSortSegments(
        _ raw: [TimeRangeSegment],
        minGapSeconds: Double,
        totalDuration: Double
    ) -> [TimeRangeSegment] {
        let valid = raw
            .map { TimeRangeSegment(startSeconds: max(0.0, $0.startSeconds), endSeconds: min(totalDuration, $0.endSeconds)) }
            .filter { $0.durationSeconds > 0.005 }
            .sorted { $0.startSeconds < $1.startSeconds }

        guard var current = valid.first else { return [] }
        var merged: [TimeRangeSegment] = []
        for next in valid.dropFirst() {
            if next.startSeconds <= current.endSeconds + minGapSeconds {
                current.endSeconds = max(current.endSeconds, next.endSeconds)
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    public static func padAndCoalesceSegments(
        _ segments: [TimeRangeSegment],
        preRollSeconds: Double,
        holdSeconds: Double,
        minGapSeconds: Double,
        totalDuration: Double
    ) -> [TimeRangeSegment] {
        let padded = segments.map { seg in
            TimeRangeSegment(
                startSeconds: max(0.0, seg.startSeconds - preRollSeconds),
                endSeconds: min(totalDuration, seg.endSeconds + holdSeconds)
            )
        }
        return mergeAndSortSegments(padded, minGapSeconds: minGapSeconds, totalDuration: totalDuration)
    }

    public static func buildSmoothRaisedCosineGainEnvelope(
        sampleCount: Int,
        sampleRate: Double,
        activeSpeechSegments: [TimeRangeSegment],
        attackSeconds: Double,
        releaseSeconds: Double,
        nonSpeechAttenuationDb: Double
    ) -> [Float] {
        guard sampleCount > 0 else { return [] }
        let floorGain = Float(pow(10.0, nonSpeechAttenuationDb / 20.0))
        if activeSpeechSegments.isEmpty {
            return [Float](repeating: floorGain, count: sampleCount)
        }

        let attackSamples = max(1, Int((attackSeconds * sampleRate).rounded()))
        let releaseSamples = max(1, Int((releaseSeconds * sampleRate).rounded()))

        var envelope = [Float](repeating: floorGain, count: sampleCount)

        for seg in activeSpeechSegments {
            let speechStartIdx = min(sampleCount, max(0, Int((seg.startSeconds * sampleRate).rounded())))
            let speechEndIdx = min(sampleCount, max(speechStartIdx, Int((seg.endSeconds * sampleRate).rounded())))

            // 1. Unity 1.0 gain inside the padded speech window
            if speechEndIdx > speechStartIdx {
                for i in speechStartIdx..<speechEndIdx {
                    envelope[i] = 1.0
                }
            }

            // 2. Smooth raised-cosine attack ramp leading UP TO speechStartIdx
            let rampInStart = max(0, speechStartIdx - attackSamples)
            let actualAttackLen = speechStartIdx - rampInStart
            if actualAttackLen > 0 {
                for k in 0..<actualAttackLen {
                    let phase = Double(k + 1) / Double(actualAttackLen + 1)
                    let rc = Float(0.5 * (1.0 - cos(.pi * phase)))
                    let g = floorGain + (1.0 - floorGain) * rc
                    let idx = rampInStart + k
                    if g > envelope[idx] {
                        envelope[idx] = g
                    }
                }
            }

            // 3. Smooth raised-cosine release ramp trailing AFTER speechEndIdx
            let rampOutEnd = min(sampleCount, speechEndIdx + releaseSamples)
            let actualReleaseLen = rampOutEnd - speechEndIdx
            if actualReleaseLen > 0 {
                for k in 0..<actualReleaseLen {
                    let phase = Double(k + 1) / Double(actualReleaseLen + 1)
                    let rc = Float(0.5 * (1.0 + cos(.pi * phase)))
                    let g = floorGain + (1.0 - floorGain) * rc
                    let idx = speechEndIdx + k
                    if g > envelope[idx] {
                        envelope[idx] = g
                    }
                }
            }
        }

        return envelope
    }
}

// MARK: - Deterministic Zero-Allocation 1024-Point In-Place Radix-2 FFT

private enum FastRadix2FFT1024 {
    static let n = 1024
    static let log2N = 10

    static let bitReversedIndices: [Int] = {
        var table = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var rev = 0
            var x = i
            for _ in 0..<log2N {
                rev = (rev << 1) | (x & 1)
                x >>= 1
            }
            table[i] = rev
        }
        return table
    }()

    static func forward(real: inout [Float], imag: inout [Float]) {
        for i in 0..<n {
            let j = bitReversedIndices[i]
            if i < j {
                real.swapAt(i, j)
                imag.swapAt(i, j)
            }
        }

        var halfSize = 1
        while halfSize < n {
            let step = halfSize * 2
            let thetaStep = -.pi / Double(halfSize)
            let wStepR = Float(cos(thetaStep))
            let wStepI = Float(sin(thetaStep))

            var group = 0
            while group < n {
                var wr: Float = 1.0
                var wi: Float = 0.0
                for pair in 0..<halfSize {
                    let even = group + pair
                    let odd = even + halfSize
                    let tr = wr * real[odd] - wi * imag[odd]
                    let ti = wr * imag[odd] + wi * real[odd]

                    real[odd] = real[even] - tr
                    imag[odd] = imag[even] - ti
                    real[even] += tr
                    imag[even] += ti

                    let nextWr = wr * wStepR - wi * wStepI
                    wi = wr * wStepI + wi * wStepR
                    wr = nextWr
                }
                group += step
            }
            halfSize = step
        }
    }
}

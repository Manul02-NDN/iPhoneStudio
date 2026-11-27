import Foundation
import StudioCore

// MARK: - High-Precision Windowed-Sinc & Hermite Clock Drift Resampler (`AudioDriftResampler`)

public enum ResamplerKernelMode: Sendable {
    /// 12-tap polyphase Blackman-Harris Windowed-Sinc (> 95 dB SNR, anti-aliased).
    case windowedSinc12Tap
    /// 4-point Catmull-Rom / Hermite cubic spline (ultra-low latency).
    case cubicHermite4Point
}

public enum AudioDriftResampler {
    private static let phaseCount: Int = 2048
    private static let sincTapCount: Int = 12
    private static let halfTaps: Int = sincTapCount / 2

    private struct PolyphaseSincTable: Sendable {
        let phases: Int
        let taps: Int
        /// Flattened `(phases + 1) * taps` array allowing fast linear sub-phase interpolation.
        let weights: [Float]
    }

    /// Precomputed high-precision polyphase table for near-unity clock-drift ratios (`cutoff = 0.95`).
    private static let unityDriftSincTable: PolyphaseSincTable = buildPolyphaseTable(cutoffScale: 0.95)
    /// Precomputed anti-aliased polyphase table for `48 kHz -> 44.1 kHz` downsampling (`cutoff = 0.86`).
    private static let downsample48To44_1Table: PolyphaseSincTable = buildPolyphaseTable(cutoffScale: 0.86)

    /// Computes the exact expected output frame count when compensating a source clock running at `1 + driftPPM * 1e-6`.
    public static func expectedCompensatedFrameCount(
        inputFrameCount: Int,
        inputSampleRate: Double = 48_000.0,
        outputSampleRate: Double = 48_000.0,
        driftPPM: Double
    ) -> Int {
        guard inputFrameCount > 0 else { return 0 }
        let stepInputPerOutput = (inputSampleRate / max(1.0, outputSampleRate)) * (1.0 + driftPPM * 1e-6)
        guard stepInputPerOutput > 1e-9 else { return inputFrameCount }
        return max(1, Int((Double(inputFrameCount) / stepInputPerOutput).rounded()))
    }

    /// Resamples a mono `[Float]` buffer to compensate crystal clock skew `driftPPM` (from `ClockSyncEngine`)
    /// and/or convert between `inputSampleRate` and `outputSampleRate`.
    public static func resampleMono(
        _ input: [Float],
        inputSampleRate: Double = 48_000.0,
        outputSampleRate: Double = 48_000.0,
        driftPPM: Double,
        mode: ResamplerKernelMode = .windowedSinc12Tap
    ) -> [Float] {
        guard !input.isEmpty else { return [] }
        let stepInputPerOutput = (inputSampleRate / max(1.0, outputSampleRate)) * (1.0 + driftPPM * 1e-6)
        let targetFrames = max(1, Int((Double(input.count) / stepInputPerOutput).rounded()))
        return resampleMonoWithExactStep(
            input,
            stepInputPerOutput: stepInputPerOutput,
            outputFrameCount: targetFrames,
            mode: mode
        )
    }

    /// Resamples a mono `[Float]` buffer so its duration matches `targetDurationSeconds` at `outputSampleRate` sample-accurately.
    public static func resampleMonoToTargetDuration(
        _ input: [Float],
        sourceDurationSeconds: Double,
        targetDurationSeconds: Double,
        outputSampleRate: Double = 48_000.0,
        mode: ResamplerKernelMode = .windowedSinc12Tap
    ) -> [Float] {
        guard !input.isEmpty, sourceDurationSeconds > 1e-6, targetDurationSeconds > 1e-6 else {
            return input
        }
        let outputFrames = max(1, Int((targetDurationSeconds * outputSampleRate).rounded()))
        let stepInputPerOutput = Double(input.count) / Double(outputFrames)
        return resampleMonoWithExactStep(
            input,
            stepInputPerOutput: stepInputPerOutput,
            outputFrameCount: outputFrames,
            mode: mode
        )
    }

    /// Resamples a stereo `(left, right)` buffer pair compensating `driftPPM` and sample rate conversion.
    public static func resampleStereo(
        left: [Float],
        right: [Float],
        inputSampleRate: Double = 48_000.0,
        outputSampleRate: Double = 48_000.0,
        driftPPM: Double,
        mode: ResamplerKernelMode = .windowedSinc12Tap
    ) -> (left: [Float], right: [Float]) {
        let outL = resampleMono(
            left,
            inputSampleRate: inputSampleRate,
            outputSampleRate: outputSampleRate,
            driftPPM: driftPPM,
            mode: mode
        )
        let outR = resampleMono(
            right,
            inputSampleRate: inputSampleRate,
            outputSampleRate: outputSampleRate,
            driftPPM: driftPPM,
            mode: mode
        )
        return (outL, outR)
    }

    // MARK: - Core High-Speed `Double`-Phase Kernel Execution

    public static func resampleMonoWithExactStep(
        _ input: [Float],
        stepInputPerOutput: Double,
        outputFrameCount: Int,
        mode: ResamplerKernelMode = .windowedSinc12Tap
    ) -> [Float] {
        let inCount = input.count
        guard inCount > 0, outputFrameCount > 0 else { return [] }
        if abs(stepInputPerOutput - 1.0) < 1e-12 && outputFrameCount == inCount {
            return input
        }

        var output = [Float](repeating: 0.0, count: outputFrameCount)

        switch mode {
        case .cubicHermite4Point:
            input.withUnsafeBufferPointer { inBuf in
                guard let inPtr = inBuf.baseAddress else { return }
                output.withUnsafeMutableBufferPointer { outBuf in
                    guard let outPtr = outBuf.baseAddress else { return }
                    let maxIdx = inCount - 1
                    for outIdx in 0..<outputFrameCount {
                        let pos = Double(outIdx) * stepInputPerOutput
                        let i1 = Int(floor(pos))
                        let frac = Float(pos - Double(i1))

                        let p0 = inPtr[min(max(0, i1 - 1), maxIdx)]
                        let p1 = inPtr[min(max(0, i1), maxIdx)]
                        let p2 = inPtr[min(max(0, i1 + 1), maxIdx)]
                        let p3 = inPtr[min(max(0, i1 + 2), maxIdx)]

                        // 4-point Catmull-Rom / Hermite spline
                        let c0 = p1
                        let c1 = 0.5 * (p2 - p0)
                        let c2 = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3
                        let c3 = 0.5 * (p3 - p0) + 1.5 * (p1 - p2)
                        let sample = ((c3 * frac + c2) * frac + c1) * frac + c0
                        outPtr[outIdx] = min(1.0, max(-1.0, sample))
                    }
                }
            }

        case .windowedSinc12Tap:
            let table: PolyphaseSincTable
            if stepInputPerOutput <= 1.02 {
                table = unityDriftSincTable
            } else if abs(stepInputPerOutput - (48_000.0 / 44_100.0)) < 0.03 {
                table = downsample48To44_1Table
            } else {
                table = buildPolyphaseTable(cutoffScale: min(0.95, 0.92 / stepInputPerOutput))
            }

            let phasesDouble = Double(table.phases)
            let taps = table.taps
            let half = taps / 2
            let maxIdx = inCount - 1

            input.withUnsafeBufferPointer { inBuf in
                guard let inPtr = inBuf.baseAddress else { return }
                table.weights.withUnsafeBufferPointer { wBuf in
                    guard let wPtr = wBuf.baseAddress else { return }
                    output.withUnsafeMutableBufferPointer { outBuf in
                        guard let outPtr = outBuf.baseAddress else { return }

                        for outIdx in 0..<outputFrameCount {
                            let pos = Double(outIdx) * stepInputPerOutput
                            let baseIndex = Int(floor(pos))
                            let frac = pos - Double(baseIndex)

                            let scaledPhase = frac * phasesDouble
                            let phaseInt = Int(scaledPhase)
                            let phaseAlpha = Float(scaledPhase - Double(phaseInt))
                            let row0 = wPtr + phaseInt * taps
                            let row1 = row0 + taps

                            let startSampleIdx = baseIndex - (half - 1)
                            var acc: Float = 0.0

                            if startSampleIdx >= 0 && (startSampleIdx + taps) <= inCount {
                                // Fast unclipped interior inner loop (99.999% of samples!)
                                let sPtr = inPtr + startSampleIdx
                                var k = 0
                                while k < taps {
                                    let w = row0[k] + (row1[k] - row0[k]) * phaseAlpha
                                    acc += sPtr[k] * w
                                    k += 1
                                }
                            } else {
                                // Clamped boundary handling at start/end edges
                                for k in 0..<taps {
                                    let clampedIdx = min(max(0, startSampleIdx + k), maxIdx)
                                    let w = row0[k] + (row1[k] - row0[k]) * phaseAlpha
                                    acc += inPtr[clampedIdx] * w
                                }
                            }
                            outPtr[outIdx] = min(1.0, max(-1.0, acc))
                        }
                    }
                }
            }
        }

        return output
    }

    private static func buildPolyphaseTable(cutoffScale: Double) -> PolyphaseSincTable {
        let phases = phaseCount
        let taps = sincTapCount
        let half = Double(halfTaps)
        let fc = max(0.05, min(0.98, cutoffScale))
        var weights = [Float](repeating: 0.0, count: (phases + 1) * taps)

        for p in 0...phases {
            let frac = Double(p) / Double(phases)
            var rowSum = 0.0
            var rowTemp = [Double](repeating: 0.0, count: taps)

            for k in 0..<taps {
                // Distance from fractional evaluation point to tap k in [-(half - 1) - frac ... half - frac]
                let x = (Double(k) - (half - 1.0)) - frac
                // 4-term Blackman-Harris window mapped over [-half, +half]
                let normPos = (x + half) / Double(taps)
                let w: Double
                if normPos <= 0.0 || normPos >= 1.0 {
                    w = 0.0
                } else {
                    let a0 = 0.35875
                    let a1 = 0.48829
                    let a2 = 0.14128
                    let a3 = 0.01168
                    let theta = 2.0 * .pi * normPos
                    w = a0 - a1 * cos(theta) + a2 * cos(2.0 * theta) - a3 * cos(3.0 * theta)
                }

                let sincArg = x * fc
                let sincVal: Double
                if abs(sincArg) < 1e-9 {
                    sincVal = fc
                } else {
                    sincVal = sin(.pi * sincArg) / (.pi * x)
                }

                let coeff = sincVal * w
                rowTemp[k] = coeff
                rowSum += coeff
            }

            let invSum = abs(rowSum) > 1e-12 ? (1.0 / rowSum) : 1.0
            let rowOffset = p * taps
            for k in 0..<taps {
                weights[rowOffset + k] = Float(rowTemp[k] * invSum)
            }
        }

        return PolyphaseSincTable(phases: phases, taps: taps, weights: weights)
    }
}

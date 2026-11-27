import Foundation
import StudioCore

// MARK: - JPEG Warmup & Blackout Fallback Coordinator (`JPEGFallbackCoordinator`)

public final class JPEGFallbackCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    public let signalLossThresholdSeconds: Double

    private var hasReceivedFirstLANVidFrame = false
    private var lastLANVidFrameSeconds: Double = -1_000_000.0
    private var jpegByteSamples: [(time: Double, bytes: Int)] = []
    private var lastWidthValue: Int = 1920
    private var lastHeightValue: Int = 1080
    private var acceptedJPEGCount: UInt64 = 0
    private var rejectedJPEGCount: UInt64 = 0
    private var lanvidCleanCount: UInt64 = 0

    public init(signalLossThresholdSeconds: Double = 1.5) {
        self.signalLossThresholdSeconds = max(0.25, signalLossThresholdSeconds)
    }

    public var acceptedJPEGFrameCount: UInt64 { lock.withLock { acceptedJPEGCount } }
    public var rejectedJPEGFrameCount: UInt64 { lock.withLock { rejectedJPEGCount } }
    public var receivedLANVidFrameCount: UInt64 { lock.withLock { lanvidCleanCount } }

    public func activeMode(at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()) -> PreviewTransportMode {
        lock.withLock { activeModeLocked(at: nowSeconds) }
    }

    private func activeModeLocked(at nowSeconds: Double) -> PreviewTransportMode {
        guard hasReceivedFirstLANVidFrame else { return .jpegFallback }
        return (nowSeconds - lastLANVidFrameSeconds) > signalLossThresholdSeconds ? .jpegFallback : .lanvidPrivate
    }

    public func recordCleanLANVidFrame(
        width: Int, height: Int, isKeyframe: Bool, at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) {
        lock.withLock {
            hasReceivedFirstLANVidFrame = true; lastLANVidFrameSeconds = nowSeconds
            if width > 0 { lastWidthValue = width }
            if height > 0 { lastHeightValue = height }
            lanvidCleanCount &+= 1
        }
    }

    @discardableResult
    public func recordJPEGFallbackFrame(
        byteCount: Int, width: Int, height: Int, at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) -> Bool {
        lock.withLock {
            guard activeModeLocked(at: nowSeconds) == .jpegFallback else { rejectedJPEGCount &+= 1; return false }
            if width > 0 { lastWidthValue = width }
            if height > 0 { lastHeightValue = height }
            jpegByteSamples.append((time: nowSeconds, bytes: max(0, byteCount)))
            pruneJPEGSamplesLocked(at: nowSeconds); acceptedJPEGCount &+= 1
            return true
        }
    }

    public func measuredJpegBitrateBps(at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()) -> Double {
        lock.withLock { pruneJPEGSamplesLocked(at: nowSeconds); return Double(jpegByteSamples.reduce(0) { $0 + $1.bytes }) * 8.0 }
    }

    public func measuredJpegFPS(at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()) -> Double {
        lock.withLock { pruneJPEGSamplesLocked(at: nowSeconds); return Double(jpegByteSamples.count) }
    }

    public func lastDimensions() -> (width: Int, height: Int) { lock.withLock { (lastWidthValue, lastHeightValue) } }

    public func reset() {
        lock.withLock {
            hasReceivedFirstLANVidFrame = false; lastLANVidFrameSeconds = -1_000_000.0; jpegByteSamples.removeAll()
            acceptedJPEGCount = 0; rejectedJPEGCount = 0; lanvidCleanCount = 0
        }
    }

    private func pruneJPEGSamplesLocked(at nowSeconds: Double) {
        jpegByteSamples.removeAll { $0.time < (nowSeconds - 1.0) }
    }
}

// MARK: - Congestion-Aware Preset Controller (`LANVidAdaptiveController`)

public final class LANVidAdaptiveController: @unchecked Sendable {
    private let lock = NSLock()
    public let stepDownLossThresholdPct: Double, stepDownLatencyP99Ms: Double
    public let stepUpMaxLossPct: Double, stepUpMaxLatencyP99Ms: Double
    public let stepDownCooldownSeconds: Double, stepUpStableRequiredSeconds: Double
    public let requiredCongestedSamples: Int

    private var requestedPresetValue: PreviewPreset
    private var effectivePresetValue: PreviewPreset
    private var lastTransitionSeconds: Double = -1_000.0
    private var healthyStreakStartSeconds: Double?
    private var consecutiveCongestedCount: Int = 0

    public var onRecommendedPresetChanged: (@Sendable (PreviewPreset) -> Void)?

    public init(
        requestedPreset: PreviewPreset = .p1080Detailed,
        stepDownLossThresholdPct: Double = 8.0, stepDownLatencyP99Ms: Double = 220.0,
        stepUpMaxLossPct: Double = 1.5, stepUpMaxLatencyP99Ms: Double = 80.0,
        stepDownCooldownSeconds: Double = 1.50, stepUpStableRequiredSeconds: Double = 1.50,
        requiredCongestedSamples: Int = 1
    ) {
        self.requestedPresetValue = requestedPreset; self.effectivePresetValue = requestedPreset
        self.stepDownLossThresholdPct = stepDownLossThresholdPct; self.stepDownLatencyP99Ms = stepDownLatencyP99Ms
        self.stepUpMaxLossPct = stepUpMaxLossPct; self.stepUpMaxLatencyP99Ms = stepUpMaxLatencyP99Ms
        self.stepDownCooldownSeconds = max(0.1, stepDownCooldownSeconds)
        self.stepUpStableRequiredSeconds = max(0.2, stepUpStableRequiredSeconds)
        self.requiredCongestedSamples = max(1, requiredCongestedSamples)
    }

    public var requestedPreset: PreviewPreset { lock.withLock { requestedPresetValue } }
    public var effectivePreset: PreviewPreset { lock.withLock { effectivePresetValue } }

    public func setRequestedPreset(_ preset: PreviewPreset) {
        var notify: (@Sendable (PreviewPreset) -> Void)?
        let updated: PreviewPreset = lock.withLock {
            requestedPresetValue = preset
            consecutiveCongestedCount = 0
            if effectivePresetValue != preset {
                effectivePresetValue = preset; healthyStreakStartSeconds = nil; notify = onRecommendedPresetChanged
            }
            return effectivePresetValue
        }
        notify?(updated)
    }

    @discardableResult
    public func ingestMetrics(_ metrics: LANVidStreamMetrics, at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()) -> PreviewPreset {
        var callbackToFire: (@Sendable (PreviewPreset) -> Void)?
        let resulting: PreviewPreset = lock.withLock {
            if nowSeconds < lastTransitionSeconds { lastTransitionSeconds = nowSeconds - stepDownCooldownSeconds - 1.0 }
            if let s = healthyStreakStartSeconds, nowSeconds < s { healthyStreakStartSeconds = nowSeconds }
            if metrics.packetLossPct >= stepDownLossThresholdPct || metrics.latencyP99Ms >= stepDownLatencyP99Ms {
                healthyStreakStartSeconds = nil
                consecutiveCongestedCount += 1
                if consecutiveCongestedCount >= requiredCongestedSamples,
                   (nowSeconds - lastTransitionSeconds) >= stepDownCooldownSeconds {
                    consecutiveCongestedCount = 0
                    let next = effectivePresetValue.stepDown()
                    if next != effectivePresetValue {
                        effectivePresetValue = next; lastTransitionSeconds = nowSeconds; callbackToFire = onRecommendedPresetChanged
                    }
                }
                return effectivePresetValue
            }
            consecutiveCongestedCount = 0
            let isHealthy = metrics.packetLossPct <= stepUpMaxLossPct && metrics.latencyP99Ms <= stepUpMaxLatencyP99Ms
            if effectivePresetValue < requestedPresetValue && isHealthy {
                let start = healthyStreakStartSeconds ?? nowSeconds
                healthyStreakStartSeconds = start
                if (nowSeconds - start) >= stepUpStableRequiredSeconds, (nowSeconds - lastTransitionSeconds) >= stepDownCooldownSeconds {
                    let next = effectivePresetValue.stepUp(cappedBy: requestedPresetValue)
                    if next != effectivePresetValue {
                        effectivePresetValue = next; lastTransitionSeconds = nowSeconds; healthyStreakStartSeconds = nowSeconds
                        callbackToFire = onRecommendedPresetChanged
                    }
                }
            } else if !isHealthy {
                healthyStreakStartSeconds = nil
            }
            return effectivePresetValue
        }
        callbackToFire?(resulting)
        return resulting
    }
}

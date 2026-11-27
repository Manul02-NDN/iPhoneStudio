import Foundation
import CoreVideo
import StudioCore

/// Jitter-adaptive video playout pacer for smooth Wi-Fi preview rendering.
/// Tracks inter-arrival jitter `J = J + (|Δarrival - Δframe| - J) / 16.0`, steers buffer depth
/// in `.auto` mode (fast attack, slow 0.97 decay), and bounds backlog without runaway latency.
public final class LANVidFramePacer: @unchecked Sendable {
    private struct QueuedFrame {
        let pixelBuffer: CVPixelBuffer
        let frameID: UInt32
        let timestampUs: UInt32
        let isKeyframe: Bool
        var releaseTimeSeconds: Double
    }

    private let lock = NSLock()
    private let deliveryQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.rx.pacer", qos: .userInteractive)

    private var timer: DispatchSourceTimer?
    private var running = false
    private var enabledValue: Bool
    private var configValue: PreviewLatencyConfig
    private var onDeliver: (@Sendable (CVPixelBuffer, UInt32, UInt32, Bool) -> Void)?

    private var queue: [QueuedFrame] = []
    private var jitterMsValue: Double = 0.0
    private var targetBufferMsValue: Double = 20.0
    private var prevArrivalSeconds: Double?
    private var prevTimestampUs: UInt32 = 0
    private var expectedArrivalSeconds: Double?
    private var anchorTimestampUs: UInt32 = 0
    private var lastScheduledReleaseSeconds: Double = 0.0
    private var droppedOverrunFramesCount: UInt64 = 0
    private var lateArrivalFramesCount: UInt64 = 0

    public init(latencyConfig: PreviewLatencyConfig = PreviewLatencyConfig(), enabled: Bool = true) {
        self.configValue = latencyConfig
        self.enabledValue = enabled
        self.targetBufferMsValue = Self.initialTargetMs(for: latencyConfig, enabled: enabled)
    }

    deinit { stop() }

    public var isRunning: Bool { lock.withLock { running } }
    public var currentJitterMs: Double { lock.withLock { jitterMsValue } }
    public var droppedOverrunFrames: UInt64 { lock.withLock { droppedOverrunFramesCount } }
    public var lateArrivalFrames: UInt64 { lock.withLock { lateArrivalFramesCount } }
    public var queuedFrameCount: Int { lock.withLock { queue.count } }
    public var effectiveLatencyMs: Double { lock.withLock { (running && !shouldBypassLocked()) ? targetBufferMsValue : 0.0 } }

    public func start(latencyConfig: PreviewLatencyConfig, enabled: Bool = true, onDeliver: @escaping @Sendable (CVPixelBuffer, UInt32, UInt32, Bool) -> Void) {
        stop()
        let timerSource = DispatchSource.makeTimerSource(queue: deliveryQueue)
        timerSource.schedule(deadline: .now() + .milliseconds(4), repeating: .milliseconds(4), leeway: .milliseconds(1))
        timerSource.setEventHandler { [weak self] in self?.drainTick() }
        lock.withLock {
            self.configValue = latencyConfig; self.enabledValue = enabled; self.onDeliver = onDeliver
            self.targetBufferMsValue = Self.initialTargetMs(for: latencyConfig, enabled: enabled)
            self.droppedOverrunFramesCount = 0; self.lateArrivalFramesCount = 0; self.resetTimingLocked()
            self.timer = timerSource; self.running = true
        }
        timerSource.resume()
    }

    public func stop() {
        let timerToCancel: DispatchSourceTimer? = lock.withLock {
            running = false; onDeliver = nil; queue.removeAll(); resetTimingLocked()
            let existing = timer; timer = nil; return existing
        }
        timerToCancel?.cancel()
    }

    public func updateLatencyConfig(_ config: PreviewLatencyConfig, enabled: Bool? = nil) {
        let now = ClockSyncEngine.monotonicSeconds()
        let shouldDrain: Bool = lock.withLock {
            let prevMode = configValue.mode, wasBypassed = shouldBypassLocked()
            configValue = config
            if let enabled { enabledValue = enabled }
            if shouldBypassLocked() { targetBufferMsValue = 0.0; return running && !queue.isEmpty }
            switch config.mode {
            case .manual: targetBufferMsValue = Double(config.manualMilliseconds)
            case .auto:
                if prevMode != .auto || wasBypassed {
                    targetBufferMsValue = min(800.0, max(25.0, 22.0 + 3.5 * jitterMsValue))
                }
            }
            let maxRelease = now + (targetBufferMsValue / 1000.0)
            for idx in queue.indices where queue[idx].releaseTimeSeconds > maxRelease { queue[idx].releaseTimeSeconds = maxRelease }
            lastScheduledReleaseSeconds = min(lastScheduledReleaseSeconds, maxRelease)
            return running && !queue.isEmpty && (queue[0].releaseTimeSeconds <= now || queue.count > 8)
        }
        if shouldDrain { deliveryQueue.async { [weak self] in self?.drainTick() } }
    }

    public func enqueue(
        pixelBuffer: CVPixelBuffer, frameID: UInt32, timestampUs: UInt32, isKeyframe: Bool,
        arrivalSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) {
        let shouldDrain: Bool = lock.withLock {
            guard running else { return false }
            if shouldBypassLocked() {
                queue.append(QueuedFrame(pixelBuffer: pixelBuffer, frameID: frameID, timestampUs: timestampUs, isKeyframe: isKeyframe, releaseTimeSeconds: arrivalSeconds))
                return true
            }
            updateJitterLocked(arrivalSeconds: arrivalSeconds, timestampUs: timestampUs)
            switch configValue.mode {
            case .manual:
                targetBufferMsValue = Double(configValue.manualMilliseconds)
            case .auto:
                // In Auto mode, sacrifice any latency up to 800ms to keep FPS rock-solid.
                let rawTarget = min(800.0, max(25.0, 22.0 + 3.5 * jitterMsValue))
                targetBufferMsValue = rawTarget >= targetBufferMsValue ? rawTarget : max(rawTarget, targetBufferMsValue * 0.985 + rawTarget * 0.015)
            }
            let releaseTime = computeReleaseTimeLocked(arrivalSeconds: arrivalSeconds, timestampUs: timestampUs, targetBufferSeconds: targetBufferMsValue / 1000.0)
            if configValue.mode == .manual && releaseTime <= arrivalSeconds + 0.001 && prevArrivalSeconds != nil {
                lateArrivalFramesCount &+= 1
            }
            queue.append(QueuedFrame(pixelBuffer: pixelBuffer, frameID: frameID, timestampUs: timestampUs, isKeyframe: isKeyframe, releaseTimeSeconds: releaseTime))
            let maxQueueLimit = (configValue.mode == .auto) ? 60 : 14
            let highWaterMark = (configValue.mode == .auto) ? 36 : 8
            if queue.count > maxQueueLimit {
                while queue.count > highWaterMark { queue.removeFirst(); droppedOverrunFramesCount &+= 1 }
                expectedArrivalSeconds = arrivalSeconds; anchorTimestampUs = timestampUs
                lastScheduledReleaseSeconds = max(arrivalSeconds, queue.last?.releaseTimeSeconds ?? arrivalSeconds)
                return true
            }
            return queue.count > highWaterMark || (queue.first?.releaseTimeSeconds ?? .infinity) <= arrivalSeconds
        }
        if shouldDrain { deliveryQueue.async { [weak self] in self?.drainTick() } }
    }

    private func drainTick() {
        let now = ClockSyncEngine.monotonicSeconds()
        let (due, callback): ([QueuedFrame], (@Sendable (CVPixelBuffer, UInt32, UInt32, Bool) -> Void)?) = lock.withLock {
            guard running, !queue.isEmpty else { return ([], nil) }
            let bypass = shouldBypassLocked()
            let highWaterMark = (configValue.mode == .auto) ? 36 : 8
            var ready: [QueuedFrame] = []
            while !queue.isEmpty && (bypass || now >= queue[0].releaseTimeSeconds || queue.count > highWaterMark) {
                ready.append(queue.removeFirst())
                if configValue.mode == .auto && !bypass && queue.count <= 4 {
                    break
                }
            }
            return (ready, onDeliver)
        }
        guard let callback, !due.isEmpty else { return }
        for item in due {
            guard isRunning else { break }
            callback(item.pixelBuffer, item.frameID, item.timestampUs, item.isKeyframe)
        }
    }

    private func updateJitterLocked(arrivalSeconds: Double, timestampUs: UInt32) {
        guard let prevArrival = prevArrivalSeconds else { prevArrivalSeconds = arrivalSeconds; prevTimestampUs = timestampUs; return }
        let deltaArrival = max(0.0, arrivalSeconds - prevArrival)
        let deltaFrameUs = timestampUs &- prevTimestampUs
        prevArrivalSeconds = arrivalSeconds; prevTimestampUs = timestampUs
        guard deltaArrival <= 1.0, deltaFrameUs > 0, deltaFrameUs < 1_000_000 else { return }
        let dMs = min(250.0, abs(deltaArrival - Double(deltaFrameUs) / 1_000_000.0) * 1000.0)
        jitterMsValue = jitterMsValue + (dMs - jitterMsValue) / 16.0
    }

    private func computeReleaseTimeLocked(arrivalSeconds: Double, timestampUs: UInt32, targetBufferSeconds: Double) -> Double {
        guard let prevExpected = expectedArrivalSeconds else {
            expectedArrivalSeconds = arrivalSeconds; anchorTimestampUs = timestampUs
            let release = arrivalSeconds + targetBufferSeconds; lastScheduledReleaseSeconds = release; return release
        }
        let deltaUs = timestampUs &- anchorTimestampUs
        let nextExpected: Double
        if deltaUs == 0 || deltaUs > 2_000_000 || (arrivalSeconds - prevExpected) > 0.5 {
            nextExpected = arrivalSeconds
        } else {
            let predicted = prevExpected + Double(deltaUs) / 1_000_000.0
            let transitDelta = arrivalSeconds - predicted
            nextExpected = transitDelta < 0 ? arrivalSeconds : (predicted + transitDelta * 0.01)
        }
        expectedArrivalSeconds = nextExpected; anchorTimestampUs = timestampUs
        let release = max(lastScheduledReleaseSeconds, nextExpected + targetBufferSeconds)
        lastScheduledReleaseSeconds = release
        return release
    }

    private func shouldBypassLocked() -> Bool {
        !enabledValue || (configValue.mode == .manual && configValue.manualMilliseconds <= 12)
    }

    private func resetTimingLocked() {
        jitterMsValue = 0.0; prevArrivalSeconds = nil; prevTimestampUs = 0
        expectedArrivalSeconds = nil; anchorTimestampUs = 0; lastScheduledReleaseSeconds = 0.0
    }

    private static func initialTargetMs(for config: PreviewLatencyConfig, enabled: Bool) -> Double {
        guard enabled else { return 0.0 }
        switch config.mode {
        case .auto: return 20.0
        case .manual: return config.manualMilliseconds <= 12 ? 0.0 : Double(config.manualMilliseconds)
        }
    }
}

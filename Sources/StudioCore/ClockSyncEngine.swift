import Foundation

public struct ClockSyncPing: Codable, Equatable, Sendable {
    public var probeID: UInt64
    public var t1ClientSendSeconds: Double

    public init(probeID: UInt64, t1ClientSendSeconds: Double) {
        self.probeID = probeID
        self.t1ClientSendSeconds = t1ClientSendSeconds
    }
}

public struct ClockSyncPong: Codable, Equatable, Sendable {
    public var probeID: UInt64
    public var t1ClientSendSeconds: Double
    public var t2ServerRecvSeconds: Double
    public var t3ServerSendSeconds: Double

    public init(
        probeID: UInt64,
        t1ClientSendSeconds: Double,
        t2ServerRecvSeconds: Double,
        t3ServerSendSeconds: Double
    ) {
        self.probeID = probeID
        self.t1ClientSendSeconds = t1ClientSendSeconds
        self.t2ServerRecvSeconds = t2ServerRecvSeconds
        self.t3ServerSendSeconds = t3ServerSendSeconds
    }
}

public struct ClockSyncSample: Codable, Equatable, Sendable {
    public var probeID: UInt64
    public var localMidpointSeconds: Double
    public var rttSeconds: Double
    public var rawOffsetSeconds: Double

    public init(
        probeID: UInt64,
        localMidpointSeconds: Double,
        rttSeconds: Double,
        rawOffsetSeconds: Double
    ) {
        self.probeID = probeID
        self.localMidpointSeconds = localMidpointSeconds
        self.rttSeconds = rttSeconds
        self.rawOffsetSeconds = rawOffsetSeconds
    }
}

public struct ClockSyncEstimate: Codable, Equatable, Sendable {
    public var offsetSeconds: Double
    public var driftPPM: Double
    public var minRTTMilliseconds: Double
    public var sampleCount: Int
    public var filteredSampleCount: Int
    public var referenceLocalTimeSeconds: Double

    public init(
        offsetSeconds: Double = 0.0,
        driftPPM: Double = 0.0,
        minRTTMilliseconds: Double = 0.0,
        sampleCount: Int = 0,
        filteredSampleCount: Int = 0,
        referenceLocalTimeSeconds: Double = 0.0
    ) {
        self.offsetSeconds = offsetSeconds
        self.driftPPM = driftPPM
        self.minRTTMilliseconds = minRTTMilliseconds
        self.sampleCount = sampleCount
        self.filteredSampleCount = filteredSampleCount
        self.referenceLocalTimeSeconds = referenceLocalTimeSeconds
    }

    public func offsetAt(localTimeSeconds: Double) -> Double {
        let dt = localTimeSeconds - referenceLocalTimeSeconds
        return offsetSeconds + (driftPPM * 1e-6) * dt
    }

    public func convertLocalToRemoteTime(_ localTimeSeconds: Double) -> Double {
        localTimeSeconds + offsetAt(localTimeSeconds: localTimeSeconds)
    }

    public func convertRemoteToLocalTime(_ remoteTimeSeconds: Double) -> Double {
        // Inverse of remote = local + offset0 + slope * (local - tRef)
        let slope = driftPPM * 1e-6
        let numerator = remoteTimeSeconds - offsetSeconds + slope * referenceLocalTimeSeconds
        return numerator / (1.0 + slope)
    }
}

/// Cristian multi-probe clock synchronizer with Bottom-15%-RTT sliding-window outlier rejection
/// and Weighted Ordinary Least-Squares (WOLS) linear regression crystal drift (`driftPPM`) estimator.
public final class ClockSyncEngine: @unchecked Sendable {
    public static let startupBurstCount: Int = 8
    public static let steadyProbeIntervalSeconds: Double = 1.5

    private let lock = NSLock()
    private let slidingWindowSize: Int
    private let keepBottomPercentile: Double
    private let maxDriftAbsPPM: Double
    private var nextProbeID: UInt64 = 1
    private var samples: [ClockSyncSample] = []
    private var latestEstimate = ClockSyncEstimate()

    public init(
        slidingWindowSize: Int = 160,
        keepBottomPercentile: Double = 0.15,
        maxDriftAbsPPM: Double = 500.0
    ) {
        self.slidingWindowSize = max(16, slidingWindowSize)
        self.keepBottomPercentile = min(max(keepBottomPercentile, 0.05), 0.50)
        self.maxDriftAbsPPM = max(10.0, maxDriftAbsPPM)
    }

    public static func monotonicSeconds() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
    }

    public func makePing(at localSendSeconds: Double = ClockSyncEngine.monotonicSeconds()) -> ClockSyncPing {
        lock.lock()
        let id = nextProbeID
        nextProbeID &+= 1
        lock.unlock()
        return ClockSyncPing(probeID: id, t1ClientSendSeconds: localSendSeconds)
    }

    public static func makePong(
        for ping: ClockSyncPing,
        serverRecvSeconds: Double = ClockSyncEngine.monotonicSeconds(),
        serverSendSeconds: Double? = nil
    ) -> ClockSyncPong {
        let sendTime = serverSendSeconds ?? max(serverRecvSeconds, ClockSyncEngine.monotonicSeconds())
        return ClockSyncPong(
            probeID: ping.probeID,
            t1ClientSendSeconds: ping.t1ClientSendSeconds,
            t2ServerRecvSeconds: serverRecvSeconds,
            t3ServerSendSeconds: sendTime
        )
    }

    @discardableResult
    public func ingestPong(
        _ pong: ClockSyncPong,
        t4ClientRecvSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) -> ClockSyncEstimate {
        let t1 = pong.t1ClientSendSeconds
        let t2 = pong.t2ServerRecvSeconds
        let t3 = pong.t3ServerSendSeconds
        let t4 = t4ClientRecvSeconds

        let serverTurnaround = max(0.0, t3 - t2)
        let rtt = max(1e-6, (t4 - t1) - serverTurnaround)
        // Cristian / NTP symmetric formula: remote ≈ local + rawOffset
        let rawOffset = ((t2 - t1) + (t3 - t4)) * 0.5
        let midpoint = (t1 + t4) * 0.5

        let sample = ClockSyncSample(
            probeID: pong.probeID,
            localMidpointSeconds: midpoint,
            rttSeconds: rtt,
            rawOffsetSeconds: rawOffset
        )

        lock.lock()
        defer { lock.unlock() }

        samples.append(sample)
        if samples.count > slidingWindowSize {
            samples.removeFirst(samples.count - slidingWindowSize)
        }

        latestEstimate = recomputeEstimateLocked(evaluationTime: t4)
        return latestEstimate
    }

    public var currentEstimate: ClockSyncEstimate {
        lock.lock()
        defer { lock.unlock() }
        return latestEstimate
    }

    public func estimatedOffsetSeconds(at localTimeSeconds: Double = ClockSyncEngine.monotonicSeconds()) -> Double {
        lock.lock()
        let est = latestEstimate
        lock.unlock()
        return est.offsetAt(localTimeSeconds: localTimeSeconds)
    }

    public var driftPPM: Double {
        lock.lock()
        defer { lock.unlock() }
        return latestEstimate.driftPPM
    }

    public func reset() {
        lock.lock()
        samples.removeAll()
        latestEstimate = ClockSyncEstimate()
        lock.unlock()
    }

    private func recomputeEstimateLocked(evaluationTime: Double) -> ClockSyncEstimate {
        guard !samples.isEmpty else {
            return ClockSyncEstimate()
        }

        // Partition into local sub-windows (up to 32 probes each) so clean low-RTT anchors are
        // preserved evenly across the entire time span for accurate slope/drift regression,
        // while also intersecting with a global low-RTT ceiling!
        let globalSortedByRTT = samples.sorted { $0.rttSeconds < $1.rttSeconds }
        let globalKeepCount = max(2, Int(ceil(Double(samples.count) * keepBottomPercentile)))
        let globalFiltered = Array(globalSortedByRTT.prefix(min(samples.count, globalKeepCount)))
        let minRTT = globalSortedByRTT[0].rttSeconds

        // Bucketed bottom-15% selection ensures time coverage when window spans > 10s
        var selectedAnchors: [ClockSyncSample] = []
        let bucketSize = 24
        if samples.count >= bucketSize * 2 {
            var start = 0
            let rttCeiling = max(minRTT * 2.5, minRTT + 0.0025)
            while start < samples.count {
                let end = min(samples.count, start + bucketSize)
                let slice = Array(samples[start..<end]).sorted { $0.rttSeconds < $1.rttSeconds }
                let sliceKeep = max(1, Int(ceil(Double(slice.count) * keepBottomPercentile)))
                for candidate in slice.prefix(sliceKeep) where candidate.rttSeconds <= rttCeiling {
                    selectedAnchors.append(candidate)
                }
                start = end
            }
        }
        if selectedAnchors.count < 3 {
            selectedAnchors = globalFiltered
        }

        // Weighted Ordinary Least-Squares (WOLS) Linear Regression:
        // weight_i = 1 / max(rtt_i^2, 1e-8)
        var sumW = 0.0
        var sumWT = 0.0
        var sumWY = 0.0
        for s in selectedAnchors {
            let denom = max(s.rttSeconds * s.rttSeconds, 1e-8)
            let w = 1.0 / denom
            sumW += w
            sumWT += w * s.localMidpointSeconds
            sumWY += w * s.rawOffsetSeconds
        }

        guard sumW > 0 else {
            return ClockSyncEstimate(
                offsetSeconds: globalSortedByRTT[0].rawOffsetSeconds,
                driftPPM: 0.0,
                minRTTMilliseconds: minRTT * 1000.0,
                sampleCount: samples.count,
                filteredSampleCount: selectedAnchors.count,
                referenceLocalTimeSeconds: evaluationTime
            )
        }

        let meanT = sumWT / sumW
        let meanY = sumWY / sumW

        let minTime = selectedAnchors.map(\.localMidpointSeconds).min() ?? meanT
        let maxTime = selectedAnchors.map(\.localMidpointSeconds).max() ?? meanT
        let timeSpan = maxTime - minTime

        var slope = 0.0
        if selectedAnchors.count >= 4 && timeSpan >= 2.0 {
            var sXX = 0.0
            var sXY = 0.0
            for s in selectedAnchors {
                let denom = max(s.rttSeconds * s.rttSeconds, 1e-8)
                let w = 1.0 / denom
                let dx = s.localMidpointSeconds - meanT
                let dy = s.rawOffsetSeconds - meanY
                sXX += w * dx * dx
                sXY += w * dx * dy
            }
            if sXX > 1e-9 {
                let rawSlope = sXY / sXX
                let maxSlope = maxDriftAbsPPM * 1e-6
                slope = min(max(rawSlope, -maxSlope), maxSlope)
            }
        }

        let offsetAtEval = meanY + slope * (evaluationTime - meanT)
        let driftPPMValue = slope * 1_000_000.0

        return ClockSyncEstimate(
            offsetSeconds: offsetAtEval,
            driftPPM: driftPPMValue,
            minRTTMilliseconds: minRTT * 1000.0,
            sampleCount: samples.count,
            filteredSampleCount: selectedAnchors.count,
            referenceLocalTimeSeconds: evaluationTime
        )
    }
}

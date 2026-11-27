import Foundation
import CryptoKit

// MARK: - IEEE 802.3 CRC32 & Streaming SHA-256 File Integrity Utilities

public enum FileIntegrityHasher {
    private static let crc32Table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var c = UInt32(index)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { rawBuffer in
            guard let ptr = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<rawBuffer.count {
                let tableIndex = Int((crc ^ UInt32(ptr[i])) & 0xFF)
                crc = (crc >> 8) ^ crc32Table[tableIndex]
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// Computes a streaming SHA-256 hex digest over arbitrarily large multi-GB video files in 256 KB blocks.
    public static func sha256Hex(ofFileAt url: URL, chunkSize: Int = 262_144) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Live Timestamped Sequence-Numbered Audio Packet (Frame Kind 0x04)

public struct LiveAudioPacketFrame: Equatable, Sendable {
    public var streamID: UInt16
    public var sequenceNumber: UInt32
    public var captureTimestampSeconds: Double
    public var sampleRate: UInt32
    public var channelCount: UInt8
    public var interleavedSamples: [Float]

    public init(
        streamID: UInt16 = 1,
        sequenceNumber: UInt32,
        captureTimestampSeconds: Double,
        sampleRate: UInt32 = 48_000,
        channelCount: UInt8 = 1,
        interleavedSamples: [Float]
    ) {
        self.streamID = streamID
        self.sequenceNumber = sequenceNumber
        self.captureTimestampSeconds = captureTimestampSeconds
        self.sampleRate = sampleRate
        self.channelCount = max(1, channelCount)
        self.interleavedSamples = interleavedSamples
    }

    public var frameCount: Int {
        interleavedSamples.count / Int(max(1, channelCount))
    }

    public func encodeBinary() -> Data {
        var out = Data()
        out.reserveCapacity(19 + interleavedSamples.count * 4)
        out.appendUInt16BE(streamID)
        out.appendUInt32BE(sequenceNumber)
        out.appendUInt64BE(captureTimestampSeconds.bitPattern)
        out.appendUInt32BE(sampleRate)
        out.append(channelCount)
        for sample in interleavedSamples {
            out.appendUInt32BE(sample.bitPattern)
        }
        return out
    }

    public static func decodeBinary(_ data: Data) throws -> LiveAudioPacketFrame {
        guard data.count >= 19 else {
            throw URLError(.cannotDecodeContentData)
        }
        let streamID = data.readUInt16BE(at: 0)
        let seq = data.readUInt32BE(at: 2)
        let tsBits = data.readUInt64BE(at: 6)
        let sr = data.readUInt32BE(at: 14)
        let ch = max(1, data[18])
        let payloadBytes = data.count - 19
        guard payloadBytes % 4 == 0 else {
            throw URLError(.cannotDecodeContentData)
        }
        let floatCount = payloadBytes / 4
        var samples = [Float]()
        samples.reserveCapacity(floatCount)
        var offset = 19
        for _ in 0..<floatCount {
            let bits = data.readUInt32BE(at: offset)
            samples.append(Float(bitPattern: bits))
            offset += 4
        }
        return LiveAudioPacketFrame(
            streamID: streamID,
            sequenceNumber: seq,
            captureTimestampSeconds: Double(bitPattern: tsBits),
            sampleRate: sr,
            channelCount: ch,
            interleavedSamples: samples
        )
    }
}

// MARK: - Wi-Fi Resilient Adaptive Jitter Buffer & Packet-Loss Concealment (PLC)

public final class AdaptiveAudioJitterBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let packetDurationSeconds: Double
    private let minTargetPackets: Int
    private let maxTargetPackets: Int
    private let framesPerPacket: Int
    private let channels: Int

    private var bufferedBySeq: [UInt32: LiveAudioPacketFrame] = [:]
    private var expectedNextSeq: UInt32?
    private var highestSeenSeq: UInt32?
    private var isPrimed: Bool = false

    private var lastArrivalLocalSeconds: Double?
    private var lastArrivalCaptureSeconds: Double?
    private var jitterSecondsEWMA: Double = 0.010
    private var lastOutputSamples: [Float]
    private var consecutiveConcealedCount: Int = 0
    private var needsRecoveryCrossfade: Bool = false

    public private(set) var concealedPacketCount: UInt64 = 0
    public private(set) var reorderedPacketCount: UInt64 = 0
    public private(set) var lateDroppedPacketCount: UInt64 = 0

    public init(
        sampleRate: Int = 48_000,
        framesPerPacket: Int = 480, // 10 ms @ 48 kHz
        channels: Int = 1,
        minBufferMs: Double = 20.0,
        maxBufferMs: Double = 60.0
    ) {
        self.framesPerPacket = max(64, framesPerPacket)
        self.channels = max(1, channels)
        let pktSec = Double(self.framesPerPacket) / Double(max(8000, sampleRate))
        self.packetDurationSeconds = pktSec
        self.minTargetPackets = max(2, Int(round((minBufferMs / 1000.0) / pktSec)))
        self.maxTargetPackets = max(self.minTargetPackets, Int(round((maxBufferMs / 1000.0) / pktSec)))
        self.lastOutputSamples = Array(repeating: 0.0, count: self.framesPerPacket * self.channels)
    }

    public var currentTargetDepthPackets: Int {
        lock.lock()
        defer { lock.unlock() }
        return targetDepthLocked()
    }

    public var estimatedJitterMilliseconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return jitterSecondsEWMA * 1000.0
    }

    public func push(_ packet: LiveAudioPacketFrame, arrivalLocalSeconds: Double = ClockSyncEngine.monotonicSeconds()) {
        lock.lock()
        defer { lock.unlock() }

        // RFC 3550 interarrival jitter estimate
        if let prevArrival = lastArrivalLocalSeconds, let prevCapture = lastArrivalCaptureSeconds {
            let transitDelta = abs((arrivalLocalSeconds - prevArrival) - (packet.captureTimestampSeconds - prevCapture))
            jitterSecondsEWMA += (transitDelta - jitterSecondsEWMA) / 16.0
        }
        lastArrivalLocalSeconds = arrivalLocalSeconds
        lastArrivalCaptureSeconds = packet.captureTimestampSeconds

        if let expected = expectedNextSeq, Self.isSeqOlder(packet.sequenceNumber, than: expected) {
            lateDroppedPacketCount &+= 1
            return
        }

        if let highest = highestSeenSeq {
            if Self.isSeqOlder(packet.sequenceNumber, than: highest) {
                reorderedPacketCount &+= 1
            } else if packet.sequenceNumber != highest {
                highestSeenSeq = packet.sequenceNumber
            }
        } else {
            highestSeenSeq = packet.sequenceNumber
        }

        bufferedBySeq[packet.sequenceNumber] = packet

        // Bound maximum queue size (up to 640 ms) to avoid runaway latency after stalls
        let maxCap = max(64, maxTargetPackets * 8)
        if bufferedBySeq.count > maxCap, let minSeq = bufferedBySeq.keys.min() {
            bufferedBySeq.removeValue(forKey: minSeq)
            if let exp = expectedNextSeq, exp <= minSeq {
                expectedNextSeq = minSeq &+ 1
            }
        }
    }

    /// Pulls the next 10 ms audio frame, applying zero-click Packet-Loss Concealment (PLC) on missing Wi-Fi bursts.
    public func popNextFrame() -> [Float] {
        lock.lock()
        defer { lock.unlock() }

        let targetDepth = targetDepthLocked()
        let sampleCount = framesPerPacket * channels

        if !isPrimed {
            guard bufferedBySeq.count >= targetDepth, let startSeq = bufferedBySeq.keys.min() else {
                return Array(repeating: 0.0, count: sampleCount)
            }
            isPrimed = true
            expectedNextSeq = startSeq
        }

        guard let seq = expectedNextSeq else {
            return Array(repeating: 0.0, count: sampleCount)
        }
        expectedNextSeq = seq &+ 1

        if let packet = bufferedBySeq.removeValue(forKey: seq) {
            var out = Self.fitSampleCount(packet.interleavedSamples, expectedCount: sampleCount)
            if needsRecoveryCrossfade {
                // Smooth 2.5 ms raised-cosine crossfade from concealed continuation into live audio
                let fadeFrames = min(framesPerPacket / 4, 120)
                for f in 0..<fadeFrames {
                    let phase = Double(f) / Double(max(1, fadeFrames))
                    let gainNew = Float(0.5 * (1.0 - cos(.pi * phase)))
                    let gainOld = 1.0 - gainNew
                    for c in 0..<channels {
                        let idx = f * channels + c
                        out[idx] = lastOutputSamples[idx] * gainOld + out[idx] * gainNew
                    }
                }
                needsRecoveryCrossfade = false
            }
            consecutiveConcealedCount = 0
            lastOutputSamples = out
            return out
        }

        // Packet missing: synthesize smooth Packet-Loss Concealment (PLC) frame
        concealedPacketCount &+= 1
        consecutiveConcealedCount += 1
        needsRecoveryCrossfade = true

        if consecutiveConcealedCount > 8 {
            lastOutputSamples = Array(repeating: 0.0, count: sampleCount)
            return lastOutputSamples
        }

        let attenuation = Float(pow(0.78, Double(consecutiveConcealedCount)))
        var concealed = [Float](repeating: 0.0, count: sampleCount)
        // Reverse-mirror crossfaded waveform continuation prevents phase-step click at boundary
        for f in 0..<framesPerPacket {
            let mirrorFrame = framesPerPacket - 1 - f
            let env = attenuation * (1.0 - 0.15 * (Float(f) / Float(framesPerPacket)))
            for c in 0..<channels {
                concealed[f * channels + c] = lastOutputSamples[mirrorFrame * channels + c] * env
            }
        }
        lastOutputSamples = concealed
        return concealed
    }

    private func targetDepthLocked() -> Int {
        let desiredPackets = Int(ceil((jitterSecondsEWMA * 2.5) / packetDurationSeconds)) + 1
        return min(max(desiredPackets, minTargetPackets), maxTargetPackets)
    }

    private static func isSeqOlder(_ a: UInt32, than b: UInt32) -> Bool {
        let diff = b &- a
        return diff > 0 && diff < 0x8000_0000
    }

    private static func fitSampleCount(_ raw: [Float], expectedCount: Int) -> [Float] {
        if raw.count == expectedCount { return raw }
        if raw.count > expectedCount { return Array(raw.prefix(expectedCount)) }
        return raw + Array(repeating: 0.0, count: expectedCount - raw.count)
    }
}

// MARK: - Big-Endian Binary Helpers

extension Data {
    @usableFromInline
    mutating func appendUInt16BE(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    @usableFromInline
    mutating func appendUInt32BE(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    @usableFromInline
    mutating func appendUInt64BE(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    @usableFromInline
    func readUInt16BE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1])
        return (b0 << 8) | b1
    }

    @usableFromInline
    func readUInt32BE(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    @usableFromInline
    func readUInt64BE(at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(at: offset))
        let lo = UInt64(readUInt32BE(at: offset + 4))
        return (hi << 32) | lo
    }
}

import Foundation
import AVFoundation
import AudioToolbox
#if os(macOS)
import CoreAudio
#endif
import StudioCore

// MARK: - CoreAudio / AVAudioSession Hardware Device & Channel Name Catalog (`CoreAudioDeviceCatalog`)

public enum CoreAudioDeviceCatalog {
    /// Queries connected audio input devices and exact **system channel names**, exposing separate
    /// Mono inputs (`1..N`) and Overlapping Stereo Pairs (`1–2`, `2–3`, `3–4`, ..., `(N-1)–N`).
    public static func discoverInputDevices(includeIPhoneMic: Bool = true) -> [AudioDeviceDescriptor] {
        var devices: [AudioDeviceDescriptor] = []
        if includeIPhoneMic {
            devices.append(.defaultIPhoneMicrophone)
        }

        #if os(macOS)
        var macInputs: [(descriptor: AudioDeviceDescriptor, isBuiltIn: Bool)] = []
        for id in queryAllCoreAudioDeviceIDs() {
            let inputChannels = queryStreamChannelCount(deviceID: id, scope: kAudioObjectPropertyScopeInput)
            guard inputChannels > 0 else { continue }
            let transportType = queryUInt32Property(
                objectID: id,
                selector: kAudioDevicePropertyTransportType,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? 0
            let uid = queryCFStringProperty(
                objectID: id,
                selector: kAudioDevicePropertyDeviceUID,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? "coreaudio.in.\(id)"
            let modelUID = queryCFStringProperty(
                objectID: id,
                selector: kAudioDevicePropertyModelUID,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? ""
            let name = queryCFStringProperty(
                objectID: id,
                selector: kAudioObjectPropertyName,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? "Audio Input \(id)"

            if shouldExcludeMacInputDevice(
                uid: uid,
                modelUID: modelUID,
                name: name,
                transportType: transportType
            ) {
                continue
            }

            var channelNames: [String] = []
            channelNames.reserveCapacity(inputChannels)
            for ch in 1...inputChannels {
                let sysName = queryChannelSystemName(deviceID: id, scope: kAudioObjectPropertyScopeInput, oneBasedChannel: ch)
                channelNames.append(sysName ?? "Input \(ch)")
            }

            let descriptor = AudioDeviceDescriptor.makeWithChannelCount(
                id: uid,
                name: name,
                isIPhoneMicrophone: false,
                channelCount: inputChannels,
                systemChannelNames: channelNames
            )
            macInputs.append((descriptor: descriptor, isBuiltIn: transportType == 0x626c746e))
        }
        macInputs.sort { lhs, rhs in
            if lhs.isBuiltIn == rhs.isBuiltIn { return false }
            return lhs.isBuiltIn
        }
        devices.append(contentsOf: macInputs.map(\.descriptor))
        #elseif os(iOS)
        let session = AVAudioSession.sharedInstance()
        if let inputs = session.availableInputs {
            for port in inputs {
                let chCount = max(1, port.channels?.count ?? 1)
                let chNames = (port.channels ?? []).map(\.channelName)
                devices.append(
                    AudioDeviceDescriptor.makeWithChannelCount(
                        id: port.uid,
                        name: port.portName,
                        isIPhoneMicrophone: false,
                        channelCount: chCount,
                        systemChannelNames: chNames
                    )
                )
            }
        }
        #endif

        return devices
    }

    public static func discoverOutputDevices() -> [AudioOutputDeviceDescriptor] {
        var outputs: [AudioOutputDeviceDescriptor] = []

        #if os(macOS)
        for id in queryAllCoreAudioDeviceIDs() {
            let outChannels = queryStreamChannelCount(deviceID: id, scope: kAudioObjectPropertyScopeOutput)
            guard outChannels > 0 else { continue }
            let uid = queryCFStringProperty(
                objectID: id,
                selector: kAudioDevicePropertyDeviceUID,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? "coreaudio.out.\(id)"
            let name = queryCFStringProperty(
                objectID: id,
                selector: kAudioObjectPropertyName,
                scope: kAudioObjectPropertyScopeGlobal
            ) ?? "Audio Output \(id)"
            outputs.append(AudioOutputDeviceDescriptor(id: uid, name: name, channelCount: outChannels))
        }
        #elseif os(iOS)
        let route = AVAudioSession.sharedInstance().currentRoute
        for outPort in route.outputs {
            let chCount = max(1, outPort.channels?.count ?? 2)
            outputs.append(AudioOutputDeviceDescriptor(id: outPort.uid, name: outPort.portName, channelCount: chCount))
        }
        if outputs.isEmpty {
            outputs.append(AudioOutputDeviceDescriptor(id: "ios.speaker", name: "iPhone Speaker", channelCount: 2))
        }
        #endif

        return outputs
    }

    #if os(macOS)
    public static func resolveCoreAudioDeviceID(forUID targetUID: String) -> AudioDeviceID? {
        for id in queryAllCoreAudioDeviceIDs() {
            if let uid = queryCFStringProperty(
                objectID: id,
                selector: kAudioDevicePropertyDeviceUID,
                scope: kAudioObjectPropertyScopeGlobal
            ), uid == targetUID {
                return id
            }
        }
        return nil
    }

    private static func queryAllCoreAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(systemObj, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        let status = ids.withUnsafeMutableBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return AudioObjectGetPropertyData(systemObj, &address, 0, nil, &dataSize, base)
        }
        return status == noErr ? ids : []
    }

    private static func queryStreamChannelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return 0
        }
        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        var total = 0
        for buf in buffers {
            total += Int(buf.mNumberChannels)
        }
        return total
    }

    private static func queryChannelSystemName(
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        oneBasedChannel: Int
    ) -> String? {
        let element = AudioObjectPropertyElement(max(1, oneBasedChannel))
        if let elementName = queryCFStringProperty(
            objectID: deviceID,
            selector: kAudioObjectPropertyElementName,
            scope: scope,
            element: element
        ), !elementName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return elementName
        }
        if let chCFName = queryCFStringProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyChannelNameCFString,
            scope: scope,
            element: element
        ), !chCFName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return chCFName
        }
        return nil
    }

    private static func queryCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var expectedSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &expectedSize) == noErr,
              expectedSize == UInt32(MemoryLayout<Unmanaged<CFString>?>.size) else {
            return nil
        }
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let unmanaged = cfStr else { return nil }
        return unmanaged.takeRetainedValue() as String
    }

    internal static func shouldExcludeMacInputDevice(
        uid: String,
        modelUID: String,
        name: String,
        transportType: UInt32
    ) -> Bool {
        if transportType == 0x6363616d || transportType == 0x63637764 || transportType == 0x63637769 {
            return true
        }
        let lowerUID = uid.lowercased()
        let lowerModel = modelUID.lowercased()
        let lowerName = name.lowercased()
        if lowerUID.contains("continuity")
            || lowerModel.contains("continuity")
            || lowerName.contains("continuity")
            || lowerUID.contains("cadefaultdeviceaggregate")
            || lowerModel.contains("cadefaultdeviceaggregate")
            || lowerName.contains("cadefaultdeviceaggregate") {
            return true
        }
        if transportType != 0x626c746e
            && (lowerModel.contains("iphone") || lowerName.contains("iphone") || lowerUID.contains("iphone")) {
            return true
        }
        return false
    }

    private static func queryUInt32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        guard status == noErr, size == UInt32(MemoryLayout<UInt32>.size) else { return nil }
        return value
    }
    #endif
}

// MARK: - 48 kHz / 24-Bit Broadcast RIFF WAV Stem Writer & Inspector (`StemFileWriter`)

public struct WAVHeaderMetadata: Equatable, Sendable {
    public var sampleRate: Int
    public var channelCount: Int
    public var bitsPerSample: Int
    public var frameCount: Int

    public init(sampleRate: Int, channelCount: Int, bitsPerSample: Int, frameCount: Int) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.bitsPerSample = bitsPerSample
        self.frameCount = frameCount
    }
}

public enum StemFileWriter {
    /// Writes a standard RIFF `WAVE` PCM file (`16-bit` or `24-bit` signed little-endian integer, e.g. `48 kHz / 24-bit` stems).
    public static func writeWAVFile(
        channels: [[Float]],
        sampleRate: Int = 48_000,
        bitDepth: Int = 24,
        to destinationURL: URL
    ) throws {
        let chCount = max(1, channels.count)
        let frameCount = channels.map(\.count).max() ?? 0
        let safeBits = (bitDepth == 16) ? 16 : 24
        let bytesPerSample = safeBits / 8
        let blockAlign = chCount * bytesPerSample
        let byteRate = sampleRate * blockAlign
        let dataByteSize = frameCount * blockAlign
        let riffChunkSize = 36 + dataByteSize

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var out = Data()
        out.reserveCapacity(44 + dataByteSize)

        // RIFF WAVE header (44 bytes)
        out.append(contentsOf: Array("RIFF".utf8))
        out.appendLE32(UInt32(truncatingIfNeeded: riffChunkSize))
        out.append(contentsOf: Array("WAVE".utf8))

        out.append(contentsOf: Array("fmt ".utf8))
        out.appendLE32(16) // PCM fmt chunk size
        out.appendLE16(1)  // AudioFormat = 1 (Linear PCM)
        out.appendLE16(UInt16(chCount))
        out.appendLE32(UInt32(sampleRate))
        out.appendLE32(UInt32(byteRate))
        out.appendLE16(UInt16(blockAlign))
        out.appendLE16(UInt16(safeBits))

        out.append(contentsOf: Array("data".utf8))
        out.appendLE32(UInt32(truncatingIfNeeded: dataByteSize))

        if safeBits == 24 {
            var pcmBytes = [UInt8](repeating: 0, count: dataByteSize)
            var writeIdx = 0
            for f in 0..<frameCount {
                for c in 0..<chCount {
                    let s = (f < channels[c].count) ? channels[c][f] : 0.0
                    let clamped = min(1.0, max(-1.0, Double(s)))
                    let scaled = Int32((clamped * 8_388_607.0).rounded())
                    pcmBytes[writeIdx] = UInt8(truncatingIfNeeded: scaled & 0xFF)
                    pcmBytes[writeIdx + 1] = UInt8(truncatingIfNeeded: (scaled >> 8) & 0xFF)
                    pcmBytes[writeIdx + 2] = UInt8(truncatingIfNeeded: (scaled >> 16) & 0xFF)
                    writeIdx += 3
                }
            }
            out.append(contentsOf: pcmBytes)
        } else {
            var pcmBytes = [UInt8](repeating: 0, count: dataByteSize)
            var writeIdx = 0
            for f in 0..<frameCount {
                for c in 0..<chCount {
                    let s = (f < channels[c].count) ? channels[c][f] : 0.0
                    let clamped = min(1.0, max(-1.0, Double(s)))
                    let scaled = Int16((clamped * 32_767.0).rounded())
                    let u = UInt16(bitPattern: scaled)
                    pcmBytes[writeIdx] = UInt8(u & 0xFF)
                    pcmBytes[writeIdx + 1] = UInt8((u >> 8) & 0xFF)
                    writeIdx += 2
                }
            }
            out.append(contentsOf: pcmBytes)
        }

        do {
            try out.write(to: destinationURL, options: .atomic)
        } catch {
            throw StudioMediaError.audioFileWriteFailed(error.localizedDescription)
        }
    }

    public static func inspectWAVHeader(at fileURL: URL) throws -> WAVHeaderMetadata {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 44), header.count >= 44 else {
            throw StudioMediaError.audioFileReadFailed("Invalid WAV header (< 44 bytes).")
        }
        guard String(bytes: header[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: header[8..<12], encoding: .ascii) == "WAVE" else {
            throw StudioMediaError.audioFileReadFailed("Not a valid RIFF WAVE file.")
        }

        let channels = Int(header.readLE16(at: 22))
        let sampleRate = Int(header.readLE32(at: 24))
        let bitsPerSample = Int(header.readLE16(at: 34))
        let dataBytes = Int(header.readLE32(at: 40))
        let blockAlign = max(1, channels * max(1, bitsPerSample / 8))
        let frames = dataBytes / blockAlign
        return WAVHeaderMetadata(
            sampleRate: sampleRate,
            channelCount: channels,
            bitsPerSample: bitsPerSample,
            frameCount: frames
        )
    }

    public static func readWAVChannels(at fileURL: URL) throws -> (metadata: WAVHeaderMetadata, channels: [[Float]]) {
        let data = try Data(contentsOf: fileURL)
        guard data.count >= 44 else {
            throw StudioMediaError.audioFileReadFailed("WAV file too short.")
        }
        let meta = try inspectWAVHeader(at: fileURL)
        let bytesPerSample = max(1, meta.bitsPerSample / 8)
        let blockAlign = meta.channelCount * bytesPerSample
        let availableFrames = min(meta.frameCount, (data.count - 44) / max(1, blockAlign))

        var out = Array(repeating: [Float](repeating: 0.0, count: availableFrames), count: meta.channelCount)
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 44
            for f in 0..<availableFrames {
                for c in 0..<meta.channelCount {
                    if meta.bitsPerSample == 24 {
                        let b0 = Int32(ptr[offset])
                        let b1 = Int32(ptr[offset + 1]) << 8
                        let b2 = Int32(Int8(bitPattern: ptr[offset + 2])) << 16 // Sign-extend 24-bit!
                        let val24 = b0 | b1 | b2
                        out[c][f] = Float(Double(val24) / 8_388_607.0)
                        offset += 3
                    } else {
                        let lo = UInt16(ptr[offset])
                        let hi = UInt16(ptr[offset + 1]) << 8
                        let val16 = Int16(bitPattern: lo | hi)
                        out[c][f] = Float(Double(val16) / 32_768.0)
                        offset += 2
                    }
                }
            }
        }
        return (meta, out)
    }
}

private extension Data {
    mutating func appendLE16(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE32(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE16(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1]) << 8
        return b0 | b1
    }

    func readLE32(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1]) << 8
        let b2 = UInt32(self[startIndex + offset + 2]) << 16
        let b3 = UInt32(self[startIndex + offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}

// MARK: - Lock-Free `−150 ms ... +150 ms` (`1 ms` Step) Circular Delay Buffer (`AudioDelayRingBuffer`)

/// Implements per-source `-150 ms ... +150 ms` (`1 ms` step) delay compensation on Mac using a `150 ms`
/// reference baseline (`effectiveDelayMs = 150 + delayMs`), so negative delays (`-150..-1 ms`) genuinely
/// advance relative to `0 ms` sources (`7200` samples at `48 kHz`).
public final class AudioDelayRingBuffer: @unchecked Sendable {
    public static let baselineReferenceMilliseconds: Int = StudioMediaConstants.delayReferenceBaselineMilliseconds // 150 ms

    private let capacityFrames: Int
    private let mask: Int
    private let sampleRate: Double
    private var leftRing: [Float]
    private var rightRing: [Float]
    private var writeCursor: Int = 0

    public init(sampleRate: Double = 48_000.0) {
        self.sampleRate = max(8_000.0, sampleRate)
        // Max delay = 300 ms -> 14,400 frames @ 48 kHz; 32,768 power-of-2 gives > 680 ms headroom!
        let pow2 = 32_768
        self.capacityFrames = pow2
        self.mask = pow2 - 1
        self.leftRing = [Float](repeating: 0.0, count: pow2)
        self.rightRing = [Float](repeating: 0.0, count: pow2)
    }

    public static func effectiveDelaySamples(forDelayMilliseconds delayMs: Int, sampleRate: Double = 48_000.0) -> Int {
        let clampedMs = min(max(delayMs, MixerSourceChannel.minDelayMs), MixerSourceChannel.maxDelayMs)
        let totalMs = Double(baselineReferenceMilliseconds + clampedMs)
        return max(0, Int(((totalMs * sampleRate) / 1000.0).rounded()))
    }

    public func reset() {
        for i in 0..<capacityFrames {
            leftRing[i] = 0.0
            rightRing[i] = 0.0
        }
        writeCursor = 0
    }

    /// Processes a mono signal block in lock-free fixed memory (zero heap allocations into ring).
    public func processMono(_ input: [Float], delayMilliseconds: Int) -> [Float] {
        var out = [Float](repeating: 0.0, count: input.count)
        let delaySamples = min(capacityFrames - 2, Self.effectiveDelaySamples(forDelayMilliseconds: delayMilliseconds, sampleRate: sampleRate))
        for i in 0..<input.count {
            leftRing[writeCursor] = input[i]
            let readIdx = (writeCursor - delaySamples) & mask
            out[i] = leftRing[readIdx]
            writeCursor = (writeCursor + 1) & mask
        }
        return out
    }

    /// Processes a stereo `(left, right)` block in lock-free fixed memory.
    public func processStereo(
        left: [Float],
        right: [Float],
        delayMilliseconds: Int
    ) -> (left: [Float], right: [Float]) {
        let count = min(left.count, right.count)
        var outL = [Float](repeating: 0.0, count: count)
        var outR = [Float](repeating: 0.0, count: count)
        let delaySamples = min(capacityFrames - 2, Self.effectiveDelaySamples(forDelayMilliseconds: delayMilliseconds, sampleRate: sampleRate))

        for i in 0..<count {
            leftRing[writeCursor] = left[i]
            rightRing[writeCursor] = right[i]
            let readIdx = (writeCursor - delaySamples) & mask
            outL[i] = leftRing[readIdx]
            outR[i] = rightRing[readIdx]
            writeCursor = (writeCursor + 1) & mask
        }
        return (outL, outR)
    }
}

// MARK: - Multi-Channel Device Buffer Input & Channel Extraction

public struct MultiChannelDeviceAudioBlock: Sendable {
    public var deviceID: String
    /// Non-interleaved per-channel sample arrays (`channels[0]` = Ch 1, `channels[1]` = Ch 2, ...).
    public var channels: [[Float]]
    public var frameCount: Int

    public init(deviceID: String, nonInterleavedChannels: [[Float]]) {
        self.deviceID = deviceID
        self.channels = nonInterleavedChannels
        self.frameCount = nonInterleavedChannels.first?.count ?? 0
    }

    public init(deviceID: String, interleavedSamples: [Float], channelCount: Int) {
        self.deviceID = deviceID
        let ch = max(1, channelCount)
        let frames = interleavedSamples.count / ch
        self.frameCount = frames
        var split = Array(repeating: [Float](repeating: 0.0, count: frames), count: ch)
        for f in 0..<frames {
            let base = f * ch
            for c in 0..<ch {
                split[c][f] = interleavedSamples[base + c]
            }
        }
        self.channels = split
    }
}

// MARK: - Multi-Device Studio Audio Mixer Engine (`StudioAudioMixerEngine`)

public struct MixerTakeRenderResult: Sendable {
    public var masterStereoAudio: StereoFloatAudioPayload
    public var stemDescriptors: [TakeStemDescriptor]
    public var keepSpeechResultsBySourceID: [UUID: KeepSpeechAnalysisResult]

    public init(
        masterStereoAudio: StereoFloatAudioPayload,
        stemDescriptors: [TakeStemDescriptor],
        keepSpeechResultsBySourceID: [UUID: KeepSpeechAnalysisResult]
    ) {
        self.masterStereoAudio = masterStereoAudio
        self.stemDescriptors = stemDescriptors
        self.keepSpeechResultsBySourceID = keepSpeechResultsBySourceID
    }
}

public final class StudioAudioMixerEngine: @unchecked Sendable {
    public static let processingSampleRate: Double = 48_000.0
    private static let meterWindowFrames: Int = 1600 // ~33.3 ms (30 Hz) @ 48 kHz

    private let lock = NSLock()
    private var stateValue: MixerState
    public let iPhoneJitterBuffer: AdaptiveAudioJitterBuffer
    public let metronomeEngine: StudioMetronomeEngine
    public let keepSpeechProcessor: KeepSpeechProcessor

    private var delayBuffersBySourceID: [UUID: AudioDelayRingBuffer] = [:]
    private var latestMeterFrameValue = MixerLevelMeterFrame()
    private var framesSinceLastMeterPublish: Int = 0

    // Active take raw 48 kHz recording accumulators (pre-fader / raw input per source for 48k/24-bit stems & Keep Speech)
    private var isRecordingTake: Bool = false
    private var isTakePaused: Bool = false
    private var recordedMonoBySourceID: [UUID: [Float]] = [:]
    private var recordedStereoBySourceID: [UUID: (left: [Float], right: [Float])] = [:]
    private var recordedFrameCount: Int = 0

    // Optional live monitoring AVAudioEngine
    private var monitoringEngine: AVAudioEngine?
    private var monitoringSourceNode: AVAudioSourceNode?
    private var monitorRingLeft = [Float](repeating: 0.0, count: 65_536)
    private var monitorRingRight = [Float](repeating: 0.0, count: 65_536)
    private var monitorWriteIndex: Int = 0
    private var monitorReadIndex: Int = 0

    // Live 48 kHz real-time quantum pump & per-device multi-channel ring buffers
    private static let liveQuantumFrames: Int = 512
    private let livePumpQueue = DispatchQueue(label: "com.pashamac.iphonestudio.mixer.livepump", qos: .userInteractive)
    private var livePumpTimer: DispatchSourceTimer?
    private var liveHardwareRunningFlag: Bool = false
    private var liveAUHALSyncEnabled: Bool = false
    private var deviceInputRingBuffers: [String: LockFreeMultiChannelRingBuffer] = [:]
    private let auhalSyncLock = NSLock()
    #if os(macOS)
    private var macAUHALPump: MacHardwareAudioInputPump?
    #endif

    public var onMeterFramePublished: (@Sendable (MixerLevelMeterFrame) -> Void)?
    public var onMixerStateChanged: (@Sendable (MixerState) -> Void)?

    public init(
        initialState: MixerState = MixerState(),
        iPhoneJitterBuffer: AdaptiveAudioJitterBuffer = AdaptiveAudioJitterBuffer(sampleRate: 48_000, framesPerPacket: 480, channels: 1),
        metronomeEngine: StudioMetronomeEngine = StudioMetronomeEngine()
    ) {
        var hydrated = initialState
        if hydrated.availableInputDevices.isEmpty {
            hydrated.availableInputDevices = CoreAudioDeviceCatalog.discoverInputDevices()
        }
        if hydrated.availableOutputDevices.isEmpty {
            hydrated.availableOutputDevices = CoreAudioDeviceCatalog.discoverOutputDevices()
        }
        self.stateValue = hydrated
        self.iPhoneJitterBuffer = iPhoneJitterBuffer
        self.metronomeEngine = metronomeEngine
        self.keepSpeechProcessor = KeepSpeechProcessor()
        #if os(macOS)
        self.macAUHALPump = MacHardwareAudioInputPump { [weak self] deviceUID, channels, sampleRate in
            self?.injectDeviceRingBufferAudio(
                deviceID: deviceUID,
                nonInterleavedChannels: channels,
                sampleRate: sampleRate
            )
        }
        #endif
    }

    deinit {
        stopLiveHardwareProcessing()
        stopMonitoringEngine()
    }

    public var isLiveHardwareProcessingRunning: Bool {
        lock.withLock { liveHardwareRunningFlag }
    }

    public var state: MixerState {
        lock.withLock { stateValue }
    }

    public var latestMeterFrame: MixerLevelMeterFrame {
        lock.withLock { latestMeterFrameValue }
    }

    public var activeHardwareInputDeviceIDs: Set<String> {
        #if os(macOS)
        return macAUHALPump?.activeDeviceUIDs ?? []
        #else
        return []
        #endif
    }

    // MARK: - Mixer Configuration & Remote Control Mutations

    public func refreshHardwareDevices(includeIPhoneMic: Bool = true) {
        let inputs = CoreAudioDeviceCatalog.discoverInputDevices(includeIPhoneMic: includeIPhoneMic)
        let outputs = CoreAudioDeviceCatalog.discoverOutputDevices()
        let inputsByID = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0) })

        let prevMonitoring = lock.withLock { (stateValue.monitoringEnabled, stateValue.monitoringOutputDeviceID) }
        mutateState { st in
            st.availableInputDevices = inputs
            st.availableOutputDevices = outputs

            for idx in st.sources.indices {
                let existing = st.sources[idx]
                if let matched = inputsByID[existing.deviceID] {
                    st.sources[idx].deviceName = matched.name
                    if let resolvedSelection = Self.matchingChannelSelection(existing.inputSelection, on: matched) {
                        st.sources[idx].inputSelection = resolvedSelection
                    } else if let fallbackSelection = matched.monoInputs.first ?? matched.stereoInputs.first {
                        st.sources[idx].inputSelection = fallbackSelection
                    }
                }
            }

            if st.monitoringOutputDeviceID == nil
                || (!outputs.isEmpty && !outputs.contains(where: { $0.id == st.monitoringOutputDeviceID })) {
                st.monitoringOutputDeviceID = outputs.first?.id
            }
        }
        let nextMonitoring = lock.withLock { (stateValue.monitoringEnabled, stateValue.monitoringOutputDeviceID) }
        if prevMonitoring != nextMonitoring {
            reconfigureLiveMonitoring()
        }
    }

    public func applyRemoteOrSetupMixerState(_ incoming: MixerState) {
        let prevMonitoring = lock.withLock { (stateValue.monitoringEnabled, stateValue.monitoringOutputDeviceID) }
        mutateState { st in
            let knownIn = st.availableInputDevices
            let knownOut = st.availableOutputDevices
            st = incoming
            if st.availableInputDevices.isEmpty { st.availableInputDevices = knownIn }
            if st.availableOutputDevices.isEmpty { st.availableOutputDevices = knownOut }
        }
        let nextMonitoring = lock.withLock { (stateValue.monitoringEnabled, stateValue.monitoringOutputDeviceID) }
        if prevMonitoring != nextMonitoring {
            reconfigureLiveMonitoring()
        }
    }

    public func addSource(_ source: MixerSourceChannel) {
        mutateState { st in
            st.addSource(source)
            if isRecordingTake {
                if source.inputSelection.isStereo {
                    recordedStereoBySourceID[source.id] = ([], [])
                } else {
                    recordedMonoBySourceID[source.id] = []
                }
            }
        }
    }

    @discardableResult
    public func addSource(deviceID: String? = nil) -> MixerSourceChannel {
        let (currentInputs, refreshedInputs) = resolveAvailableInputDevices(requiringDeviceID: deviceID)

        let chosenDevice: AudioDeviceDescriptor
        if let requestedID = deviceID {
            if let exact = currentInputs.first(where: { $0.id == requestedID }) {
                chosenDevice = exact
            } else if requestedID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id {
                chosenDevice = .defaultIPhoneMicrophone
            } else {
                chosenDevice = AudioDeviceDescriptor.makeWithChannelCount(
                    id: requestedID,
                    name: requestedID,
                    isIPhoneMicrophone: false,
                    channelCount: 1
                )
            }
        } else {
            chosenDevice = currentInputs.first(where: { !$0.isIPhoneMicrophone })
                ?? currentInputs.first
                ?? .defaultIPhoneMicrophone
        }

        let defaultInput = chosenDevice.monoInputs.first
            ?? chosenDevice.stereoInputs.first
            ?? .mono(channelIndex1Based: 1, systemName: "Input 1")

        let channel = MixerSourceChannel(
            deviceID: chosenDevice.id,
            deviceName: chosenDevice.name,
            inputSelection: defaultInput
        )

        mutateState { st in
            Self.mergeDiscoveredInputs(refreshedInputs, into: &st)
            if !st.availableInputDevices.contains(where: { $0.id == chosenDevice.id }) {
                st.availableInputDevices.append(chosenDevice)
            }
            st.addSource(channel)
            if isRecordingTake {
                if channel.inputSelection.isStereo {
                    recordedStereoBySourceID[channel.id] = ([], [])
                } else {
                    recordedMonoBySourceID[channel.id] = []
                }
            }
        }
        return channel
    }

    @discardableResult
    public func selectSourceDevice(sourceID: UUID, deviceID: String) -> Bool {
        let (currentInputs, refreshedInputs) = resolveAvailableInputDevices(requiringDeviceID: deviceID)
        guard let device = currentInputs.first(where: { $0.id == deviceID }) else {
            return false
        }
        let defaultInput = device.monoInputs.first
            ?? device.stereoInputs.first
            ?? .mono(channelIndex1Based: 1, systemName: "Input 1")

        var updated = false
        mutateState { st in
            Self.mergeDiscoveredInputs(refreshedInputs, into: &st)
            guard st.sources.contains(where: { $0.id == sourceID }) else { return }
            updated = true
            delayBuffersBySourceID[sourceID]?.reset()
            st.updateSource(id: sourceID) { ch in
                ch.deviceID = device.id
                ch.deviceName = device.name
                ch.inputSelection = defaultInput
            }
        }
        return updated
    }

    private func resolveAvailableInputDevices(requiringDeviceID deviceID: String?) -> (inputs: [AudioDeviceDescriptor], refreshed: [AudioDeviceDescriptor]?) {
        var currentInputs = lock.withLock { stateValue.availableInputDevices }
        var refreshedInputs: [AudioDeviceDescriptor]?
        if currentInputs.isEmpty || (deviceID != nil && !currentInputs.contains(where: { $0.id == deviceID })) {
            let discovered = CoreAudioDeviceCatalog.discoverInputDevices(includeIPhoneMic: true)
            refreshedInputs = discovered
            if !discovered.isEmpty {
                currentInputs = discovered
            }
        }
        return (currentInputs, refreshedInputs)
    }

    private static func mergeDiscoveredInputs(_ refreshedInputs: [AudioDeviceDescriptor]?, into state: inout MixerState) {
        guard let refreshedInputs else { return }
        var merged = refreshedInputs
        for existing in state.availableInputDevices where !merged.contains(where: { $0.id == existing.id }) {
            merged.append(existing)
        }
        state.availableInputDevices = merged
    }

    public func removeSource(id: UUID) {
        lock.withLock {
            delayBuffersBySourceID.removeValue(forKey: id)
            recordedMonoBySourceID.removeValue(forKey: id)
            recordedStereoBySourceID.removeValue(forKey: id)
        }
        mutateState { st in
            let removedDeviceID = st.sources.first(where: { $0.id == id })?.deviceID
            st.removeSource(id: id)
            if let devID = removedDeviceID,
               !st.sources.contains(where: { $0.deviceID == devID }) {
                deviceInputRingBuffers.removeValue(forKey: devID)
            }
        }
    }

    public func updateSource(id: UUID, _ mutate: (inout MixerSourceChannel) -> Void) {
        mutateState { $0.updateSource(id: id, mutate) }
    }

    public func resetSourcePanToCenter(id: UUID) {
        mutateState { $0.updateSource(id: id) { $0.resetPanToCenter() } }
    }

    public func setMonitoring(enabled: Bool, outputDeviceID: String? = nil) {
        mutateState { st in
            st.monitoringEnabled = enabled
            if let outputDeviceID {
                st.monitoringOutputDeviceID = outputDeviceID
            }
        }
        reconfigureLiveMonitoring()
    }

    public func ingestLiveIPhoneMicPacket(_ packet: LiveAudioPacketFrame) {
        iPhoneJitterBuffer.push(packet)
    }

    /// Feeds discrete multi-channel samples (`1..N`) into a device's `LockFreeMultiChannelRingBuffer`
    /// (used both by `MacHardwareAudioInputPump` AUHAL callbacks and deterministic loopback/CI tests).
    public func injectDeviceRingBufferAudio(
        deviceID: String,
        nonInterleavedChannels: [[Float]],
        sampleRate: Double = StudioAudioMixerEngine.processingSampleRate
    ) {
        guard !nonInterleavedChannels.isEmpty else { return }
        let ring = lock.withLock { () -> LockFreeMultiChannelRingBuffer in
            if let existing = deviceInputRingBuffers[deviceID] {
                return existing
            }
            let created = LockFreeMultiChannelRingBuffer(
                deviceID: deviceID,
                initialChannelCount: nonInterleavedChannels.count
            )
            deviceInputRingBuffers[deviceID] = created
            return created
        }
        ring.push(nonInterleavedChannels: nonInterleavedChannels, sampleRate: sampleRate)
    }

    /// Starts the real-time `48 kHz` (`512`-frame / `~10.67 ms`) hardware capture & mixing quantum pump,
    /// automatically pulling Mac AUHAL device channels + live `iPhoneJitterBuffer` + `metronomeEngine`
    /// into `processRealTimeQuantum(...)` for live meters, live monitoring, and live take stem/mix recording!
    public func startLiveHardwareProcessing(enableHardwareAUHALCapture: Bool = true) throws {
        stopLiveHardwareProcessing()

        lock.withLock {
            liveHardwareRunningFlag = true
            liveAUHALSyncEnabled = enableHardwareAUHALCapture
        }

        if enableHardwareAUHALCapture {
            syncActiveMacAUHALDevices()
        }
        if state.monitoringEnabled {
            reconfigureLiveMonitoring()
        }

        let quantumSeconds = Double(Self.liveQuantumFrames) / Self.processingSampleRate
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: livePumpQueue)
        timer.schedule(
            deadline: .now() + quantumSeconds,
            repeating: quantumSeconds,
            leeway: .microseconds(500)
        )
        timer.setEventHandler { [weak self] in
            self?.runLiveHardwareQuantumTick()
        }

        lock.withLock {
            if liveHardwareRunningFlag {
                livePumpTimer = timer
                timer.resume()
            }
        }
    }

    public func stopLiveHardwareProcessing() {
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            liveHardwareRunningFlag = false
            liveAUHALSyncEnabled = false
            let t = livePumpTimer
            livePumpTimer = nil
            return t
        }
        timer?.cancel()

        #if os(macOS)
        macAUHALPump?.stopAll()
        #endif
    }

    private func runLiveHardwareQuantumTick() {
        let (isRunning, activeMacDeviceIDs) = lock.withLock { () -> (Bool, Set<String>) in
            guard liveHardwareRunningFlag else { return (false, []) }
            let ids = Set(
                stateValue.sources
                    .map(\.deviceID)
                    .filter { $0 != AudioDeviceDescriptor.defaultIPhoneMicrophone.id }
            )
            return (true, ids)
        }
        guard isRunning else { return }

        var blocks: [String: MultiChannelDeviceAudioBlock] = [:]
        for devID in activeMacDeviceIDs {
            let ring: LockFreeMultiChannelRingBuffer? = lock.withLock { deviceInputRingBuffers[devID] }
            if let ring {
                blocks[devID] = ring.pop(frameCount: Self.liveQuantumFrames)
            }
        }

        _ = processRealTimeQuantum(
            frameCount: Self.liveQuantumFrames,
            deviceBlocks: blocks
        )
    }

    private func syncActiveMacAUHALDevices() {
        #if os(macOS)
        auhalSyncLock.withLock {
            let (shouldSync, activeUIDs) = lock.withLock { () -> (Bool, Set<String>) in
                guard liveHardwareRunningFlag && liveAUHALSyncEnabled else { return (false, []) }
                let uids = Set(
                    stateValue.sources
                        .map(\.deviceID)
                        .filter { $0 != AudioDeviceDescriptor.defaultIPhoneMicrophone.id }
                )
                return (true, uids)
            }
            if shouldSync {
                macAUHALPump?.syncActiveDevices(activeUIDs)
            }
        }
        #endif
    }

    // MARK: - Equal-Power Pan, Stereo Balance & Channel Extraction DSP

    /// Extracts Mono or Overlapping Stereo Pair (`1–2`, `2–3`, `3–4`, ...) samples from a multi-channel device block.
    public static func extractSourceChannels(
        selection: AudioInputChannelSelection,
        from block: MultiChannelDeviceAudioBlock,
        frameCount: Int
    ) -> (isStereo: Bool, left: [Float], right: [Float]) {
        switch selection {
        case .mono(let oneBasedIdx, _):
            let chIdx = oneBasedIdx - 1
            let mono: [Float]
            if chIdx >= 0 && chIdx < block.channels.count {
                mono = fitLength(block.channels[chIdx], count: frameCount)
            } else {
                mono = [Float](repeating: 0.0, count: frameCount)
            }
            return (false, mono, mono)

        case .stereoOverlapPair(let leftOneBased, let rightOneBased, _):
            let lIdx = leftOneBased - 1
            let rIdx = rightOneBased - 1
            let left: [Float] = (lIdx >= 0 && lIdx < block.channels.count)
                ? fitLength(block.channels[lIdx], count: frameCount)
                : [Float](repeating: 0.0, count: frameCount)
            let right: [Float] = (rIdx >= 0 && rIdx < block.channels.count)
                ? fitLength(block.channels[rIdx], count: frameCount)
                : [Float](repeating: 0.0, count: frameCount)
            return (true, left, right)
        }
    }

    /// Computes equal-power Mono Pan (`cos/sin`) or Studio Stereo Balance gains for `panOrBalance in [-1.0, +1.0]`.
    public static func computeChannelGains(
        isStereo: Bool,
        volume: Double,
        panOrBalance: Double
    ) -> (leftGain: Float, rightGain: Float) {
        let vol = Float(min(max(volume, MixerSourceChannel.minVolume), MixerSourceChannel.maxVolume))
        let p = min(max(panOrBalance, -1.0), 1.0)

        if !isStereo {
            // Equal-power constant-intensity mono pan law: theta in [0, pi/2]
            let theta = (p + 1.0) * (.pi * 0.25)
            return (vol * Float(cos(theta)), vol * Float(sin(theta)))
        } else {
            // Smooth equal-power stereo balance law: unity (1.0, 1.0) at center 0.0
            if abs(p) < 1e-6 {
                return (vol, vol)
            } else if p < 0.0 {
                let rightAtten = Float(cos((-p) * .pi * 0.5))
                return (vol, vol * max(0.0, rightAtten))
            } else {
                let leftAtten = Float(cos(p * .pi * 0.5))
                return (vol * max(0.0, leftAtten), vol)
            }
        }
    }

    public static func measurePeakAndRMS(_ samples: [Float]) -> (peak: Float, rms: Float) {
        guard !samples.isEmpty else { return (0.0, 0.0) }
        var peak: Float = 0.0
        var sumSq: Double = 0.0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
            sumSq += Double(s * s)
        }
        let rms = Float(sqrt(sumSq / Double(samples.count)))
        return (peak, rms)
    }

    // MARK: - Real-Time Mixing Step (Simultaneous iPhone Mic + Mac Devices + Delay + Mute/Solo + Meters)

    /// Processes one quantum (`frameCount` samples @ `48 kHz`) across all active `MixerSourceChannel` strips.
    @discardableResult
    public func processRealTimeQuantum(
        frameCount: Int,
        deviceBlocks: [String: MultiChannelDeviceAudioBlock],
        overrideIPhoneMicSamples: [Float]? = nil
    ) -> (masterLeft: [Float], masterRight: [Float], meterFrame: MixerLevelMeterFrame) {
        guard frameCount > 0 else {
            return ([], [], latestMeterFrame)
        }

        // Pull live iPhone mic samples from `AdaptiveAudioJitterBuffer` if any source uses `iphone.mic`
        let currentState = state
        let usesIPhoneMic = currentState.sources.contains(where: { $0.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id })
        let iPhoneBlock: MultiChannelDeviceAudioBlock?
        if let explicitIPhone = deviceBlocks[AudioDeviceDescriptor.defaultIPhoneMicrophone.id] {
            iPhoneBlock = explicitIPhone
        } else if let overrideSamples = overrideIPhoneMicSamples {
            iPhoneBlock = MultiChannelDeviceAudioBlock(
                deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id,
                nonInterleavedChannels: [Self.fitLength(overrideSamples, count: frameCount)]
            )
        } else if usesIPhoneMic {
            var pulled: [Float] = []
            pulled.reserveCapacity(frameCount)
            while pulled.count < frameCount {
                pulled.append(contentsOf: iPhoneJitterBuffer.popNextFrame())
            }
            iPhoneBlock = MultiChannelDeviceAudioBlock(
                deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id,
                nonInterleavedChannels: [Array(pulled.prefix(frameCount))]
            )
        } else {
            iPhoneBlock = nil
        }

        let metronomeSamples = metronomeEngine.renderLiveFrames(
            frameCount: frameCount,
            sampleRate: Self.processingSampleRate
        )
        let includeMetronomeInMaster = metronomeEngine.configuration.recordInMasterMix

        let anySoloed = currentState.hasAnySoloedChannel
        let masterGain = Float(currentState.masterVolume)

        var mixLeft = [Float](repeating: 0.0, count: frameCount)
        var mixRight = [Float](repeating: 0.0, count: frameCount)
        var sourceMeters: [UUID: ChannelMeterReading] = [:]

        lock.lock()
        let activelyCapturingTake = isRecordingTake && !isTakePaused

        for source in currentState.sources {
            let block: MultiChannelDeviceAudioBlock?
            if source.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id {
                block = iPhoneBlock
            } else {
                block = deviceBlocks[source.deviceID]
            }

            let extracted: (isStereo: Bool, left: [Float], right: [Float])
            if let block {
                extracted = Self.extractSourceChannels(selection: source.inputSelection, from: block, frameCount: frameCount)
            } else {
                extracted = (source.inputSelection.isStereo, [Float](repeating: 0.0, count: frameCount), [Float](repeating: 0.0, count: frameCount))
            }

            // Record raw pre-fader / pre-delay 48 kHz source stream for stems & post-take Keep Speech processing!
            if activelyCapturingTake {
                if extracted.isStereo {
                    var pair = recordedStereoBySourceID[source.id] ?? ([], [])
                    pair.left.append(contentsOf: extracted.left)
                    pair.right.append(contentsOf: extracted.right)
                    recordedStereoBySourceID[source.id] = pair
                } else {
                    var arr = recordedMonoBySourceID[source.id] ?? []
                    arr.append(contentsOf: extracted.left)
                    recordedMonoBySourceID[source.id] = arr
                }
            }

            // Apply per-source `-150 ms ... +150 ms` circular delay line
            let delayLine: AudioDelayRingBuffer
            if let existing = delayBuffersBySourceID[source.id] {
                delayLine = existing
            } else {
                let created = AudioDelayRingBuffer(sampleRate: Self.processingSampleRate)
                delayBuffersBySourceID[source.id] = created
                delayLine = created
            }

            let delayedL: [Float]
            let delayedR: [Float]
            if extracted.isStereo {
                let d = delayLine.processStereo(left: extracted.left, right: extracted.right, delayMilliseconds: source.delayMilliseconds)
                delayedL = d.left
                delayedR = d.right
            } else {
                let d = delayLine.processMono(extracted.left, delayMilliseconds: source.delayMilliseconds)
                delayedL = d
                delayedR = d
            }

            // Source post-gain meter reading (Mono = 1 meter, Stereo = separate L & R meters!)
            let vol = Float(source.volume)
            if extracted.isStereo {
                let g = Self.computeChannelGains(isStereo: true, volume: source.volume, panOrBalance: source.panOrBalance)
                let scaledL = delayedL.map { $0 * g.leftGain }
                let scaledR = delayedR.map { $0 * g.rightGain }
                let mL = Self.measurePeakAndRMS(scaledL)
                let mR = Self.measurePeakAndRMS(scaledR)
                sourceMeters[source.id] = .stereo(leftPeak: mL.peak, leftRMS: mL.rms, rightPeak: mR.peak, rightRMS: mR.rms)

                if source.isAudibleInMix(anyChannelSoloed: anySoloed) {
                    for i in 0..<frameCount {
                        mixLeft[i] += scaledL[i]
                        mixRight[i] += scaledR[i]
                    }
                }
            } else {
                let monoScaled = delayedL.map { $0 * vol }
                let m = Self.measurePeakAndRMS(monoScaled)
                sourceMeters[source.id] = .mono(peak: m.peak, rms: m.rms)

                if source.isAudibleInMix(anyChannelSoloed: anySoloed) {
                    let g = Self.computeChannelGains(isStereo: false, volume: source.volume, panOrBalance: source.panOrBalance)
                    for i in 0..<frameCount {
                        mixLeft[i] += delayedL[i] * g.leftGain
                        mixRight[i] += delayedL[i] * g.rightGain
                    }
                }
            }
        }

        if activelyCapturingTake {
            recordedFrameCount += frameCount
        }
        lock.unlock()

        // Mix Metronome into Master Stereo Out if `recordInMasterMix` is enabled; always mix into monitoring!
        var monitorLeft = [Float](repeating: 0.0, count: frameCount)
        var monitorRight = [Float](repeating: 0.0, count: frameCount)
        for i in 0..<frameCount {
            let metro = metronomeSamples[i]
            let masterBaseL = mixLeft[i] + (includeMetronomeInMaster ? metro : 0.0)
            let masterBaseR = mixRight[i] + (includeMetronomeInMaster ? metro : 0.0)
            mixLeft[i] = min(1.0, max(-1.0, masterBaseL * masterGain))
            mixRight[i] = min(1.0, max(-1.0, masterBaseR * masterGain))

            monitorLeft[i] = min(1.0, max(-1.0, (mixLeft[i] + (includeMetronomeInMaster ? 0.0 : metro))))
            monitorRight[i] = min(1.0, max(-1.0, (mixRight[i] + (includeMetronomeInMaster ? 0.0 : metro))))
        }

        if currentState.monitoringEnabled {
            enqueueMonitorSamples(left: monitorLeft, right: monitorRight)
        }

        let masterMLeft = Self.measurePeakAndRMS(mixLeft)
        let masterMRight = Self.measurePeakAndRMS(mixRight)
        let meterFrame = MixerLevelMeterFrame(
            sourceMeters: sourceMeters,
            masterLeftPeak: masterMLeft.peak,
            masterLeftRMS: masterMLeft.rms,
            masterRightPeak: masterMRight.peak,
            masterRightRMS: masterMRight.rms
        )

        var shouldPublishMeters = false
        var meterCallback: (@Sendable (MixerLevelMeterFrame) -> Void)?
        lock.withLock {
            latestMeterFrameValue = meterFrame
            framesSinceLastMeterPublish += frameCount
            if framesSinceLastMeterPublish >= Self.meterWindowFrames {
                framesSinceLastMeterPublish = 0
                shouldPublishMeters = true
                meterCallback = onMeterFramePublished
            }
        }
        if shouldPublishMeters {
            meterCallback?(meterFrame)
        }

        return (mixLeft, mixRight, meterFrame)
    }

    // MARK: - Take Recording Lifecycle, 48kHz/24-bit Stems, Clock-Drift & Keep-Speech Final Mixdown

    public func startTakeRecording() {
        lock.withLock {
            recordedMonoBySourceID.removeAll()
            recordedStereoBySourceID.removeAll()
            for src in stateValue.sources {
                if src.inputSelection.isStereo {
                    recordedStereoBySourceID[src.id] = ([], [])
                } else {
                    recordedMonoBySourceID[src.id] = []
                }
            }
            recordedFrameCount = 0
            isRecordingTake = true
            isTakePaused = false
        }
        metronomeEngine.startTakeTracking(at: 0.0)
    }

    public func pauseTakeRecording() {
        let elapsed = currentRecordedDurationSeconds
        lock.withLock {
            guard isRecordingTake else { return }
            isTakePaused = true
        }
        metronomeEngine.pauseTakeTracking(at: elapsed)
    }

    public func resumeTakeRecording() {
        let elapsed = currentRecordedDurationSeconds
        lock.withLock {
            guard isRecordingTake else { return }
            isTakePaused = false
        }
        metronomeEngine.resumeTakeTracking(at: elapsed)
    }

    public func cancelTakeRecording() {
        lock.withLock {
            isRecordingTake = false
            isTakePaused = false
            recordedMonoBySourceID.removeAll()
            recordedStereoBySourceID.removeAll()
            recordedFrameCount = 0
        }
        _ = metronomeEngine.finishTakeTracking(at: 0.0)
    }

    public var currentRecordedDurationSeconds: Double {
        lock.withLock { Double(recordedFrameCount) / Self.processingSampleRate }
    }

    /// Replaces the live Wi-Fi iPhone mic capture buffer with the lossless 48kHz/24-bit backup stem transferred from iPhone.
    public func replaceIPhoneSourceWithLosslessBackupStem(wavFileURL: URL) throws {
        let (_, channels) = try StemFileWriter.readWAVChannels(at: wavFileURL)
        guard let mono = channels.first else { return }
        lock.withLock {
            for src in stateValue.sources where src.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id {
                recordedMonoBySourceID[src.id] = mono
                recordedFrameCount = max(recordedFrameCount, mono.count)
            }
        }
    }

    /// Stops audio capture, applies `AudioDriftResampler` (`iPhoneClockDriftPPM`), runs post-recording
    /// `KeepSpeechProcessor` («Оставить речь») on enabled sources, writes optional `48 kHz / 24-bit` WAV stems
    /// (including `<TakeName>_Metronome.wav`), aligns `-150...+150 ms` source delays against video PTS `0`,
    /// and renders Master `Stereo Out` at `44.1 kHz` or `48 kHz`!
    public func stopAndRenderTakeMixdown(
        targetVideoDurationSeconds: Double? = nil,
        iPhoneClockDriftPPM: Double = 0.0,
        saveSeparateStems48k24bit: Bool = false,
        stemsDirectoryURL: URL? = nil,
        takeBaseName: String = "StudioTake"
    ) async throws -> MixerTakeRenderResult {
        let (snapshotState, rawMonoMap, rawStereoMap, capturedFrames) = lock.withLock { () -> (MixerState, [UUID: [Float]], [UUID: (left: [Float], right: [Float])], Int) in
            isRecordingTake = false
            isTakePaused = false
            return (stateValue, recordedMonoBySourceID, recordedStereoBySourceID, recordedFrameCount)
        }

        let fallbackDur = Double(capturedFrames) / Self.processingSampleRate
        let effectiveDurationSec = max(0.01, targetVideoDurationSeconds ?? fallbackDur)
        let targetFrames48k = max(1, Int((effectiveDurationSec * Self.processingSampleRate).rounded()))
        let metronomeIntervals = metronomeEngine.finishTakeTracking(at: effectiveDurationSec)

        var stemDescriptors: [TakeStemDescriptor] = []
        if saveSeparateStems48k24bit, let stemsDir = stemsDirectoryURL {
            try FileManager.default.createDirectory(at: stemsDir, withIntermediateDirectories: true)
        }

        let anySoloed = snapshotState.hasAnySoloedChannel
        var masterMix48kLeft = [Float](repeating: 0.0, count: targetFrames48k)
        var masterMix48kRight = [Float](repeating: 0.0, count: targetFrames48k)
        var keepSpeechReports: [UUID: KeepSpeechAnalysisResult] = [:]

        for (sourceIndex, source) in snapshotState.sources.enumerated() {
            let isIPhoneMic = (source.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id)
            let isStereo = source.inputSelection.isStereo

            var chL: [Float]
            var chR: [Float]
            if isStereo {
                let raw = rawStereoMap[source.id] ?? ([], [])
                chL = raw.left
                chR = raw.right
            } else {
                let raw = rawMonoMap[source.id] ?? []
                chL = raw
                chR = raw
            }

            // 1. Apply Clock Drift Resampling on remote iPhone microphone stream if drift != 0
            if isIPhoneMic && abs(iPhoneClockDriftPPM) > 1e-4 && !chL.isEmpty {
                chL = AudioDriftResampler.resampleMono(
                    chL,
                    inputSampleRate: Self.processingSampleRate,
                    outputSampleRate: Self.processingSampleRate,
                    driftPPM: iPhoneClockDriftPPM
                )
                if isStereo {
                    chR = AudioDriftResampler.resampleMono(
                        chR,
                        inputSampleRate: Self.processingSampleRate,
                        outputSampleRate: Self.processingSampleRate,
                        driftPPM: iPhoneClockDriftPPM
                    )
                } else {
                    chR = chL
                }
            }

            chL = Self.fitLength(chL, count: targetFrames48k)
            chR = isStereo ? Self.fitLength(chR, count: targetFrames48k) : chL

            // 2. Write dedicated 48 kHz / 24-bit raw synchronized source stem if requested
            var writtenStemURL: URL?
            if saveSeparateStems48k24bit, let stemsDir = stemsDirectoryURL {
                let safeTitle = RecordingSaveOptions.sanitizeFileNamePrefix("\(takeBaseName)_S\(sourceIndex + 1)_\(source.deviceName)")
                let stemURL = stemsDir.appendingPathComponent("\(safeTitle).wav")
                let stemChannels = isStereo ? [chL, chR] : [chL]
                try StemFileWriter.writeWAVFile(
                    channels: stemChannels,
                    sampleRate: 48_000,
                    bitDepth: 24,
                    to: stemURL
                )
                writtenStemURL = stemURL
                stemDescriptors.append(
                    TakeStemDescriptor(
                        sourceName: "\(source.deviceName) (\(source.inputSelection.displayTitle))",
                        filePath: stemURL.path,
                        isMetronome: false,
                        sampleRateHz: 48_000,
                        bitDepth: 24
                    )
                )
            }

            // 3. Post-Recording "Keep Speech" («Оставить речь») processor
            if source.keepSpeechEnabled {
                if isStereo {
                    let res = await keepSpeechProcessor.processStereo(
                        left: chL,
                        right: chR,
                        sampleRate: Self.processingSampleRate,
                        audioFileURL: writtenStemURL
                    )
                    chL = res.left
                    chR = res.right
                    keepSpeechReports[source.id] = res.analysis
                } else {
                    let res = await keepSpeechProcessor.processMono(
                        chL,
                        sampleRate: Self.processingSampleRate,
                        audioFileURL: writtenStemURL
                    )
                    chL = res.processedSamples
                    chR = chL
                    keepSpeechReports[source.id] = res.analysis
                }
            }

            // 4. Exact sample-accurate `-150 ms ... +150 ms` shift relative to video PTS 0.0
            let signedShiftSamples = Int(((Double(source.delayMilliseconds) * Self.processingSampleRate) / 1000.0).rounded())
            let shiftedL = Self.applyExactSignedSampleShift(chL, shiftSamples: signedShiftSamples)
            let shiftedR = isStereo ? Self.applyExactSignedSampleShift(chR, shiftSamples: signedShiftSamples) : shiftedL

            // 5. Mute / Solo + Volume + Pan / Balance into Master 48 kHz Stereo Bus
            if source.isAudibleInMix(anyChannelSoloed: anySoloed) {
                let gains = Self.computeChannelGains(
                    isStereo: isStereo,
                    volume: source.volume,
                    panOrBalance: source.panOrBalance
                )
                for i in 0..<targetFrames48k {
                    masterMix48kLeft[i] += shiftedL[i] * gains.leftGain
                    masterMix48kRight[i] += shiftedR[i] * gains.rightGain
                }
            }
        }

        // 6. Metronome Intervals: dedicated 48k/24-bit stem + optional inclusion in Master Stereo Out
        let hasActiveMetronome = !metronomeIntervals.isEmpty
        if hasActiveMetronome || metronomeEngine.configuration.recordInMasterMix {
            let metroTrack48k = StudioMetronomeEngine.renderIntervalsTrack(
                intervals: metronomeIntervals,
                totalDurationSeconds: effectiveDurationSec,
                sampleRate: Self.processingSampleRate
            )

            if saveSeparateStems48k24bit, hasActiveMetronome, let stemsDir = stemsDirectoryURL {
                let metroURL = stemsDir.appendingPathComponent("\(RecordingSaveOptions.sanitizeFileNamePrefix(takeBaseName))_Metronome.wav")
                try StemFileWriter.writeWAVFile(
                    channels: [metroTrack48k],
                    sampleRate: 48_000,
                    bitDepth: 24,
                    to: metroURL
                )
                stemDescriptors.append(
                    TakeStemDescriptor(
                        sourceName: "Metronome",
                        filePath: metroURL.path,
                        isMetronome: true,
                        sampleRateHz: 48_000,
                        bitDepth: 24
                    )
                )
            }

            if metronomeEngine.configuration.recordInMasterMix {
                let n = min(targetFrames48k, metroTrack48k.count)
                for i in 0..<n {
                    masterMix48kLeft[i] += metroTrack48k[i]
                    masterMix48kRight[i] += metroTrack48k[i]
                }
            }
        }

        // 7. Apply Master Volume & Soft Limiter Clamp
        let masterVol = Float(snapshotState.masterVolume)
        for i in 0..<targetFrames48k {
            masterMix48kLeft[i] = min(1.0, max(-1.0, masterMix48kLeft[i] * masterVol))
            masterMix48kRight[i] = min(1.0, max(-1.0, masterMix48kRight[i] * masterVol))
        }

        // 8. Convert Master Stereo Out to requested MasterSampleRate (`44.1 kHz` or `48 kHz`)
        let finalLeft: [Float]
        let finalRight: [Float]
        if snapshotState.masterSampleRate == .hz44100 {
            let resampled = AudioDriftResampler.resampleStereo(
                left: masterMix48kLeft,
                right: masterMix48kRight,
                inputSampleRate: 48_000.0,
                outputSampleRate: 44_100.0,
                driftPPM: 0.0
            )
            finalLeft = resampled.left
            finalRight = resampled.right
        } else {
            finalLeft = masterMix48kLeft
            finalRight = masterMix48kRight
        }

        return MixerTakeRenderResult(
            masterStereoAudio: StereoFloatAudioPayload(
                left: finalLeft,
                right: finalRight,
                sampleRate: snapshotState.masterSampleRate
            ),
            stemDescriptors: stemDescriptors,
            keepSpeechResultsBySourceID: keepSpeechReports
        )
    }

    // MARK: - Mac Live Output Monitoring (`AVAudioEngine` + CoreAudio `AudioDeviceID` Routing)

    private func reconfigureLiveMonitoring() {
        let (enabled, targetUID) = lock.withLock { (stateValue.monitoringEnabled, stateValue.monitoringOutputDeviceID) }
        guard enabled else {
            stopMonitoringEngine()
            return
        }

        stopMonitoringEngine()

        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.processingSampleRate, channels: 2) else {
            return
        }

        let sourceNode = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let count = Int(frameCount)
            guard let self else {
                for buf in abl {
                    if let mData = buf.mData { memset(mData, 0, Int(buf.mDataByteSize)) }
                }
                return noErr
            }
            self.dequeueMonitorSamples(into: abl, frameCount: count)
            return noErr
        }

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: format)

        #if os(macOS)
        if let uid = targetUID,
           let audioDeviceID = CoreAudioDeviceCatalog.resolveCoreAudioDeviceID(forUID: uid),
           let outputUnit = engine.outputNode.audioUnit {
            var devID = audioDeviceID
            AudioUnitSetProperty(
                outputUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }
        #endif

        do {
            try engine.start()
            lock.withLock {
                self.monitoringEngine = engine
                self.monitoringSourceNode = sourceNode
            }
        } catch {
            engine.stop()
        }
    }

    private func stopMonitoringEngine() {
        let engine = lock.withLock { () -> AVAudioEngine? in
            let e = monitoringEngine
            monitoringEngine = nil
            monitoringSourceNode = nil
            return e
        }
        engine?.stop()
    }

    private func enqueueMonitorSamples(left: [Float], right: [Float]) {
        lock.withLock {
            let cap = monitorRingLeft.count
            let mask = cap - 1
            let n = min(left.count, right.count)
            for i in 0..<n {
                monitorRingLeft[monitorWriteIndex] = left[i]
                monitorRingRight[monitorWriteIndex] = right[i]
                monitorWriteIndex = (monitorWriteIndex + 1) & mask
                if monitorWriteIndex == monitorReadIndex {
                    monitorReadIndex = (monitorReadIndex + 1) & mask
                }
            }
        }
    }

    private func dequeueMonitorSamples(into abl: UnsafeMutableAudioBufferListPointer, frameCount: Int) {
        lock.withLock {
            let mask = monitorRingLeft.count - 1
            let lOut = (abl.count > 0) ? abl[0].mData?.assumingMemoryBound(to: Float.self) : nil
            let rOut = (abl.count > 1) ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil

            for i in 0..<frameCount {
                if monitorReadIndex != monitorWriteIndex {
                    let l = monitorRingLeft[monitorReadIndex]
                    let r = monitorRingRight[monitorReadIndex]
                    monitorReadIndex = (monitorReadIndex + 1) & mask
                    lOut?[i] = l
                    rOut?[i] = r
                } else {
                    lOut?[i] = 0.0
                    rOut?[i] = 0.0
                }
            }
        }
    }

    // MARK: - Internal Helpers

    private func mutateState(_ mutate: (inout MixerState) -> Void) {
        let (snapshot, cb, needsAUHALSync) = lock.withLock { () -> (MixerState, (@Sendable (MixerState) -> Void)?, Bool) in
            mutate(&stateValue)
            return (stateValue, onMixerStateChanged, liveHardwareRunningFlag && liveAUHALSyncEnabled)
        }
        if needsAUHALSync {
            syncActiveMacAUHALDevices()
        }
        cb?(snapshot)
    }

    private static func matchingChannelSelection(
        _ selection: AudioInputChannelSelection,
        on device: AudioDeviceDescriptor
    ) -> AudioInputChannelSelection? {
        switch selection {
        case .mono(let chIdx, _):
            return device.monoInputs.first {
                if case .mono(let idx, _) = $0 { return idx == chIdx }
                return false
            }
        case .stereoOverlapPair(let leftIdx, let rightIdx, _):
            return device.stereoInputs.first {
                if case .stereoOverlapPair(let l, let r, _) = $0 {
                    return l == leftIdx && r == rightIdx
                }
                return false
            }
        }
    }

    private static func fitLength(_ input: [Float], count: Int) -> [Float] {
        if input.count == count { return input }
        if input.count > count { return Array(input.prefix(count)) }
        return input + [Float](repeating: 0.0, count: count - input.count)
    }

    /// Shifts `samples` by `shiftSamples` (`> 0` = delay right, `< 0` = advance left!).
    public static func applyExactSignedSampleShift(_ samples: [Float], shiftSamples: Int) -> [Float] {
        let n = samples.count
        guard n > 0, shiftSamples != 0 else { return samples }
        var out = [Float](repeating: 0.0, count: n)
        if shiftSamples > 0 {
            if shiftSamples < n {
                for i in shiftSamples..<n {
                    out[i] = samples[i - shiftSamples]
                }
            }
        } else {
            let advance = -shiftSamples
            if advance < n {
                for i in 0..<(n - advance) {
                    out[i] = samples[i + advance]
                }
            }
        }
        return out
    }
}

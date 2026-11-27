import Foundation
@preconcurrency import AVFoundation
import AudioToolbox
#if os(macOS)
import CoreAudio
#endif
import StudioCore

// MARK: - Pre-Allocated Multi-Channel Circular Ring Buffer (`LockFreeMultiChannelRingBuffer`)

/// High-speed multi-channel circular buffer preserving all discrete channels `1..N`
/// (supporting both Mono `1..N` and Overlapping Stereo Pairs `1–2, 2–3, 3–4, ...`) at `48 kHz`.
public final class LockFreeMultiChannelRingBuffer: @unchecked Sendable {
    public let deviceID: String
    public let capacityFrames: Int
    private let mask: Int
    private let lock = NSLock()

    private var channelStorage: [[Float]]
    private var readCursor: Int = 0
    private var writeCursor: Int = 0
    private var availableFramesCount: Int = 0

    public init(deviceID: String, initialChannelCount: Int = 2, capacityPowerOfTwo: Int = 65_536) {
        self.deviceID = deviceID
        let cap = max(4_096, capacityPowerOfTwo)
        self.capacityFrames = cap
        self.mask = cap - 1
        let chCount = max(1, initialChannelCount)
        self.channelStorage = Array(
            repeating: [Float](repeating: 0.0, count: cap),
            count: chCount
        )
    }

    public var availableFrames: Int {
        lock.withLock { availableFramesCount }
    }

    public var channelCount: Int {
        lock.withLock { channelStorage.count }
    }

    /// Pushes discrete non-interleaved channel frames, resampling automatically to `48_000 Hz` if needed.
    public func push(nonInterleavedChannels: [[Float]], sampleRate: Double = 48_000.0) {
        guard !nonInterleavedChannels.isEmpty else { return }
        let resampledChannels: [[Float]]
        if abs(sampleRate - 48_000.0) > 0.5 && sampleRate > 1_000.0 {
            resampledChannels = nonInterleavedChannels.map { ch in
                AudioDriftResampler.resampleMono(
                    ch,
                    inputSampleRate: sampleRate,
                    outputSampleRate: 48_000.0,
                    driftPPM: 0.0,
                    mode: .cubicHermite4Point
                )
            }
        } else {
            resampledChannels = nonInterleavedChannels
        }

        let frames = resampledChannels.first?.count ?? 0
        guard frames > 0 else { return }

        lock.withLock {
            if resampledChannels.count > channelStorage.count {
                let extra = resampledChannels.count - channelStorage.count
                for _ in 0..<extra {
                    channelStorage.append([Float](repeating: 0.0, count: capacityFrames))
                }
            }

            let chTotal = channelStorage.count
            for f in 0..<frames {
                let wIdx = writeCursor
                for c in 0..<chTotal {
                    let val: Float = (c < resampledChannels.count && f < resampledChannels[c].count)
                        ? resampledChannels[c][f]
                        : 0.0
                    channelStorage[c][wIdx] = val
                }
                writeCursor = (writeCursor + 1) & mask
                if availableFramesCount < capacityFrames {
                    availableFramesCount += 1
                } else {
                    readCursor = (readCursor + 1) & mask
                }
            }
        }
    }

    /// Pops `frameCount` frames across all discrete channels, zero-padding any underrun tail cleanly.
    public func pop(frameCount: Int) -> MultiChannelDeviceAudioBlock {
        guard frameCount > 0 else {
            return MultiChannelDeviceAudioBlock(deviceID: deviceID, nonInterleavedChannels: [[]])
        }

        return lock.withLock {
            let chTotal = max(1, channelStorage.count)
            var out = Array(
                repeating: [Float](repeating: 0.0, count: frameCount),
                count: chTotal
            )
            let toRead = min(frameCount, availableFramesCount)
            for f in 0..<toRead {
                let rIdx = readCursor
                for c in 0..<chTotal {
                    out[c][f] = channelStorage[c][rIdx]
                }
                readCursor = (readCursor + 1) & mask
            }
            availableFramesCount -= toRead
            return MultiChannelDeviceAudioBlock(deviceID: deviceID, nonInterleavedChannels: out)
        }
    }

    public func reset() {
        lock.withLock {
            readCursor = 0
            writeCursor = 0
            availableFramesCount = 0
        }
    }
}

// MARK: - Live Microphone Capture Streamer & Local 48kHz/24-bit Stem Recorder (`MicrophoneCaptureStreamer`)

/// Captures live microphone audio via `AVAudioEngine`, resamples cleanly to `48 kHz` mono `Float32`,
/// emits sequence-numbered `480`-sample (`10 ms`) `LiveAudioPacketFrame` packets for Wi-Fi streaming
/// (`EncryptedPeerSession.sendLiveAudioPacket`), AND records a pause-compensated local `48 kHz / 24-bit` WAV stem
/// for both standalone iPhone Photos muxing and lossless post-take Mac Mixer backup alignment.
public final class MicrophoneCaptureStreamer: @unchecked Sendable {
    public static let targetSampleRate: Double = 48_000.0
    public static let packetFrameCount: Int = 480 // 10 ms @ 48 kHz

    private enum LocalStemState {
        case idle
        case recording
        case paused
    }

    public let streamID: UInt16
    private let lock = NSLock()

    private var audioEngine: AVAudioEngine?
    private var hardwareRunningFlag: Bool = false

    // Stateful drift-free resampler accumulators (for e.g. 44.1 kHz -> 48 kHz hardware inputs)
    private var lastIngestSampleRate: Double = 48_000.0
    private var totalIngestedInputFrames: UInt64 = 0
    private var totalEmittedResampledFrames: UInt64 = 0
    private var resampleHistoryTail: [Float] = []

    // 480-sample (10 ms) packetizer state
    private var pendingPacketSamples: [Float] = []
    private var pendingPacketTimestampSeconds: Double = 0.0
    private var nextSequenceNumber: UInt32 = 1
    public private(set) var emittedPacketCount: UInt64 = 0

    // Pause-compensated local 48 kHz / 24-bit WAV stem state
    private var stemState: LocalStemState = .idle
    private var localStemFileURL: URL?
    private var recordedStemSamples: [Float] = []

    public var onLiveAudioPacket: (@Sendable (LiveAudioPacketFrame) -> Void)?

    public init(streamID: UInt16 = 1) {
        self.streamID = streamID
    }

    deinit {
        stopHardwareCapture()
    }

    public var isHardwareCaptureRunning: Bool {
        lock.withLock { hardwareRunningFlag }
    }

    public var isRecordingLocalStem: Bool {
        lock.withLock { stemState == .recording || stemState == .paused }
    }

    public var isLocalStemPaused: Bool {
        lock.withLock { stemState == .paused }
    }

    public var recordedStemSampleCount: Int {
        lock.withLock { recordedStemSamples.count }
    }

    public var recordedStemDurationSeconds: Double {
        Double(recordedStemSampleCount) / Self.targetSampleRate
    }

    // MARK: - Live Hardware Microphone Capture (`AVAudioEngine` + `AVAudioSession`)

    public func startHardwareCapture() throws {
        stopHardwareCapture()

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // 0x4 == allowBluetooth / allowBluetoothHFP bit across all iOS versions without SDK deprecation noise
        let btOption = AVAudioSession.CategoryOptions(rawValue: 0x4)
        let categoryOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP, btOption]
        try session.setCategory(.playAndRecord, mode: .videoRecording, options: categoryOptions)
        try? session.setPreferredSampleRate(Self.targetSampleRate)
        try? session.setPreferredIOBufferDuration(0.010)
        try session.setActive(true)
        #endif

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0.0, hwFormat.channelCount > 0 else {
            throw StudioMediaError.audioEngineRenderFailed("Hardware microphone input reports 0 channels or 0 Hz.")
        }

        let tapSampleRate = hwFormat.sampleRate
        inputNode.installTap(onBus: 0, bufferSize: 480, format: hwFormat) { [weak self] pcmBuffer, audioTime in
            guard let self else { return }
            let mono = Self.extractMonoFloatSamples(from: pcmBuffer)
            guard !mono.isEmpty else { return }
            let tsSec: Double
            if audioTime.isHostTimeValid {
                tsSec = AVAudioTime.seconds(forHostTime: audioTime.hostTime)
            } else {
                tsSec = ClockSyncEngine.monotonicSeconds()
            }
            self.ingestExternalPCMFrames(mono, sampleRate: tapSampleRate, captureTimeSeconds: tsSec)
        }

        do {
            try engine.start()
            lock.withLock {
                self.audioEngine = engine
                self.hardwareRunningFlag = true
            }
        } catch {
            inputNode.removeTap(onBus: 0)
            throw StudioMediaError.audioEngineRenderFailed(error.localizedDescription)
        }
    }

    public func stopHardwareCapture() {
        let engine = lock.withLock { () -> AVAudioEngine? in
            hardwareRunningFlag = false
            let e = audioEngine
            audioEngine = nil
            return e
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    // MARK: - Deterministic & Hardware PCM Ingestion (`any SampleRate -> 48 kHz -> 480-sample Packets + Stem`)

    public func ingestExternalPCMFrames(
        _ samples: [Float],
        sampleRate: Double,
        captureTimeSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) {
        guard !samples.isEmpty, sampleRate > 1_000.0 else { return }

        var packetsToEmit: [LiveAudioPacketFrame] = []
        var packetCallback: (@Sendable (LiveAudioPacketFrame) -> Void)?

        lock.withLock {
            let samples48k = convertChunkTo48kHzLocked(samples, inputSampleRate: sampleRate)
            guard !samples48k.isEmpty else { return }

            // 1. Append to pause-compensated local 48 kHz / 24-bit WAV stem buffer when actively recording
            if stemState == .recording {
                recordedStemSamples.append(contentsOf: samples48k)
            }

            // 2. Packetize into exact 480-sample (10 ms @ 48 kHz) LiveAudioPacketFrames
            if pendingPacketSamples.isEmpty {
                pendingPacketTimestampSeconds = captureTimeSeconds
            } else {
                // If previous residual existed, back-compute head timestamp seamlessly
                let expectedNext = pendingPacketTimestampSeconds + Double(pendingPacketSamples.count) / Self.targetSampleRate
                if abs(captureTimeSeconds - expectedNext) > 0.25 {
                    pendingPacketTimestampSeconds = captureTimeSeconds - Double(pendingPacketSamples.count) / Self.targetSampleRate
                }
            }

            pendingPacketSamples.append(contentsOf: samples48k)
            packetCallback = onLiveAudioPacket

            while pendingPacketSamples.count >= Self.packetFrameCount {
                let slice = Array(pendingPacketSamples.prefix(Self.packetFrameCount))
                pendingPacketSamples.removeFirst(Self.packetFrameCount)

                let seq = nextSequenceNumber
                nextSequenceNumber &+= 1
                let pkt = LiveAudioPacketFrame(
                    streamID: streamID,
                    sequenceNumber: seq,
                    captureTimestampSeconds: pendingPacketTimestampSeconds,
                    sampleRate: 48_000,
                    channelCount: 1,
                    interleavedSamples: slice
                )
                pendingPacketTimestampSeconds += Double(Self.packetFrameCount) / Self.targetSampleRate
                emittedPacketCount &+= 1
                packetsToEmit.append(pkt)
            }
        }

        if let cb = packetCallback {
            for pkt in packetsToEmit {
                cb(pkt)
            }
        }
    }

    // MARK: - Pause-Compensated Local `48 kHz / 24-bit` WAV Stem Lifecycle

    public func startLocalStemRecording(to fileURL: URL) throws {
        try? FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        lock.withLock {
            self.localStemFileURL = fileURL
            self.recordedStemSamples.removeAll(keepingCapacity: true)
            self.stemState = .recording
        }
    }

    public func pause() {
        lock.withLock {
            guard stemState == .recording else { return }
            stemState = .paused
        }
    }

    public func resume() {
        lock.withLock {
            guard stemState == .paused else { return }
            stemState = .recording
        }
    }

    @discardableResult
    public func stop() throws -> URL? {
        let (targetURL, samplesToWrite) = lock.withLock { () -> (URL?, [Float]) in
            let u = localStemFileURL
            let s = recordedStemSamples
            stemState = .idle
            localStemFileURL = nil
            recordedStemSamples = []
            return (u, s)
        }
        guard let url = targetURL else { return nil }
        try StemFileWriter.writeWAVFile(
            channels: [samplesToWrite],
            sampleRate: 48_000,
            bitDepth: 24,
            to: url
        )
        return url
    }

    public func cancel() {
        let urlToDelete = lock.withLock { () -> URL? in
            let u = localStemFileURL
            stemState = .idle
            localStemFileURL = nil
            recordedStemSamples.removeAll()
            return u
        }
        if let url = urlToDelete {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Internal Conversion Helpers

    private func convertChunkTo48kHzLocked(_ chunk: [Float], inputSampleRate: Double) -> [Float] {
        if abs(inputSampleRate - Self.targetSampleRate) <= 0.5 {
            return chunk
        }
        if abs(inputSampleRate - lastIngestSampleRate) > 0.5 {
            lastIngestSampleRate = inputSampleRate
            totalIngestedInputFrames = 0
            totalEmittedResampledFrames = 0
            resampleHistoryTail.removeAll()
        }

        totalIngestedInputFrames &+= UInt64(chunk.count)
        let targetCumulativeOut = UInt64((Double(totalIngestedInputFrames) * Self.targetSampleRate / inputSampleRate).rounded())
        guard targetCumulativeOut > totalEmittedResampledFrames else {
            resampleHistoryTail = Array(chunk.suffix(4))
            return []
        }

        let desiredOutCount = Int(targetCumulativeOut - totalEmittedResampledFrames)
        let prefixCount = resampleHistoryTail.count
        let combined = resampleHistoryTail + chunk
        let step = inputSampleRate / Self.targetSampleRate

        var out = [Float](repeating: 0.0, count: desiredOutCount)
        let maxIdx = combined.count - 1
        combined.withUnsafeBufferPointer { inBuf in
            guard let inPtr = inBuf.baseAddress else { return }
            for i in 0..<desiredOutCount {
                let pos = Double(prefixCount) + Double(i) * step
                let i1 = Int(floor(pos))
                let frac = Float(pos - Double(i1))

                let p0 = inPtr[min(max(0, i1 - 1), maxIdx)]
                let p1 = inPtr[min(max(0, i1), maxIdx)]
                let p2 = inPtr[min(max(0, i1 + 1), maxIdx)]
                let p3 = inPtr[min(max(0, i1 + 2), maxIdx)]

                let c0 = p1
                let c1 = 0.5 * (p2 - p0)
                let c2 = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3
                let c3 = 0.5 * (p3 - p0) + 1.5 * (p1 - p2)
                let sample = ((c3 * frac + c2) * frac + c1) * frac + c0
                out[i] = min(1.0, max(-1.0, sample))
            }
        }

        resampleHistoryTail = Array(combined.suffix(4))
        totalEmittedResampledFrames = targetCumulativeOut
        return out
    }

    private static func extractMonoFloatSamples(from pcmBuffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(pcmBuffer.frameLength)
        guard frames > 0 else { return [] }
        if let floatCh = pcmBuffer.floatChannelData {
            return Array(UnsafeBufferPointer(start: floatCh[0], count: frames))
        }
        if let int16Ch = pcmBuffer.int16ChannelData {
            let ptr = int16Ch[0]
            var out = [Float](repeating: 0.0, count: frames)
            for i in 0..<frames {
                out[i] = Float(ptr[i]) / 32_768.0
            }
            return out
        }
        return []
    }
}

// MARK: - macOS CoreAudio AUHAL Multi-Channel Hardware Input Driver (`MacHardwareAudioInputPump`)

#if os(macOS)
public final class MacHardwareAudioInputPump: @unchecked Sendable {
    public typealias DeviceAudioDeliveryHandler = @Sendable (_ deviceUID: String, _ channels: [[Float]], _ sampleRate: Double) -> Void

    private final class AUHALDeviceStream {
        let deviceUID: String
        let audioDeviceID: AudioDeviceID
        let sampleRate: Double
        let channelCount: Int
        let maxFramesPerSlice: Int
        let deliveryHandler: DeviceAudioDeliveryHandler

        var audioUnit: AudioComponentInstance?
        let ablRawPointer: UnsafeMutableRawPointer
        let ablByteSize: Int
        let channelFloatPointers: [UnsafeMutablePointer<Float>]
        var scratchChannels: [[Float]]

        init?(
            deviceUID: String,
            audioDeviceID: AudioDeviceID,
            deliveryHandler: @escaping DeviceAudioDeliveryHandler
        ) {
            self.deviceUID = deviceUID
            self.audioDeviceID = audioDeviceID
            self.deliveryHandler = deliveryHandler

            var compDesc = AudioComponentDescription(
                componentType: kAudioUnitType_Output,
                componentSubType: kAudioUnitSubType_HALOutput,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
            guard let comp = AudioComponentFindNext(nil, &compDesc) else { return nil }
            var unit: AudioComponentInstance?
            guard AudioComponentInstanceNew(comp, &unit) == noErr, let au = unit else { return nil }

            // Enable Input (bus 1) & Disable Output (bus 0)
            var enableInput: UInt32 = 1
            var disableOutput: UInt32 = 0
            guard AudioUnitSetProperty(
                au,
                kAudioOutputUnitProperty_EnableIO,
                kAudioUnitScope_Input,
                1,
                &enableInput,
                UInt32(MemoryLayout<UInt32>.size)
            ) == noErr,
            AudioUnitSetProperty(
                au,
                kAudioOutputUnitProperty_EnableIO,
                kAudioUnitScope_Output,
                0,
                &disableOutput,
                UInt32(MemoryLayout<UInt32>.size)
            ) == noErr else {
                AudioComponentInstanceDispose(au)
                return nil
            }

            var devID = audioDeviceID
            guard AudioUnitSetProperty(
                au,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            ) == noErr else {
                AudioComponentInstanceDispose(au)
                return nil
            }

            // Query hardware input stream format on bus 1 input scope
            var hwASBD = AudioStreamBasicDescription()
            var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioUnitGetProperty(
                au,
                kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Input,
                1,
                &hwASBD,
                &asbdSize
            ) == noErr, hwASBD.mChannelsPerFrame > 0, hwASBD.mSampleRate > 1_000 else {
                AudioComponentInstanceDispose(au)
                return nil
            }

            let chCount = max(1, min(64, Int(hwASBD.mChannelsPerFrame)))
            let hwRate = hwASBD.mSampleRate
            let maxFrames = 4_096

            // Configure client output stream format on bus 1 output scope as discrete non-interleaved Float32
            var clientASBD = AudioStreamBasicDescription(
                mSampleRate: hwRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4,
                mChannelsPerFrame: UInt32(chCount),
                mBitsPerChannel: 32,
                mReserved: 0
            )
            guard AudioUnitSetProperty(
                au,
                kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Output,
                1,
                &clientASBD,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            ) == noErr else {
                AudioComponentInstanceDispose(au)
                return nil
            }

            var maxSliceProp = UInt32(maxFrames)
            _ = AudioUnitSetProperty(
                au,
                kAudioUnitProperty_MaximumFramesPerSlice,
                kAudioUnitScope_Global,
                0,
                &maxSliceProp,
                UInt32(MemoryLayout<UInt32>.size)
            )

            self.sampleRate = hwRate
            self.channelCount = chCount
            self.maxFramesPerSlice = maxFrames
            self.audioUnit = au

            // Pre-allocate AudioBufferList + per-channel Float32 buffers
            let headerOffset = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers) ?? 8
            let totalABLBytes = headerOffset + chCount * MemoryLayout<AudioBuffer>.stride
            self.ablByteSize = totalABLBytes
            self.ablRawPointer = UnsafeMutableRawPointer.allocate(
                byteCount: totalABLBytes,
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            self.ablRawPointer.initializeMemory(as: UInt8.self, repeating: 0, count: totalABLBytes)

            var ptrs: [UnsafeMutablePointer<Float>] = []
            ptrs.reserveCapacity(chCount)
            for _ in 0..<chCount {
                let p = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames)
                p.initialize(repeating: 0.0, count: maxFrames)
                ptrs.append(p)
            }
            self.channelFloatPointers = ptrs
            self.scratchChannels = Array(
                repeating: [Float](repeating: 0.0, count: 512),
                count: chCount
            )

            var callbackStruct = AURenderCallbackStruct(
                inputProc: Self.auhalInputProc,
                inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
            )
            guard AudioUnitSetProperty(
                au,
                kAudioOutputUnitProperty_SetInputCallback,
                kAudioUnitScope_Global,
                0,
                &callbackStruct,
                UInt32(MemoryLayout<AURenderCallbackStruct>.size)
            ) == noErr,
            AudioUnitInitialize(au) == noErr,
            AudioOutputUnitStart(au) == noErr else {
                AudioComponentInstanceDispose(au)
                self.audioUnit = nil
                for p in ptrs { p.deallocate() }
                self.ablRawPointer.deallocate()
                return nil
            }
        }

        func stopAndDispose() {
            if let au = audioUnit {
                AudioOutputUnitStop(au)
                AudioUnitUninitialize(au)
                AudioComponentInstanceDispose(au)
                audioUnit = nil
            }
            for p in channelFloatPointers {
                p.deallocate()
            }
            ablRawPointer.deallocate()
        }

        private static let auhalInputProc: AURenderCallback = { (
            inRefCon,
            ioActionFlags,
            inTimeStamp,
            inBusNumber,
            inNumberFrames,
            _
        ) -> OSStatus in
            let stream = Unmanaged<AUHALDeviceStream>.fromOpaque(inRefCon).takeUnretainedValue()
            guard let au = stream.audioUnit else { return noErr }
            let frames = Int(inNumberFrames)
            guard frames > 0 && frames <= stream.maxFramesPerSlice else { return noErr }

            let ablPtr = stream.ablRawPointer.assumingMemoryBound(to: AudioBufferList.self)
            ablPtr.pointee.mNumberBuffers = UInt32(stream.channelCount)
            let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
            let byteCount = UInt32(frames * MemoryLayout<Float>.size)

            for c in 0..<stream.channelCount {
                buffers[c] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: byteCount,
                    mData: UnsafeMutableRawPointer(stream.channelFloatPointers[c])
                )
            }

            let status = AudioUnitRender(
                au,
                ioActionFlags,
                inTimeStamp,
                inBusNumber,
                inNumberFrames,
                ablPtr
            )
            guard status == noErr else { return status }

            var discrete: [[Float]] = []
            discrete.reserveCapacity(stream.channelCount)
            for c in 0..<stream.channelCount {
                discrete.append(Array(UnsafeBufferPointer(start: stream.channelFloatPointers[c], count: frames)))
            }
            stream.deliveryHandler(stream.deviceUID, discrete, stream.sampleRate)
            return noErr
        }
    }

    private let lock = NSLock()
    private let deliveryHandler: DeviceAudioDeliveryHandler
    private var activeStreamsByUID: [String: AUHALDeviceStream] = [:]

    public init(deliveryHandler: @escaping DeviceAudioDeliveryHandler) {
        self.deliveryHandler = deliveryHandler
    }

    deinit {
        stopAll()
    }

    public var activeDeviceUIDs: Set<String> {
        lock.withLock { Set(activeStreamsByUID.keys) }
    }

    /// Starts AUHAL capture streams for any newly requested Mac input `deviceUIDs` and stops removed ones.
    public func syncActiveDevices(_ requestedUIDs: Set<String>) {
        let filtered = requestedUIDs.filter { $0 != AudioDeviceDescriptor.defaultIPhoneMicrophone.id }
        lock.withLock {
            let obsolete = Set(activeStreamsByUID.keys).subtracting(filtered)
            for uid in obsolete {
                if let stream = activeStreamsByUID.removeValue(forKey: uid) {
                    stream.stopAndDispose()
                }
            }

            for uid in filtered {
                guard let devID = CoreAudioDeviceCatalog.resolveCoreAudioDeviceID(forUID: uid) else {
                    if let stale = activeStreamsByUID.removeValue(forKey: uid) {
                        stale.stopAndDispose()
                    }
                    continue
                }
                if let existing = activeStreamsByUID[uid] {
                    if existing.audioDeviceID == devID {
                        continue
                    }
                    existing.stopAndDispose()
                    activeStreamsByUID.removeValue(forKey: uid)
                }
                if let stream = AUHALDeviceStream(
                    deviceUID: uid,
                    audioDeviceID: devID,
                    deliveryHandler: deliveryHandler
                ) {
                    activeStreamsByUID[uid] = stream
                }
            }
        }
    }

    public func stopAll() {
        let streams = lock.withLock { () -> [AUHALDeviceStream] in
            let all = Array(activeStreamsByUID.values)
            activeStreamsByUID.removeAll()
            return all
        }
        for s in streams {
            s.stopAndDispose()
        }
    }
}
#endif

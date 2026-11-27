import Foundation
import CoreVideo
import VideoToolbox
import StudioCore
import LanVidCore

// MARK: - Sender Configuration (`LANVidSenderConfiguration`)

public struct LANVidSenderConfiguration: Equatable, Sendable {
    public var destinationHost: String
    public var destinationPort: UInt16
    public var preset: PreviewPreset
    public var orientation: CaptureOrientation
    public var codec: LANVidCodecKind
    public var quality: Int
    public var mtu: Int
    public var fecGroupSize: Int
    public var adaptiveQuality: Bool
    public var keyframeIntervalFrames: UInt32
    public var scaleDownExceedingPreset: Bool
    public var matchRecordingExactProfile: Bool
    public var overrideWidth: Int?
    public var overrideHeight: Int?
    public var overrideFPS: Double?
    public var overrideBitrateKbps: UInt32?

    public init(
        destinationHost: String, destinationPort: UInt16 = 5000, preset: PreviewPreset = .p1080Detailed,
        orientation: CaptureOrientation = .landscape, codec: LANVidCodecKind = .h265, quality: Int = 82,
        mtu: Int = 1400, fecGroupSize: Int = 6, adaptiveQuality: Bool = false, keyframeIntervalFrames: UInt32 = 180,
        scaleDownExceedingPreset: Bool = true, overrideWidth: Int? = nil, overrideHeight: Int? = nil,
        overrideFPS: Double? = nil, overrideBitrateKbps: UInt32? = nil, matchRecordingExactProfile: Bool = false
    ) {
        self.destinationHost = destinationHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.destinationPort = destinationPort == 0 ? 5000 : destinationPort
        self.preset = preset; self.orientation = orientation; self.codec = codec
        self.quality = min(max(quality, 1), 100); self.mtu = min(max(mtu, 512), 1472)
        self.fecGroupSize = max(0, min(16, fecGroupSize)); self.adaptiveQuality = adaptiveQuality
        self.keyframeIntervalFrames = max(1, keyframeIntervalFrames)
        self.scaleDownExceedingPreset = scaleDownExceedingPreset
        self.matchRecordingExactProfile = matchRecordingExactProfile
        self.overrideWidth = overrideWidth; self.overrideHeight = overrideHeight
        self.overrideFPS = overrideFPS; self.overrideBitrateKbps = overrideBitrateKbps
    }
}

// MARK: - Zero-Copy & Non-Blocking Coalescing Sender Engine (`LANVidSenderEngine`)

public final class LANVidSenderEngine: @unchecked Sendable {
    private struct PendingFrameSlot {
        let pixelBuffer: CVPixelBuffer
        let timestampUs: UInt32
        let targetDimensions: (width: Int, height: Int)?
    }

    private let handleLock = NSLock()
    private let mailboxLock = NSLock()
    private let scaleLock = NSLock()
    private let encodeQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.sender.encode", qos: .userInteractive)

    private var senderHandle: OpaquePointer?
    private var isRunningValue: Bool = false
    private var adaptiveWiFiFECValue: Bool = true
    private var activePresetValue: PreviewPreset = .p1080Detailed
    private var activeOrientationValue: CaptureOrientation = .landscape
    private var activeCodecValue: LANVidCodecKind = .h265
    private var scaleDownExceedingPresetValue: Bool = true
    private var matchRecordingExactProfileValue: Bool = false
    private var recordingFPSValue: Int = 60
    private var activeBitrateKbpsValue: UInt32 = 9000
    private var activePaceMbpsValue: Double = 0.0

    private var pendingSlot: PendingFrameSlot?
    private var workerDrainActive: Bool = false
    private var lastAcceptedPTSSeconds: Double = -1_000_000.0
    private var droppedStaleFramesCount: UInt64 = 0
    private var simulatedEncodeDelaySecondsForTest: Double = 0.0

    private var transferSession: VTPixelTransferSession?
    private var scaledPool: CVPixelBufferPool?
    private var scaledPoolWidth: Int = 0
    private var scaledPoolHeight: Int = 0

    public init() {}
    deinit { stop() }

    public var isRunning: Bool { handleLock.withLock { isRunningValue } }
    public var activePreset: PreviewPreset { mailboxLock.withLock { activePresetValue } }
    public var activeOrientation: CaptureOrientation { mailboxLock.withLock { activeOrientationValue } }
    public var activeCodec: LANVidCodecKind { handleLock.withLock { activeCodecValue } }
    public var droppedStaleFrames: UInt64 { mailboxLock.withLock { droppedStaleFramesCount } }
    public var matchRecordingExactProfile: Bool { mailboxLock.withLock { matchRecordingExactProfileValue } }
    public var recordingFPS: Int { mailboxLock.withLock { recordingFPSValue } }
    public var activeBitrateKbps: UInt32 { mailboxLock.withLock { activeBitrateKbpsValue } }
    public var activePaceMbps: Double { handleLock.withLock { activePaceMbpsValue } }

    public static func resolvedPaceMbps(destinationHost: String, bitrateKbps: UInt32) -> Double {
        _ = (destinationHost, bitrateKbps)
        return 0.0
    }

    public static func recommendedWiFiFECGroupSize(bitrateKbps: UInt32, adaptiveWiFiJitter: Bool) -> Int {
        guard adaptiveWiFiJitter else { return 2 }
        if bitrateKbps <= 10_000 { return 4 }
        if bitrateKbps <= 20_000 { return 8 }
        return 12
    }

    public func setSimulatedEncodeDelayForTest(_ delaySeconds: Double) {
        mailboxLock.withLock { simulatedEncodeDelaySecondsForTest = max(0, delaySeconds) }
    }

    public func start(configuration: LANVidSenderConfiguration) throws {
        try LANVidRuntime.ensureInitialized()
        guard !configuration.destinationHost.isEmpty else {
            throw LANVidError.startFailed(code: LV_ERR_INVALID_ARG.rawValue, message: "Destination host is empty")
        }
        stop()

        let presetDims = configuration.preset.dimensions(for: configuration.orientation)
        let width = configuration.overrideWidth ?? presetDims.width
        let height = configuration.overrideHeight ?? presetDims.height
        let defaultFPS = configuration.matchRecordingExactProfile ? max(60, configuration.preset.maxFPS) : min(configuration.preset.maxFPS, 60)
        let fps = max(1.0, min(120.0, configuration.overrideFPS ?? Double(defaultFPS)))
        let bitrateKbps = configuration.overrideBitrateKbps ?? UInt32(max(250.0, configuration.preset.targetEncodeBitrateMbps * 1000.0))
        let paceMbps = Self.resolvedPaceMbps(destinationHost: configuration.destinationHost, bitrateKbps: bitrateKbps)

        try handleLock.withLock {
            guard let handle = lv_sender_create() else {
                throw LANVidError.handleAllocationFailed(component: "LvSenderHandle")
            }
            var sdkCfg = LV_SenderConfig()
            lv_sdk_sender_config_default(&sdkCfg)
            LANVidCInterop.writeFixedCString(configuration.destinationHost, into: &sdkCfg.dest_ip)
            sdkCfg.dest_port = configuration.destinationPort
            sdkCfg.width = Int32(max(64, width))
            sdkCfg.height = Int32(max(64, height))
            sdkCfg.fps = fps
            sdkCfg.quality = Int32(configuration.quality)
            sdkCfg.chroma = Int32(LV_CHROMA_420.rawValue)
            sdkCfg.mtu = Int32(configuration.mtu)
            sdkCfg.enable_crc = 0
            sdkCfg.fec_group_size = Int32(configuration.fecGroupSize)
            sdkCfg.adaptive_quality = configuration.adaptiveQuality ? 1 : 0
            sdkCfg.pace_mbps = paceMbps
            sdkCfg.codec = configuration.codec.sdkCodecValue
            sdkCfg.bitrate_kbps = bitrateKbps
            sdkCfg.keyframe_interval = configuration.keyframeIntervalFrames

            let rc = lv_sdk_sender_start(handle, &sdkCfg)
            guard rc >= 0 else {
                lv_sender_destroy(handle)
                throw LANVidError.startFailed(code: rc, message: LANVidError.sdkMessage(for: rc))
            }
            self.senderHandle = handle; self.isRunningValue = true
            self.adaptiveWiFiFECValue = configuration.fecGroupSize >= 4
            self.activeCodecValue = configuration.codec; self.activePaceMbpsValue = paceMbps
        }

        mailboxLock.withLock {
            self.activePresetValue = configuration.preset
            self.activeOrientationValue = configuration.orientation
            self.scaleDownExceedingPresetValue = configuration.scaleDownExceedingPreset
            self.matchRecordingExactProfileValue = configuration.matchRecordingExactProfile
            self.recordingFPSValue = max(15, Int(fps.rounded()))
            self.activeBitrateKbpsValue = bitrateKbps
            self.pendingSlot = nil; self.lastAcceptedPTSSeconds = -1_000_000.0
        }
    }

    public func start(
        destinationHost: String, destinationPort: UInt16, preset: PreviewPreset = .p1080Detailed,
        orientation: CaptureOrientation = .landscape, codec: LANVidCodecKind = .h265,
        fecGroupSize: Int = 6, adaptiveQuality: Bool = false, matchRecordingExactProfile: Bool = false
    ) throws {
        try start(configuration: LANVidSenderConfiguration(
            destinationHost: destinationHost, destinationPort: destinationPort, preset: preset,
            orientation: orientation, codec: codec, fecGroupSize: fecGroupSize,
            adaptiveQuality: adaptiveQuality, matchRecordingExactProfile: matchRecordingExactProfile
        ))
    }

    public func stop() {
        mailboxLock.withLock {
            pendingSlot = nil
            lastAcceptedPTSSeconds = -1_000_000.0
        }
        handleLock.withLock {
            isRunningValue = false
            activePaceMbpsValue = 0.0
            if let handle = senderHandle {
                lv_sender_stop(handle)
                lv_sender_destroy(handle)
                senderHandle = nil
            }
        }
        scaleLock.withLock {
            if let ts = transferSession {
                VTPixelTransferSessionInvalidate(ts)
                transferSession = nil
            }
            scaledPool = nil; scaledPoolWidth = 0; scaledPoolHeight = 0
        }
    }

    // MARK: - Synchronous Zero-Copy Frame Submission

    public func pushPixelBufferSync(_ pixelBuffer: CVPixelBuffer, timestampUs: UInt32 = 0) throws {
        let width = Int32(CVPixelBufferGetWidth(pixelBuffer))
        let height = Int32(CVPixelBufferGetHeight(pixelBuffer))

        // True zero-copy hardware VideoToolbox path (no CPU pixel lock, copy, or YUV packing).
        let nativeRC: Int32 = try handleLock.withLock {
            guard isRunningValue, let handle = senderHandle else { throw LANVidError.notRunning }
            guard activeCodecValue != .dct else { return LV_ERR_UNSUPPORTED.rawValue }
            let rawPtr = Unmanaged.passUnretained(pixelBuffer).toOpaque()
            return lv_sender_push_cvpixelbuffer(handle, rawPtr, width, height, timestampUs)
        }
        if nativeRC == LV_OK.rawValue {
            return
        }
        if nativeRC != LV_ERR_UNSUPPORTED.rawValue {
            if nativeRC < 0 {
                throw LANVidError.pushFailed(code: nativeRC, message: LANVidError.sdkMessage(for: nativeRC))
            }
            return
        }

        let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        guard lockStatus == kCVReturnSuccess else { throw LANVidError.pixelBufferLockFailed(lockStatus) }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)

        let rc: Int32 = try handleLock.withLock {
            guard isRunningValue, let handle = senderHandle else { throw LANVidError.notRunning }
            switch pixelFormat {
            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
                guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
                      let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
                    throw LANVidError.unsupportedPixelFormat(pixelFormat)
                }
                let yStride = Int32(CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0))
                let uvStride = Int32(CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1))
                return lv_sender_push_cvpixelbuffer_planes(
                    handle, yBase.assumingMemoryBound(to: UInt8.self), yStride,
                    uvBase.assumingMemoryBound(to: UInt8.self), uvStride,
                    width, height, Int32(LV_PIXEL_FORMAT_NV12.rawValue), timestampUs
                )
            case kCVPixelFormatType_32BGRA:
                guard let bgraBase = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                    throw LANVidError.unsupportedPixelFormat(pixelFormat)
                }
                let stride = Int32(CVPixelBufferGetBytesPerRow(pixelBuffer))
                return lv_sender_push_cvpixelbuffer_planes(
                    handle, bgraBase.assumingMemoryBound(to: UInt8.self), stride,
                    nil, 0, width, height, Int32(LV_PIXEL_FORMAT_BGRA8888.rawValue), timestampUs
                )
            case kCVPixelFormatType_32RGBA:
                guard let rgbaBase = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                    throw LANVidError.unsupportedPixelFormat(pixelFormat)
                }
                let stride = Int32(CVPixelBufferGetBytesPerRow(pixelBuffer))
                return lv_sender_push_packed_frame(
                    handle, rgbaBase.assumingMemoryBound(to: UInt8.self),
                    width, height, stride, Int32(LV_PIXEL_FORMAT_RGBA8888.rawValue), timestampUs
                )
            default:
                throw LANVidError.unsupportedPixelFormat(pixelFormat)
            }
        }
        if rc < 0 {
            throw LANVidError.pushFailed(code: rc, message: LANVidError.sdkMessage(for: rc))
        }
    }

    // MARK: - Non-Blocking Camera Submission (FPS Decimation + 1-Slot Coalescing Mailbox)

    public func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTimeSeconds: Double, captureFPS: Int) {
        let shouldSchedule: Bool = mailboxLock.withLock {
            let preset = activePresetValue
            let targetMaxFPS = matchRecordingExactProfileValue
                ? min(120, max(1, captureFPS))
                : max(1, min(60, captureFPS))
            if captureFPS > targetMaxFPS && presentationTimeSeconds >= lastAcceptedPTSSeconds {
                if (presentationTimeSeconds - lastAcceptedPTSSeconds) < ((1.0 / Double(targetMaxFPS)) * 0.88) {
                    return false
                }
            }
            lastAcceptedPTSSeconds = presentationTimeSeconds

            // Pass timestampUs = 0 so LanVidCore stamps lv::now_us32() on its MasterClock-synced steady_clock!
            let tsUs: UInt32 = 0
            let srcW = CVPixelBufferGetWidth(pixelBuffer), srcH = CVPixelBufferGetHeight(pixelBuffer)
            let targetDims: (width: Int, height: Int)?
            if matchRecordingExactProfileValue {
                targetDims = nil
            } else {
                let effOrient: CaptureOrientation = (srcH > srcW) ? .portrait : (srcW > srcH ? .landscape : activeOrientationValue)
                let pDims = preset.dimensions(for: effOrient)
                targetDims = (scaleDownExceedingPresetValue && (srcW > pDims.width || srcH > pDims.height))
                    ? (pDims.width & ~1, pDims.height & ~1) : nil
            }

            if pendingSlot != nil { droppedStaleFramesCount &+= 1 }
            pendingSlot = PendingFrameSlot(pixelBuffer: pixelBuffer, timestampUs: tsUs, targetDimensions: targetDims)
            if !workerDrainActive { workerDrainActive = true; return true }
            return false
        }
        if shouldSchedule {
            encodeQueue.async { [weak self] in self?.drainPendingMailbox() }
        }
    }

    private func drainPendingMailbox() {
        while true {
            let (nextSlot, testDelay): (PendingFrameSlot?, Double) = mailboxLock.withLock {
                guard let slot = pendingSlot else { workerDrainActive = false; return (nil, 0) }
                pendingSlot = nil
                return (slot, simulatedEncodeDelaySecondsForTest)
            }
            guard let slot = nextSlot else { return }
            if testDelay > 0 { Thread.sleep(forTimeInterval: testDelay) }
            let buf: CVPixelBuffer
            if let d = slot.targetDimensions, let scaled = downscaleHardwareIfNeeded(slot.pixelBuffer, width: d.width, height: d.height) {
                buf = scaled
            } else {
                buf = slot.pixelBuffer
            }
            try? pushPixelBufferSync(buf, timestampUs: slot.timestampUs)
        }
    }

    private func downscaleHardwareIfNeeded(_ src: CVPixelBuffer, width: Int, height: Int) -> CVPixelBuffer? {
        guard isRunning else { return nil }
        let (session, pool): (VTPixelTransferSession?, CVPixelBufferPool?) = scaleLock.withLock {
            if transferSession == nil {
                var created: VTPixelTransferSession?
                if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &created) == noErr,
                   let created {
                    VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
                    VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Trim)
                    transferSession = created
                }
            }
            if scaledPool == nil || scaledPoolWidth != width || scaledPoolHeight != height {
                scaledPool = LANVidPixelBufferHelpers.makePixelBufferPool(
                    width: width, height: height, pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, minimumBufferCount: 6
                )
                scaledPoolWidth = width; scaledPoolHeight = height
            }
            return (transferSession, scaledPool)
        }
        guard let session, let pool else { return nil }
        var dst: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dst) == kCVReturnSuccess,
              let outBuffer = dst,
              VTPixelTransferSessionTransferImage(session, from: src, to: outBuffer) == noErr else { return nil }
        LANVidPixelBufferHelpers.applyRec709Attachments(to: outBuffer)
        return outBuffer
    }

    // MARK: - MasterClock Audio Submission & Live Transport Controls

    public func pushAudioFloat32(_ samples: [Float], sampleRate: Int = 48_000, channels: Int = 2, timestampUs: UInt32 = 0) throws {
        try pushAudioChunked(samples, sampleRate: sampleRate, channels: channels, format: LV_AUDIO_FORMAT_F32, timestampUs: timestampUs)
    }

    public func pushAudioPCM16(_ samples: [Int16], sampleRate: Int = 48_000, channels: Int = 2, timestampUs: UInt32 = 0) throws {
        try pushAudioChunked(samples, sampleRate: sampleRate, channels: channels, format: LV_AUDIO_FORMAT_PCM16, timestampUs: timestampUs)
    }

    private func pushAudioChunked<Sample>(
        _ samples: [Sample], sampleRate: Int, channels: Int, format: LV_AudioFormat, timestampUs: UInt32
    ) throws {
        guard (1...2).contains(channels), sampleRate > 0, !samples.isEmpty else { return }
        let totalFrames = samples.count / channels
        guard totalFrames > 0 else { return }
        let maxFramesPerChunk = max(1, 1920 / (channels * MemoryLayout<Sample>.size))
        try handleLock.withLock {
            guard isRunningValue, let handle = senderHandle else { throw LANVidError.notRunning }
            try samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                var frameOffset = 0
                while frameOffset < totalFrames {
                    let countFrames = min(maxFramesPerChunk, totalFrames - frameOffset)
                    let chunkTs: UInt32 = timestampUs == 0 ? 0
                        : timestampUs &+ UInt32((UInt64(frameOffset) * 1_000_000) / UInt64(sampleRate))
                    let rc = lv_sender_push_audio_chunk(
                        handle, base.advanced(by: frameOffset * channels), Int32(countFrames),
                        Int32(sampleRate), Int32(channels), Int32(format.rawValue), chunkTs
                    )
                    if rc < 0 { throw LANVidError.pushFailed(code: rc, message: LANVidError.sdkMessage(for: rc)) }
                    frameOffset += countFrames
                }
            }
        }
    }

    public func updatePreset(_ preset: PreviewPreset, orientation: CaptureOrientation? = nil) {
        let (isMatchRecording, kbps): (Bool, UInt32) = mailboxLock.withLock {
            activePresetValue = preset
            if let orientation { activeOrientationValue = orientation }
            if matchRecordingExactProfileValue { return (true, activeBitrateKbpsValue) }
            let nextKbps = UInt32(max(250.0, preset.targetEncodeBitrateMbps * 1000.0))
            activeBitrateKbpsValue = nextKbps
            return (false, nextKbps)
        }
        handleLock.withLock {
            guard isRunningValue, let handle = senderHandle else { return }
            if !isMatchRecording { _ = lv_sender_set_bitrate(handle, kbps) }
            _ = lv_sender_force_keyframe(handle)
        }
    }

    public func updateStreamProfile(
        preset: PreviewPreset, orientation: CaptureOrientation, matchRecording: Bool,
        recordingResolution: CaptureResolution, recordingFPS: Int, recordingBitrateMbps: Int
    ) {
        let kbps: UInt32
        if matchRecording {
            kbps = UInt32(max(500, recordingBitrateMbps * 1000))
            mailboxLock.withLock {
                activeOrientationValue = orientation; matchRecordingExactProfileValue = true
                recordingFPSValue = max(15, recordingFPS); activeBitrateKbpsValue = kbps
            }
        } else {
            let clampedPreset = preset.clamped(to: recordingResolution)
            kbps = UInt32(max(250.0, clampedPreset.targetEncodeBitrateMbps * 1000.0))
            mailboxLock.withLock {
                activePresetValue = clampedPreset; activeOrientationValue = orientation
                matchRecordingExactProfileValue = false; recordingFPSValue = max(15, recordingFPS)
                activeBitrateKbpsValue = kbps
            }
        }
        handleLock.withLock {
            guard isRunningValue, let handle = senderHandle else { return }
            _ = lv_sender_set_fec_group(handle, Int32(Self.recommendedWiFiFECGroupSize(bitrateKbps: kbps, adaptiveWiFiJitter: adaptiveWiFiFECValue)))
            _ = lv_sender_set_bitrate(handle, kbps)
            _ = lv_sender_force_keyframe(handle)
        }
    }

    public func setBitrateKbps(_ bitrateKbps: UInt32) {
        let clamped = max(100, bitrateKbps)
        mailboxLock.withLock { activeBitrateKbpsValue = clamped }
        handleLock.withLock { if isRunningValue, let h = senderHandle { _ = lv_sender_set_bitrate(h, clamped) } }
    }

    public func forceKeyframe() {
        handleLock.withLock { if isRunningValue, let h = senderHandle { _ = lv_sender_force_keyframe(h) } }
    }

    public func setFecGroupSize(_ fecGroupSize: Int) {
        handleLock.withLock { if isRunningValue, let h = senderHandle { _ = lv_sender_set_fec_group(h, Int32(max(0, min(16, fecGroupSize)))) } }
    }

    public func currentMetrics() -> LANVidStreamMetrics {
        let dropped = droppedStaleFrames
        return handleLock.withLock {
            guard isRunningValue, let handle = senderHandle else { return LANVidStreamMetrics(droppedStaleFrames: dropped) }
            var raw = LV_StreamStats()
            guard lv_sender_get_stream_stats(handle, &raw) == LV_OK.rawValue else { return LANVidStreamMetrics(droppedStaleFrames: dropped) }
            return LANVidStreamMetrics(sdkStats: raw, droppedStaleFrames: dropped)
        }
    }

    public func currentTelemetry(requestedPreset: PreviewPreset, effectivePreset: PreviewPreset? = nil) -> PreviewTelemetry {
        let eff = effectivePreset ?? activePreset, m = currentMetrics(), fb = eff.landscapeDimensions
        return PreviewTelemetry(
            transportMode: .lanvidPrivate, requestedPreset: requestedPreset, effectivePreset: eff,
            actualWidth: m.width > 0 ? m.width : fb.width, actualHeight: m.height > 0 ? m.height : fb.height,
            actualFPS: m.fps, networkBitrate: m.bitrateMbps > 0 ? .measuredLANVidMbps(m.bitrateMbps) : .unavailableForLANVid,
            rttMilliseconds: m.latencyP50Ms, droppedStaleFrames: m.droppedStaleFrames
        )
    }
}

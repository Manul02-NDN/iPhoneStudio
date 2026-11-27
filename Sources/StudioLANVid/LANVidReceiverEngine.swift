import Foundation
import CoreVideo
import StudioCore
import LanVidCore

// MARK: - Zero-Copy Receiver Configuration & Engine (`LANVidReceiverEngine`)

public struct LANVidReceiverConfiguration: Equatable, Sendable {
    public var bindIP: String
    public var bindPort: UInt16
    public var discoveryPort: UInt16
    public var enableDiscovery: Bool
    public var deviceName: String
    public var adaptiveWiFiJitter: Bool
    public var frameTimeoutMs: Double
    public var audioTargetMs: Double
    public var concealPreviousFrame: Bool
    public var autoAdaptiveQualityEnabled: Bool
    public var latencyConfig: PreviewLatencyConfig
    public var enableFramePacer: Bool

    public init(
        bindIP: String = "0.0.0.0", bindPort: UInt16 = 0, discoveryPort: UInt16 = LANVidDiscovery.defaultDiscoveryPort,
        enableDiscovery: Bool = false, deviceName: String = "iPhone Studio Mac", adaptiveWiFiJitter: Bool = true,
        frameTimeoutMs: Double = 25.0, audioTargetMs: Double = 12.0, concealPreviousFrame: Bool = true,
        autoAdaptiveQualityEnabled: Bool = false, latencyConfig: PreviewLatencyConfig = PreviewLatencyConfig(),
        enableFramePacer: Bool = true
    ) {
        self.bindIP = bindIP
        self.bindPort = bindPort
        self.discoveryPort = discoveryPort == 0 ? LANVidDiscovery.defaultDiscoveryPort : discoveryPort
        self.enableDiscovery = enableDiscovery
        self.deviceName = deviceName
        self.adaptiveWiFiJitter = adaptiveWiFiJitter
        self.frameTimeoutMs = max(5.0, frameTimeoutMs)
        self.audioTargetMs = max(2.0, audioTargetMs)
        self.concealPreviousFrame = concealPreviousFrame
        self.autoAdaptiveQualityEnabled = autoAdaptiveQualityEnabled
        self.latencyConfig = latencyConfig
        self.enableFramePacer = enableFramePacer
    }
}

private final class ReceiverCallbackContext: @unchecked Sendable {
    weak var owner: LANVidReceiverEngine?
    init(owner: LANVidReceiverEngine) { self.owner = owner }
}

public final class LANVidReceiverEngine: @unchecked Sendable {
    private let lifecycleLock = NSLock()
    private let lock = NSLock()
    private let poolLock = NSLock()
    private let monitorQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.rx.monitor", qos: .utility)

    public let jpegCoordinator: JPEGFallbackCoordinator
    public let adaptiveController: LANVidAdaptiveController
    public let framePacer: LANVidFramePacer

    private let initAutoAdaptiveQualityEnabled: Bool
    private var autoAdaptiveQualityEnabledValue: Bool
    private var latencyConfigValue: PreviewLatencyConfig
    private var enableFramePacerValue: Bool = true

    private var receiverHandle: OpaquePointer?
    private var retainedContextPtr: UnsafeMutableRawPointer?
    private var isRunningValue = false
    private var statsTimer: DispatchSourceTimer?
    private var bgraPool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    private var onVideoFrameValue: (@Sendable (CVPixelBuffer, UInt32, UInt32, Bool) -> Void)?
    public var onVideoFrame: (@Sendable (CVPixelBuffer, UInt32, UInt32, Bool) -> Void)? {
        get { lock.withLock { onVideoFrameValue } }
        set { lock.withLock { onVideoFrameValue = newValue } }
    }
    public var onAudioChunk: (@Sendable ([Float], Int, Int, UInt32) -> Void)?
    public var onStateChanged: (@Sendable (LANVidStreamState, Int32, String) -> Void)?

    public init(
        requestedPreset: PreviewPreset = .p1080Detailed,
        jpegCoordinator: JPEGFallbackCoordinator = JPEGFallbackCoordinator(),
        adaptiveController: LANVidAdaptiveController? = nil,
        autoAdaptiveQualityEnabled: Bool = false,
        latencyConfig: PreviewLatencyConfig = PreviewLatencyConfig()
    ) {
        self.jpegCoordinator = jpegCoordinator
        self.adaptiveController = adaptiveController ?? LANVidAdaptiveController(requestedPreset: requestedPreset)
        self.initAutoAdaptiveQualityEnabled = autoAdaptiveQualityEnabled
        self.autoAdaptiveQualityEnabledValue = autoAdaptiveQualityEnabled
        self.latencyConfigValue = latencyConfig
        self.framePacer = LANVidFramePacer(latencyConfig: latencyConfig, enabled: true)
    }

    deinit { stop() }

    public var isRunning: Bool { lock.withLock { isRunningValue } }

    public var autoAdaptiveQualityEnabled: Bool {
        get { lock.withLock { autoAdaptiveQualityEnabledValue } }
        set { lock.withLock { autoAdaptiveQualityEnabledValue = newValue } }
    }

    public private(set) var latencyConfig: PreviewLatencyConfig {
        get { lock.withLock { latencyConfigValue } }
        set { lock.withLock { latencyConfigValue = newValue } }
    }

    public var localPort: UInt16 {
        lock.withLock { (isRunningValue && receiverHandle != nil) ? lv_receiver_get_local_port(receiverHandle) : 0 }
    }

    public var effectiveLatencyMs: Double {
        lock.withLock { (isRunningValue && receiverHandle != nil) ? lv_receiver_get_effective_latency_ms(receiverHandle) : 0 }
    }

    public var effectiveBufferLatencyMs: Double {
        let (running, sdkLatency) = lock.withLock {
            let sdk = (isRunningValue && receiverHandle != nil) ? lv_receiver_get_effective_latency_ms(receiverHandle) : 0.0
            return (isRunningValue, sdk)
        }
        guard running else { return 0.0 }
        return max(sdkLatency, framePacer.effectiveLatencyMs)
    }

    public static func resolvedFrameTimeoutMs(for latencyConfig: PreviewLatencyConfig) -> Double {
        switch latencyConfig.mode {
        case .auto: return 450.0
        case .manual: return Double(max(80, min(250, latencyConfig.manualMilliseconds)))
        }
    }

    public func start(configuration: LANVidReceiverConfiguration = LANVidReceiverConfiguration()) throws {
        try LANVidRuntime.ensureInitialized()
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        stopLifecycleLocked()

        lock.withLock {
            self.autoAdaptiveQualityEnabledValue = initAutoAdaptiveQualityEnabled || configuration.autoAdaptiveQualityEnabled
            self.latencyConfigValue = configuration.latencyConfig
            self.enableFramePacerValue = configuration.enableFramePacer
        }

        framePacer.start(latencyConfig: configuration.latencyConfig, enabled: configuration.enableFramePacer) { [weak self] pb, fid, tsUs, isKey in
            self?.deliverVideoFrame(pb, frameID: fid, timestampUs: tsUs, isKeyframe: isKey)
        }

        let rawCtx = Unmanaged.passRetained(ReceiverCallbackContext(owner: self)).toOpaque()
        do {
            guard let handle = lv_receiver_create() else {
                throw LANVidError.handleAllocationFailed(component: "LvReceiverHandle")
            }
            lv_receiver_set_video_callback(handle, lanvidReceiverVideoCallbackC, rawCtx)
            lv_receiver_set_audio_callback(handle, lanvidReceiverAudioCallbackC, rawCtx)
            lv_receiver_set_state_callback(handle, lanvidReceiverStateCallbackC, rawCtx)

            var sdkCfg = LV_ReceiverConfig()
            lv_sdk_receiver_config_default(&sdkCfg)
            LANVidCInterop.writeFixedCString(configuration.bindIP, into: &sdkCfg.bind_ip)
            sdkCfg.bind_port = configuration.bindPort
            sdkCfg.discovery_port = configuration.discoveryPort
            sdkCfg.output_format = Int32(LV_PIXEL_FORMAT_BGRA8888.rawValue)
            sdkCfg.conceal_mode = Int32(configuration.concealPreviousFrame ? LV_CONCEALMENT_PREV_FRAME.rawValue : LV_CONCEALMENT_GRAY.rawValue)
            sdkCfg.frame_timeout_ms = Self.resolvedFrameTimeoutMs(for: configuration.latencyConfig)
            sdkCfg.audio_target_ms = configuration.audioTargetMs
            sdkCfg.enable_os_audio = 0
            sdkCfg.enable_discovery = configuration.enableDiscovery ? 1 : 0
            LANVidCInterop.writeFixedCString(configuration.deviceName, into: &sdkCfg.device_name)

            lock.withLock {
                self.isRunningValue = true
                self.receiverHandle = handle
                self.retainedContextPtr = rawCtx
            }

            let rc = lv_sdk_receiver_start(handle, &sdkCfg)
            guard rc >= 0 else {
                lock.withLock {
                    self.isRunningValue = false
                    self.receiverHandle = nil
                    self.retainedContextPtr = nil
                }
                lv_receiver_set_video_callback(handle, nil, nil)
                lv_receiver_set_audio_callback(handle, nil, nil)
                lv_receiver_set_state_callback(handle, nil, nil)
                lv_receiver_destroy(handle)
                throw LANVidError.startFailed(code: rc, message: LANVidError.sdkMessage(for: rc))
            }
            _ = lv_receiver_set_adaptive_jitter(handle, configuration.latencyConfig.mode == .auto ? 1 : 0)
            lock.withLock {
                if self.receiverHandle == handle {
                    startAdaptiveMonitorLocked()
                }
            }
        } catch {
            framePacer.stop()
            Unmanaged<ReceiverCallbackContext>.fromOpaque(rawCtx).release()
            throw error
        }
    }

    public func stop() {
        lifecycleLock.withLock {
            stopLifecycleLocked()
        }
    }

    private func stopLifecycleLocked() {
        var timerToCancel: DispatchSourceTimer?
        var handleToStop: OpaquePointer?
        var ctxToRelease: UnsafeMutableRawPointer?
        lock.withLock {
            isRunningValue = false
            timerToCancel = statsTimer
            statsTimer = nil
            handleToStop = receiverHandle
            receiverHandle = nil
            ctxToRelease = retainedContextPtr
            retainedContextPtr = nil
        }
        timerToCancel?.cancel()
        framePacer.stop()
        if let handle = handleToStop {
            lv_receiver_stop(handle)
            lv_receiver_set_video_callback(handle, nil, nil)
            lv_receiver_set_audio_callback(handle, nil, nil)
            lv_receiver_set_state_callback(handle, nil, nil)
            lv_receiver_destroy(handle)
        }
        poolLock.withLock { bgraPool = nil; poolWidth = 0; poolHeight = 0 }
        if let raw = ctxToRelease { Unmanaged<ReceiverCallbackContext>.fromOpaque(raw).release() }
    }

    public func setAdaptiveJitter(_ enabled: Bool) {
        lock.withLock { if isRunningValue, let h = receiverHandle { _ = lv_receiver_set_adaptive_jitter(h, enabled ? 1 : 0) } }
    }

    public func applyLatencyConfig(_ config: PreviewLatencyConfig) {
        lock.withLock {
            latencyConfigValue = config
            if isRunningValue, let handle = receiverHandle {
                _ = lv_receiver_set_adaptive_jitter(handle, config.mode == .auto ? 1 : 0)
            }
        }
        framePacer.updateLatencyConfig(config)
    }

    public func isManualLatencyInsufficient(targetFPS: Int) -> (insufficient: Bool, recommendedMs: Int) {
        let cfg = latencyConfig
        guard cfg.mode == .manual else { return (false, cfg.manualMilliseconds) }
        let metrics = currentMetrics()
        let target = Double(min(60, max(15, targetFPS)))
        let fpsTooLow = metrics.packetsTotal > 30 && metrics.fps > 1.0 && metrics.fps < target * 0.88
        let hasLateOrDrop = framePacer.lateArrivalFrames > 3 || framePacer.droppedOverrunFrames > 0 || metrics.packetLossPct > 1.5
        guard fpsTooLow || hasLateOrDrop else { return (false, cfg.manualMilliseconds) }
        let jitterBased = Int((framePacer.currentJitterMs * 3.0 + 30.0).rounded())
        let rec = min(PreviewLatencyConfig.maxManualMilliseconds, max(cfg.manualMilliseconds + 35, jitterBased))
        return (true, rec)
    }

    public func currentMetrics() -> LANVidStreamMetrics {
        let pacerLatency = framePacer.effectiveLatencyMs
        let dropped = framePacer.droppedOverrunFrames
        return lock.withLock {
            guard isRunningValue, let handle = receiverHandle else { return LANVidStreamMetrics(droppedStaleFrames: dropped) }
            var raw = LV_StreamStats()
            guard lv_receiver_get_stream_stats(handle, &raw) == LV_OK.rawValue else { return LANVidStreamMetrics(droppedStaleFrames: dropped) }
            let effLatency = max(lv_receiver_get_effective_latency_ms(handle), pacerLatency)
            return LANVidStreamMetrics(sdkStats: raw, effectiveJitterLatencyMs: effLatency, droppedStaleFrames: dropped)
        }
    }

    public func currentTelemetry(
        requestedPreset: PreviewPreset? = nil, effectivePreset: PreviewPreset? = nil,
        droppedStaleFrames: UInt64 = 0, at nowSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) -> PreviewTelemetry {
        let req = requestedPreset ?? adaptiveController.requestedPreset
        let eff = effectivePreset ?? adaptiveController.effectivePreset
        if jpegCoordinator.acceptedJPEGFrameCount > 0 && jpegCoordinator.activeMode(at: nowSeconds) == .jpegFallback {
            let dims = jpegCoordinator.lastDimensions()
            return PreviewTelemetry(
                transportMode: .jpegFallback, requestedPreset: req, effectivePreset: eff,
                actualWidth: dims.width, actualHeight: dims.height, actualFPS: jpegCoordinator.measuredJpegFPS(at: nowSeconds),
                networkBitrate: .measuredJpegBitsPerSecond(jpegCoordinator.measuredJpegBitrateBps(at: nowSeconds)),
                rttMilliseconds: 0, droppedStaleFrames: droppedStaleFrames
            )
        }
        let m = currentMetrics(), fb = eff.landscapeDimensions
        return PreviewTelemetry(
            transportMode: .lanvidPrivate, requestedPreset: req, effectivePreset: eff,
            actualWidth: m.width > 0 ? m.width : fb.width, actualHeight: m.height > 0 ? m.height : fb.height,
            actualFPS: m.fps, networkBitrate: m.bitrateMbps > 0 ? .measuredLANVidMbps(m.bitrateMbps) : .unavailableForLANVid,
            rttMilliseconds: m.latencyP50Ms, droppedStaleFrames: droppedStaleFrames + m.droppedStaleFrames
        )
    }

    private func startAdaptiveMonitorLocked() {
        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self, self.isRunning, self.autoAdaptiveQualityEnabled else { return }
            let m = self.currentMetrics()
            if m.packetsTotal > 0 { _ = self.adaptiveController.ingestMetrics(m) }
        }
        statsTimer = timer; timer.resume()
    }

    private func deliverVideoFrame(_ pixelBuffer: CVPixelBuffer, frameID: UInt32, timestampUs: UInt32, isKeyframe: Bool) {
        let cb: (@Sendable (CVPixelBuffer, UInt32, UInt32, Bool) -> Void)? = lock.withLock {
            guard isRunningValue else { return nil }
            return onVideoFrameValue
        }
        cb?(pixelBuffer, frameID, timestampUs, isKeyframe)
    }

    fileprivate func handleVideoCallback(_ frame: LV_VideoFrameView) {
        let w = Int(frame.width), h = Int(frame.height), srcStride = Int(frame.stride)
        guard w > 0, h > 0, srcStride >= w * 4, let srcBase = frame.data else { return }
        let pool: CVPixelBufferPool? = poolLock.withLock {
            if bgraPool == nil || poolWidth != w || poolHeight != h {
                bgraPool = LANVidPixelBufferHelpers.makePixelBufferPool(width: w, height: h, pixelFormat: kCVPixelFormatType_32BGRA, minimumBufferCount: 6)
                poolWidth = w; poolHeight = h
            }
            return bgraPool
        }
        guard let activePool = pool else { return }
        var pbOut: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, activePool, &pbOut) == kCVReturnSuccess,
              let pixelBuffer = pbOut,
              CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { return }
        if let dstRaw = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let dstBase = dstRaw.assumingMemoryBound(to: UInt8.self)
            let dstStride = CVPixelBufferGetBytesPerRow(pixelBuffer), rowBytes = w * 4
            if dstStride == srcStride && srcStride == rowBytes {
                memcpy(dstBase, srcBase, rowBytes * h)
            } else {
                for row in 0..<h { memcpy(dstBase.advanced(by: row * dstStride), srcBase.advanced(by: row * srcStride), rowBytes) }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        LANVidPixelBufferHelpers.applyRec709Attachments(to: pixelBuffer)
        let isKey = (frame.is_keyframe != 0)
        jpegCoordinator.recordCleanLANVidFrame(width: w, height: h, isKeyframe: isKey)

        let (pacerEnabled, activeLatency, directCallback) = lock.withLock {
            (enableFramePacerValue, latencyConfigValue, onVideoFrameValue)
        }
        if !pacerEnabled || (activeLatency.mode == .manual && activeLatency.manualMilliseconds <= 12) {
            directCallback?(pixelBuffer, frame.frame_id, frame.timestamp_us, isKey)
        } else {
            framePacer.enqueue(pixelBuffer: pixelBuffer, frameID: frame.frame_id, timestampUs: frame.timestamp_us, isKeyframe: isKey)
        }
    }

    fileprivate func handleAudioCallback(_ audio: LV_AudioChunkView) {
        let frames = Int(audio.num_frames), rate = Int(audio.sample_rate), ch = Int(audio.channels), total = frames * ch
        guard frames > 0, rate > 0, ch > 0, total > 0, let rawData = audio.data else { return }
        let floatSamples: [Float]
        if audio.audio_format == Int32(LV_AUDIO_FORMAT_F32.rawValue) {
            floatSamples = Array(UnsafeBufferPointer(start: rawData.assumingMemoryBound(to: Float.self), count: total))
        } else {
            let ptr = rawData.assumingMemoryBound(to: Int16.self), scale: Float = 1.0 / 32768.0
            floatSamples = (0..<total).map { Float(ptr[$0]) * scale }
        }
        onAudioChunk?(floatSamples, rate, ch, audio.timestamp_us)
    }

    fileprivate func handleStateCallback(_ newState: Int32, _ errorCode: Int32, _ msgPtr: UnsafePointer<CChar>?) {
        onStateChanged?(LANVidStreamState(sdkRawValue: newState), errorCode, msgPtr.map { String(cString: $0) } ?? "")
    }
}

private func lanvidReceiverVideoCallbackC(_ framePtr: UnsafePointer<LV_VideoFrameView>?, _ userData: UnsafeMutableRawPointer?) {
    guard let framePtr, let userData else { return }
    Unmanaged<ReceiverCallbackContext>.fromOpaque(userData).takeUnretainedValue().owner?.handleVideoCallback(framePtr.pointee)
}

private func lanvidReceiverAudioCallbackC(_ audioPtr: UnsafePointer<LV_AudioChunkView>?, _ userData: UnsafeMutableRawPointer?) {
    guard let audioPtr, let userData else { return }
    Unmanaged<ReceiverCallbackContext>.fromOpaque(userData).takeUnretainedValue().owner?.handleAudioCallback(audioPtr.pointee)
}

private func lanvidReceiverStateCallbackC(_ s: Int32, _ err: Int32, _ msg: UnsafePointer<CChar>?, _ userData: UnsafeMutableRawPointer?) {
    guard let userData else { return }
    Unmanaged<ReceiverCallbackContext>.fromOpaque(userData).takeUnretainedValue().owner?.handleStateCallback(s, err, msg)
}

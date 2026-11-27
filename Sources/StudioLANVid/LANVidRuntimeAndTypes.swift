import Foundation
import CoreVideo
import StudioCore
import LanVidCore

// MARK: - LANVid Errors & Codec / Lifecycle Enumerations

public enum LANVidError: Error, LocalizedError, Equatable, Sendable {
    case abiIncompatible(headerMajor: Int32, headerMinor: Int32, runtimeVersion: String)
    case initializationFailed(code: Int32, message: String)
    case handleAllocationFailed(component: String)
    case startFailed(code: Int32, message: String)
    case notRunning
    case unsupportedPixelFormat(OSType)
    case pixelBufferLockFailed(CVReturn)
    case pushFailed(code: Int32, message: String)
    case socketFailed(String)

    public static func sdkMessage(for code: Int32) -> String {
        guard let cStr = lv_error_string(code) else { return "LANVid error \(code)" }
        return String(cString: cStr)
    }

    public var errorDescription: String? {
        switch self {
        case .abiIncompatible(let maj, let min, let ver):
            return "LanVidCore ABI mismatch: compiled against \(maj).\(min), runtime reports \(ver)."
        case .initializationFailed(let code, let message):
            return "LanVidCore initialization failed (\(code)): \(message)"
        case .handleAllocationFailed(let component):
            return "Failed to allocate LanVidCore \(component) handle."
        case .startFailed(let code, let message):
            return "LanVidCore start failed (\(code)): \(message)"
        case .notRunning:
            return "LanVidCore stream engine is not currently running."
        case .unsupportedPixelFormat(let ostype):
            return "Unsupported CVPixelBuffer pixel format OSType \(ostype)."
        case .pixelBufferLockFailed(let status):
            return "CVPixelBufferLockBaseAddress failed with status \(status)."
        case .pushFailed(let code, let message):
            return "LanVidCore media push failed (\(code)): \(message)"
        case .socketFailed(let reason):
            return "UDP socket operation failed: \(reason)"
        }
    }
}

public enum LANVidCodecKind: Int32, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case dct = 0
    case h264 = 1
    case h265 = 2

    public init(videoCodecOption: VideoCodecOption) {
        switch videoCodecOption {
        case .h264, .h264Compatible: self = .h264
        case .hevc: self = .h265
        }
    }

    public init(sdkRawValue: Int32) {
        self = LANVidCodecKind(rawValue: sdkRawValue) ?? .dct
    }

    public var sdkCodecValue: Int32 { rawValue }

    public var displayName: String {
        switch self {
        case .dct: return "LANVid DCT"
        case .h264: return "H.264"
        case .h265: return "HEVC (H.265)"
        }
    }
}

public enum LANVidStreamState: Int32, Codable, Equatable, Hashable, Sendable {
    case stopped = 0
    case starting = 1
    case running = 2
    case connected = 3
    case error = 4

    public init(sdkRawValue: Int32) {
        self = LANVidStreamState(rawValue: sdkRawValue) ?? .stopped
    }
}

// MARK: - Unified Stream Telemetry Snapshot (`LANVidStreamMetrics`)

public struct LANVidStreamMetrics: Codable, Equatable, Sendable {
    public var state: LANVidStreamState
    public var width: Int
    public var height: Int
    public var activeQuality: Int
    public var fps: Double
    public var bitrateMbps: Double
    public var latencyP50Ms: Double
    public var latencyP99Ms: Double
    public var encodeMs: Double
    public var packetLossPct: Double
    public var framesTotal: UInt64
    public var framesConcealed: UInt64
    public var packetsTotal: UInt64
    public var fecRecovered: UInt64
    public var crcErrors: UInt64
    public var latePackets: UInt64
    public var audioPackets: UInt64
    public var audioKbps: Double
    public var audioBufferMs: Double
    public var activeCodec: LANVidCodecKind
    public var codecIsHardware: Bool
    public var targetBitrateKbps: UInt32
    public var codecBackend: String
    public var effectiveJitterLatencyMs: Double
    public var droppedStaleFrames: UInt64

    public init(
        state: LANVidStreamState = .stopped, width: Int = 0, height: Int = 0, activeQuality: Int = 0,
        fps: Double = 0, bitrateMbps: Double = 0, latencyP50Ms: Double = 0, latencyP99Ms: Double = 0,
        encodeMs: Double = 0, packetLossPct: Double = 0, framesTotal: UInt64 = 0, framesConcealed: UInt64 = 0,
        packetsTotal: UInt64 = 0, fecRecovered: UInt64 = 0, crcErrors: UInt64 = 0, latePackets: UInt64 = 0,
        audioPackets: UInt64 = 0, audioKbps: Double = 0, audioBufferMs: Double = 0,
        activeCodec: LANVidCodecKind = .h265, codecIsHardware: Bool = false, targetBitrateKbps: UInt32 = 0,
        codecBackend: String = "", effectiveJitterLatencyMs: Double = 0, droppedStaleFrames: UInt64 = 0
    ) {
        self.state = state; self.width = width; self.height = height; self.activeQuality = activeQuality
        self.fps = fps; self.bitrateMbps = bitrateMbps; self.latencyP50Ms = latencyP50Ms; self.latencyP99Ms = latencyP99Ms
        self.encodeMs = encodeMs; self.packetLossPct = packetLossPct
        self.framesTotal = framesTotal; self.framesConcealed = framesConcealed
        self.packetsTotal = packetsTotal; self.fecRecovered = fecRecovered
        self.crcErrors = crcErrors; self.latePackets = latePackets
        self.audioPackets = audioPackets; self.audioKbps = audioKbps; self.audioBufferMs = audioBufferMs
        self.activeCodec = activeCodec; self.codecIsHardware = codecIsHardware
        self.targetBitrateKbps = targetBitrateKbps; self.codecBackend = codecBackend
        self.effectiveJitterLatencyMs = effectiveJitterLatencyMs; self.droppedStaleFrames = droppedStaleFrames
    }

    public init(sdkStats: LV_StreamStats, effectiveJitterLatencyMs: Double = 0, droppedStaleFrames: UInt64 = 0) {
        self.state = LANVidStreamState(sdkRawValue: sdkStats.state)
        self.width = Int(sdkStats.width)
        self.height = Int(sdkStats.height)
        self.activeQuality = Int(sdkStats.active_quality)
        self.fps = sdkStats.fps
        self.bitrateMbps = sdkStats.bitrate_mbps
        self.latencyP50Ms = sdkStats.latency_p50_ms
        self.latencyP99Ms = sdkStats.latency_p99_ms
        self.encodeMs = sdkStats.encode_ms
        self.packetLossPct = sdkStats.packet_loss_pct
        self.framesTotal = sdkStats.frames_total
        self.framesConcealed = sdkStats.frames_concealed
        self.packetsTotal = sdkStats.packets_total
        self.fecRecovered = sdkStats.fec_recovered
        self.crcErrors = sdkStats.crc_errors
        self.latePackets = sdkStats.late_packets
        self.audioPackets = sdkStats.audio_packets
        self.audioKbps = sdkStats.audio_kbps
        self.audioBufferMs = sdkStats.audio_buffer_ms
        self.activeCodec = LANVidCodecKind(sdkRawValue: sdkStats.active_codec)
        self.codecIsHardware = sdkStats.codec_is_hardware != 0
        self.targetBitrateKbps = sdkStats.target_bitrate_kbps
        self.codecBackend = LANVidCInterop.readFixedCString(sdkStats.codec_backend)
        self.effectiveJitterLatencyMs = effectiveJitterLatencyMs
        self.droppedStaleFrames = droppedStaleFrames
    }
}

// MARK: - C Fixed-Size Tuple String & ITU-R BT.709 PixelBuffer Helpers

public enum LANVidCInterop {
    public static func writeFixedCString<T>(_ string: String, into tuple: inout T) {
        let capacity = MemoryLayout<T>.size
        guard capacity > 0 else { return }
        withUnsafeMutableBytes(of: &tuple) { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            memset(base, 0, capacity)
            let utf8Bytes = Array(string.utf8.prefix(capacity - 1))
            guard !utf8Bytes.isEmpty else { return }
            utf8Bytes.withUnsafeBufferPointer { src in
                if let srcBase = src.baseAddress { memcpy(base, srcBase, src.count) }
            }
        }
    }

    public static func readFixedCString<T>(_ tuple: T) -> String {
        var copy = tuple
        let capacity = MemoryLayout<T>.size
        return withUnsafeBytes(of: &copy) { rawBuf in
            let untilNul = rawBuf.prefix(capacity).prefix { $0 != 0 }
            return String(decoding: untilNul, as: UTF8.self)
        }
    }
}

public enum LANVidPixelBufferHelpers {
    public static func applyRec709Attachments(to pixelBuffer: CVPixelBuffer) {
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    public static func hasRec709Attachments(_ pixelBuffer: CVPixelBuffer) -> Bool {
        guard let p = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, nil) as? String,
              let t = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String,
              let m = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String else {
            return false
        }
        return p == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
            && t == (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
            && m == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    }

    public static func makePixelBufferPool(
        width: Int,
        height: Int,
        pixelFormat: OSType = kCVPixelFormatType_32BGRA,
        minimumBufferCount: Int = 4
    ) -> CVPixelBufferPool? {
        guard width > 0, height > 0 else { return nil }
        let poolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: max(2, minimumBufferCount)]
        let bufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &pool) == kCVReturnSuccess else {
            return nil
        }
        return pool
    }
}

// MARK: - Core Runtime Lifecycle & SIMD / Codec Introspection (`LANVidRuntime`)

public enum LANVidRuntime {
    private static let lock = NSLock()
    private static var initialized = false

    public static func ensureInitialized() throws {
        try lock.withLock {
            if initialized { return }
            if lv_check_abi_compatibility(Int32(LV_SDK_VERSION_MAJOR), Int32(LV_SDK_VERSION_MINOR)) == 0 {
                throw LANVidError.abiIncompatible(
                    headerMajor: Int32(LV_SDK_VERSION_MAJOR),
                    headerMinor: Int32(LV_SDK_VERSION_MINOR),
                    runtimeVersion: versionString
                )
            }
            let rc = lv_init()
            if rc < 0 {
                throw LANVidError.initializationFailed(code: rc, message: LANVidError.sdkMessage(for: rc))
            }
            initialized = true
        }
    }

    public static var versionString: String {
        guard let ptr = lv_get_version_string() else { return "" }
        return String(cString: ptr)
    }

    public static var versionNumber: UInt32 { lv_get_version_number() }

    public static var isABICompatible: Bool {
        lv_check_abi_compatibility(Int32(LV_SDK_VERSION_MAJOR), Int32(LV_SDK_VERSION_MINOR)) != 0
    }

    public static var simdInfo: String {
        try? ensureInitialized()
        guard let ptr = lv_get_cpu_simd_info() else { return "" }
        return String(cString: ptr)
    }

    public static func setSIMDEnabled(_ enabled: Bool) {
        try? ensureInitialized()
        lv_set_simd_enabled(enabled ? 1 : 0)
    }

    public static var supportedCodecsJSON: String {
        try? ensureInitialized()
        guard let raw = lv_get_supported_codecs() else { return "[]" }
        defer { lv_free_string(raw) }
        return String(cString: raw)
    }

    public static var enumeratedDevicesJSON: String {
        try? ensureInitialized()
        guard let raw = lv_enumerate_devices() else { return "{}" }
        defer { lv_free_string(raw) }
        return String(cString: raw)
    }
}

// MARK: - UDP LAN Peer Auto-Discovery (`LANVidDiscovery`)

public enum LANVidDiscovery {
    public static let defaultDiscoveryPort: UInt16 = 5099
    private static let scanQueue = DispatchQueue(
        label: "com.pashamac.iphonestudio.lanvid.discovery",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static func scanSync(
        timeoutMs: Int = 350,
        discoveryPort: UInt16 = defaultDiscoveryPort,
        maxPeers: Int = 32
    ) -> [DiscoveredLANVidReceiverInfo] {
        try? LANVidRuntime.ensureInitialized()
        let clampedMax = max(1, min(128, maxPeers))
        let clampedTimeout = Int32(max(25, timeoutMs))
        var rawPeers = [LV_DiscoveredPeer](repeating: LV_DiscoveredPeer(), count: clampedMax)
        let foundCount = rawPeers.withUnsafeMutableBufferPointer { buf -> Int32 in
            lv_discovery_scan_peers(clampedTimeout, discoveryPort, buf.baseAddress, Int32(clampedMax))
        }
        guard foundCount > 0 else { return [] }
        let validCount = min(Int(foundCount), clampedMax)
        return (0..<validCount).compactMap { idx in
            let p = rawPeers[idx]
            let ip = LANVidCInterop.readFixedCString(p.ip)
            guard !ip.isEmpty else { return nil }
            return DiscoveredLANVidReceiverInfo(
                ip: ip,
                port: p.port,
                rttMs: p.rtt_ms,
                name: LANVidCInterop.readFixedCString(p.name),
                os: LANVidCInterop.readFixedCString(p.os),
                simd: LANVidCInterop.readFixedCString(p.simd)
            )
        }
    }

    public static func scanOnce(
        timeoutMs: Int = 350,
        discoveryPort: UInt16 = defaultDiscoveryPort,
        maxPeers: Int = 32
    ) async -> [DiscoveredLANVidReceiverInfo] {
        await withCheckedContinuation { continuation in
            scanQueue.async {
                continuation.resume(returning: scanSync(timeoutMs: timeoutMs, discoveryPort: discoveryPort, maxPeers: maxPeers))
            }
        }
    }
}

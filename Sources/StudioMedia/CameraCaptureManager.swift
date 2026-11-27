import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import VideoToolbox
import StudioCore
import StudioLANVid

// MARK: - Camera Format Capability Extraction (`CameraCapabilityBuilder`)

public struct CameraFormatSummary: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var minFPS: Double
    public var maxFPS: Double
    public var supportsSRGB: Bool

    public init(
        width: Int,
        height: Int,
        minFPS: Double,
        maxFPS: Double,
        supportsSRGB: Bool = true
    ) {
        self.width = width
        self.height = height
        self.minFPS = minFPS
        self.maxFPS = maxFPS
        self.supportsSRGB = supportsSRGB
    }
}

public enum CameraCapabilityBuilder {
    public static let iosCandidateFPSTiers: [Int] = [30, 60, 120]
    public static let macCandidateFPSTiers: [Int] = [15, 24, 25, 30, 50, 60, 120]

    /// Builds `LensCapabilities` from queried `AVCaptureDevice.Format` summaries.
    /// Note: `1440p / 2K` (`2560×1440`) is supported natively if a `>= 2560×1440` format exists,
    /// OR hardware-scaled from `3840×2160` (`4K`) at any FPS supported by the 4K format!
    public static func buildLensCapabilities(
        lens: PhysicalLens,
        formats: [CameraFormatSummary],
        isMacCamera: Bool,
        supportedCodecs: [VideoCodecOption]? = nil
    ) -> LensCapabilities {
        let candidateTiers = isMacCamera ? macCandidateFPSTiers : iosCandidateFPSTiers
        let codecs = supportedCodecs ?? Self.queryHardwareSupportedCodecs()

        var fpsByRes: [CaptureResolution: [Int]] = [:]

        for res in CaptureResolution.allCases {
            let matchingFormats = formats.filter { fmt in
                let longSide = max(fmt.width, fmt.height)
                let shortSide = min(fmt.width, fmt.height)
                switch res {
                case .r480p:
                    // Native 640x480 / 854x480 or hardware downscale from >= 720p
                    return shortSide >= 480 && longSide >= 640
                case .r720p:
                    return longSide == 1280 && shortSide == 720
                        || (isMacCamera == false && longSide >= 1280 && shortSide >= 720 && longSide <= 1920)
                case .r1080p:
                    return longSide == 1920 && shortSide == 1080
                case .r1440p:
                    // Native 2560x1440 OR hardware-scaled from >= 3840x2160 (4K)
                    return (longSide == 2560 && shortSide == 1440)
                        || (longSide >= 3840 && shortSide >= 2160)
                case .r2160p:
                    return longSide >= 3840 && shortSide >= 2160
                }
            }

            guard !matchingFormats.isEmpty else { continue }

            var validFPS = Set<Int>()
            for fmt in matchingFormats {
                for fps in candidateTiers {
                    let f = Double(fps)
                    if f + 0.05 >= fmt.minFPS && f - 0.05 <= fmt.maxFPS {
                        validFPS.insert(fps)
                    }
                }
                if isMacCamera {
                    let roundedMax = Int(fmt.maxFPS.rounded())
                    if roundedMax >= 10 && roundedMax <= 120 {
                        validFPS.insert(roundedMax)
                    }
                }
            }

            if !validFPS.isEmpty {
                fpsByRes[res] = validFPS.sorted()
            }
        }

        return LensCapabilities(
            lens: lens,
            supportedFPSByResolution: fpsByRes,
            supportedCodecs: codecs
        )
    }

    public static func summarizeDeviceFormats(_ device: AVCaptureDevice) -> [CameraFormatSummary] {
        var out: [CameraFormatSummary] = []
        for format in device.formats {
            let desc = format.formatDescription
            guard CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Video else { continue }
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            let supportsSRGB = format.supportedColorSpaces.contains(.sRGB)
            for range in format.videoSupportedFrameRateRanges {
                out.append(
                    CameraFormatSummary(
                        width: Int(dims.width),
                        height: Int(dims.height),
                        minFPS: range.minFrameRate,
                        maxFPS: range.maxFrameRate,
                        supportsSRGB: supportsSRGB
                    )
                )
            }
        }
        return out
    }

    public static func queryHardwareSupportedCodecs() -> [VideoCodecOption] {
        var result: [VideoCodecOption] = [.h264, .h264Compatible]
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            result.append(.hevc)
        } else {
            // Software/VT HEVC fallback check
            var testSession: VTCompressionSession?
            let status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: 640,
                height: 360,
                codecType: kCMVideoCodecType_HEVC,
                encoderSpecification: nil,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &testSession
            )
            if status == noErr, let s = testSession {
                VTCompressionSessionInvalidate(s)
                result.append(.hevc)
            }
        }
        return result
    }
}

// MARK: - Independent Full-Quality Original Local Video Recorder (`LocalTakeVideoRecorder`)

public struct LocalRecordedVideoSummary: Equatable, Sendable {
    public var outputURL: URL
    public var width: Int
    public var height: Int
    public var fps: Double
    public var codec: VideoCodecOption
    public var frameCount: Int
    public var durationSeconds: Double
    public var measuredVideoAverageBitrateMbps: Double

    public init(
        outputURL: URL,
        width: Int,
        height: Int,
        fps: Double,
        codec: VideoCodecOption,
        frameCount: Int,
        durationSeconds: Double,
        measuredVideoAverageBitrateMbps: Double
    ) {
        self.outputURL = outputURL
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.frameCount = frameCount
        self.durationSeconds = durationSeconds
        self.measuredVideoAverageBitrateMbps = measuredVideoAverageBitrateMbps
    }
}

public final class LocalTakeVideoRecorder: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case recording
        case paused
        case finishing
    }

    private let lock = NSLock()
    private let scaler = PixelBufferScaler()

    private var stateValue: State = .idle
    private var outputURLValue: URL?
    private var activeParameters: CaptureParameters = CaptureParameters()

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?

    private var sessionOriginAdjustedPTS: CMTime?
    private var lastAppendedAdjustedPTS: CMTime?
    private var pauseBeganSourcePTS: CMTime?
    private var pendingResumeCompensation: Bool = false
    private var accumulatedPausedOffset: CMTime = .zero
    private var writtenFrameCount: Int = 0

    public init() {}

    public var state: State {
        lock.withLock { stateValue }
    }

    public var outputURL: URL? {
        lock.withLock { outputURLValue }
    }

    public var elapsedRecordingSeconds: Double {
        lock.withLock {
            guard let origin = sessionOriginAdjustedPTS,
                  let latest = lastAppendedAdjustedPTS else {
                return 0.0
            }
            let frameDur = 1.0 / Double(max(1, activeParameters.fps))
            return max(0.0, CMTimeGetSeconds(CMTimeSubtract(latest, origin)) + frameDur)
        }
    }

    /// Starts an independent full-quality SDR Rec.709 `.mov` recording.
    public func startRecording(
        to fileURL: URL,
        parameters: CaptureParameters
    ) throws {
        try lock.withLock {
            guard stateValue == .idle else {
                throw StudioMediaError.recorderInvalidState("Recorder is already active (\(stateValue)).")
            }

            try? FileManager.default.removeItem(at: fileURL)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let dims = parameters.outputDimensions
            let width = max(2, dims.width & ~1)
            let height = max(2, dims.height & ~1)

            let writer: AVAssetWriter
            do {
                writer = try AVAssetWriter(outputURL: fileURL, fileType: .mov)
            } catch {
                throw StudioMediaError.assetWriterInitializationFailed(error.localizedDescription)
            }

            let videoSettings = Self.makeVideoOutputSettings(
                width: width,
                height: height,
                fps: parameters.fps,
                codec: parameters.codec,
                targetBitrateMbps: parameters.targetBitrateMbps
            )

            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true

            let sourceBufferAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vInput,
                sourcePixelBufferAttributes: sourceBufferAttrs
            )

            guard writer.canAdd(vInput) else {
                throw StudioMediaError.assetWriterInitializationFailed("Cannot add video input for \(parameters.codec).")
            }
            writer.add(vInput)

            guard writer.startWriting() else {
                let msg = writer.error?.localizedDescription ?? "Unknown startWriting error"
                throw StudioMediaError.assetWriterInitializationFailed(msg)
            }

            self.assetWriter = writer
            self.videoInput = vInput
            self.pixelBufferAdaptor = adaptor
            self.outputURLValue = fileURL
            self.activeParameters = parameters
            self.sessionOriginAdjustedPTS = nil
            self.lastAppendedAdjustedPTS = nil
            self.pauseBeganSourcePTS = nil
            self.pendingResumeCompensation = false
            self.accumulatedPausedOffset = .zero
            self.writtenFrameCount = 0
            self.stateValue = .recording
        }
    }

    public func pauseRecording() throws {
        try lock.withLock {
            guard stateValue == .recording else {
                throw StudioMediaError.recorderInvalidState("Cannot pause when state is \(stateValue).")
            }
            stateValue = .paused
            pauseBeganSourcePTS = nil
            pendingResumeCompensation = false
        }
    }

    public func resumeRecording() throws {
        try lock.withLock {
            guard stateValue == .paused else {
                throw StudioMediaError.recorderInvalidState("Cannot resume when state is \(stateValue).")
            }
            stateValue = .recording
            pendingResumeCompensation = true
        }
    }

    /// Appends a captured `CVPixelBuffer`, automatically compensating PTS across any number of Pause/Resume intervals.
    /// Returns the pause-compensated take timestamp in seconds (`>= 0`) if the frame was written, or `nil` if paused/dropped.
    @discardableResult
    public func appendFrame(
        _ pixelBuffer: CVPixelBuffer,
        presentationTime sourcePTS: CMTime,
        softwareCenterZoom: Double = 1.0
    ) throws -> Double? {
        guard sourcePTS.isNumeric else { return nil }

        let (currentState, params) = lock.withLock { (stateValue, activeParameters) }
        switch currentState {
        case .idle, .finishing:
            return nil
        case .paused:
            lock.withLock {
                if pauseBeganSourcePTS == nil {
                    pauseBeganSourcePTS = sourcePTS
                }
            }
            return nil
        case .recording:
            break
        }

        let dims = params.outputDimensions
        let targetW = max(2, dims.width & ~1)
        let targetH = max(2, dims.height & ~1)
        let formattedBuffer = try scaler.renderTransformedBuffer(
            sourceBuffer: pixelBuffer,
            crop: .fullFrame,
            additionalCenterZoom: softwareCenterZoom,
            outputWidth: targetW,
            outputHeight: targetH,
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            useLanczosHighQuality: false
        )

        // Wait up to 250 ms if the hardware VideoToolbox encoder queue is momentarily full during burst/4K load
        if let vIn = lock.withLock({ videoInput }) {
            var spins = 0
            while !vIn.isReadyForMoreMediaData && spins < 500 {
                Thread.sleep(forTimeInterval: 0.0005)
                spins += 1
            }
        }

        return lock.withLock {
            guard stateValue == .recording,
                  let writer = assetWriter,
                  let vInput = videoInput,
                  let adaptor = pixelBufferAdaptor else {
                return nil
            }

            if pendingResumeCompensation {
                if let pauseStart = pauseBeganSourcePTS {
                    let pausedSpan = CMTimeSubtract(sourcePTS, pauseStart)
                    if pausedSpan.seconds > 0 {
                        accumulatedPausedOffset = CMTimeAdd(accumulatedPausedOffset, pausedSpan)
                    }
                } else if let prevAdjusted = lastAppendedAdjustedPTS {
                    // Pause occurred and resumed before any frame arrived while paused:
                    // bridge seamlessly to prevAdjusted + 1 frame duration!
                    let candidateAdjusted = CMTimeSubtract(sourcePTS, accumulatedPausedOffset)
                    let oneFrame = CMTime(value: 1, timescale: CMTimeScale(max(1, params.fps)))
                    let expectedNext = CMTimeAdd(prevAdjusted, oneFrame)
                    let excessGap = CMTimeSubtract(candidateAdjusted, expectedNext)
                    if excessGap.seconds > (oneFrame.seconds * 1.5) {
                        accumulatedPausedOffset = CMTimeAdd(accumulatedPausedOffset, excessGap)
                    }
                }
                pauseBeganSourcePTS = nil
                pendingResumeCompensation = false
            }

            var adjustedPTS = CMTimeSubtract(sourcePTS, accumulatedPausedOffset)
            if let prev = lastAppendedAdjustedPTS, CMTimeCompare(adjustedPTS, prev) <= 0 {
                let minStep = CMTime(value: 1, timescale: CMTimeScale(max(600, params.fps * 10)))
                adjustedPTS = CMTimeAdd(prev, minStep)
            }

            if sessionOriginAdjustedPTS == nil {
                writer.startSession(atSourceTime: adjustedPTS)
                sessionOriginAdjustedPTS = adjustedPTS
            }

            guard vInput.isReadyForMoreMediaData else {
                return nil
            }

            if adaptor.append(formattedBuffer, withPresentationTime: adjustedPTS) {
                lastAppendedAdjustedPTS = adjustedPTS
                writtenFrameCount += 1
                let origin = sessionOriginAdjustedPTS ?? adjustedPTS
                return max(0.0, CMTimeGetSeconds(CMTimeSubtract(adjustedPTS, origin)))
            }
            return nil
        }
    }

    /// Finalizes the `.mov` file and returns measured video parameters including actual video track average bitrate.
    public func stopRecording() async throws -> LocalRecordedVideoSummary {
        let (writer, vInput, fileURL, params, count, durationEstimate, sessionEndPTS) = try lock.withLock { () -> (AVAssetWriter, AVAssetWriterInput, URL, CaptureParameters, Int, Double, CMTime?) in
            guard stateValue == .recording || stateValue == .paused else {
                throw StudioMediaError.recorderInvalidState("Cannot stop when state is \(stateValue).")
            }
            guard let writer = assetWriter, let vInput = videoInput, let url = outputURLValue else {
                throw StudioMediaError.recorderInvalidState("Missing active AVAssetWriter.")
            }
            stateValue = .finishing
            let dur: Double
            let endPTS: CMTime?
            if let origin = sessionOriginAdjustedPTS, let last = lastAppendedAdjustedPTS {
                let oneFrame = CMTime(value: 1, timescale: CMTimeScale(max(1, activeParameters.fps)))
                endPTS = CMTimeAdd(last, oneFrame)
                dur = max(0.001, CMTimeGetSeconds(CMTimeSubtract(last, origin)) + oneFrame.seconds)
            } else {
                dur = 0.0
                endPTS = nil
            }
            return (writer, vInput, url, activeParameters, writtenFrameCount, dur, endPTS)
        }

        vInput.markAsFinished()
        if let sessionEndPTS, sessionEndPTS.isNumeric {
            writer.endSession(atSourceTime: sessionEndPTS)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }

        let writerStatus = writer.status
        let writerError = writer.error

        lock.withLock {
            self.assetWriter = nil
            self.videoInput = nil
            self.pixelBufferAdaptor = nil
            self.stateValue = .idle
        }

        if writerStatus == .failed {
            throw StudioMediaError.assetWriterInitializationFailed(writerError?.localizedDescription ?? "Writer failed.")
        }

        let measured = (try? await TakeAssembler.measureVideoTrackMetrics(at: fileURL))
        let dims = params.outputDimensions
        let finalDuration = measured?.durationSeconds ?? durationEstimate
        let finalMbps = measured?.averageBitrateMbps ?? 0.0

        return LocalRecordedVideoSummary(
            outputURL: fileURL,
            width: measured?.width ?? (dims.width & ~1),
            height: measured?.height ?? (dims.height & ~1),
            fps: Double(params.fps),
            codec: params.codec,
            frameCount: count,
            durationSeconds: finalDuration,
            measuredVideoAverageBitrateMbps: finalMbps
        )
    }

    /// Immediately aborts recording and deletes all temporary recording artifacts on disk.
    public func cancelRecording() {
        let (writer, urlToDelete) = lock.withLock { () -> (AVAssetWriter?, URL?) in
            let w = assetWriter
            let u = outputURLValue
            assetWriter = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            outputURLValue = nil
            sessionOriginAdjustedPTS = nil
            lastAppendedAdjustedPTS = nil
            pauseBeganSourcePTS = nil
            accumulatedPausedOffset = .zero
            writtenFrameCount = 0
            stateValue = .idle
            return (w, u)
        }

        writer?.cancelWriting()
        if let url = urlToDelete {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public static func makeVideoOutputSettings(
        width: Int,
        height: Int,
        fps: Int,
        codec: VideoCodecOption,
        targetBitrateMbps: Int
    ) -> [String: Any] {
        let safeFPS = max(15, min(120, fps))
        let safeBitrateBps = max(500_000, targetBitrateMbps * 1_000_000)

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: safeBitrateBps,
            AVVideoExpectedSourceFrameRateKey: safeFPS,
            AVVideoMaxKeyFrameIntervalKey: safeFPS
        ]

        let avCodec: AVVideoCodecType
        switch codec {
        case .h264:
            avCodec = .h264
            compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compressionProps[AVVideoAllowFrameReorderingKey] = true

        case .h264Compatible:
            avCodec = .h264
            // Baseline for <= 720p, Main without B-frames for >= 1080p guarantees universal playback compatibility
            let maxSide = max(width, height)
            if maxSide <= 1280 {
                compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264BaselineAutoLevel
            } else {
                compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264MainAutoLevel
            }
            compressionProps[AVVideoAllowFrameReorderingKey] = false

        case .hevc:
            avCodec = .hevc
            compressionProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }

        return [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: max(2, width & ~1),
            AVVideoHeightKey: max(2, height & ~1),
            AVVideoColorPropertiesKey: SDRRec709Pipeline.avVideoColorProperties,
            AVVideoCompressionPropertiesKey: compressionProps
        ]
    }
}

// MARK: - Cross-Platform Hardware Camera Capture & SDR Pipeline (`CameraCaptureManager`)

public final class CameraCaptureManager: NSObject, @unchecked Sendable {
    public let captureSession = AVCaptureSession()
    public let localRecorder = LocalTakeVideoRecorder()
    public let previewEncoder: LANVidPreviewVideoEncoder
    public let jpegCodec = JPEGPreviewCodec()

    private let sessionQueue = DispatchQueue(label: "com.pashamac.iphonestudio.capture.session", qos: .userInitiated)
    private let videoOutputQueue = DispatchQueue(label: "com.pashamac.iphonestudio.capture.videoout", qos: .userInteractive)
    private let lock = NSLock()
    private let scaler = PixelBufferScaler()

    private var currentVideoInput: AVCaptureDeviceInput?
    private let videoDataOutput = AVCaptureVideoDataOutput()

    private var discoveredDevicesByLensID: [String: AVCaptureDevice] = [:]
    private var discoveredMacDevicesBySourceID: [String: AVCaptureDevice] = [:]
    private var activeCapabilityMatrixValue: CameraCapabilityMatrix
    private var activeParametersValue: CaptureParameters
    private var lastJPEGFallbackEmitSeconds: Double = -100.0
    private var emitWarmupJPEGsEnabled: Bool = false
    private var shouldKeepRunningSession: Bool = false
    private var pendingHardwareZoomFactor: Double?
    private var isDrainingHardwareZoom: Bool = false
    private var cameraFrameTimestamps: [Double] = []
    private var sessionObserverTokens: [NSObjectProtocol] = []
    #if os(iOS)
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private weak var rotatedObservedDevice: AVCaptureDevice?
    #endif

    public var onLocalPreviewFrame: (@Sendable (SendablePixelBufferBox, CMTime) -> Void)?
    public var onJPEGFallbackPacketGenerated: (@Sendable (JPEGFallbackFramePacket) -> Void)?
    public var onActiveRecordingFrameTimestamp: (@Sendable (Double) -> Void)?
    private var onAutoRotatedOrientationChangedValue: (@Sendable (CaptureOrientation) -> Void)?
    public var onAutoRotatedOrientationChanged: (@Sendable (CaptureOrientation) -> Void)? {
        get { lock.withLock { onAutoRotatedOrientationChangedValue } }
        set { lock.withLock { onAutoRotatedOrientationChangedValue = newValue } }
    }

    public init(
        initialPreset: PreviewPreset = .p1080Detailed,
        pairedSender: LANVidSenderEngine? = nil,
        publicBroadcaster: LANVidPublicBroadcaster? = nil
    ) {
        self.previewEncoder = LANVidPreviewVideoEncoder(
            codec: .hevc,
            requestedPreset: initialPreset,
            orientation: .landscape,
            pairedSender: pairedSender,
            publicBroadcaster: publicBroadcaster
        )
        #if os(macOS)
        let defaultMatrix = CameraCapabilityMatrix.defaultMacFaceTimeMatrix()
        #else
        let defaultMatrix = CameraCapabilityMatrix.defaultIPhoneProMatrix()
        #endif
        self.activeCapabilityMatrixValue = defaultMatrix
        self.activeParametersValue = defaultMatrix.validatedParameters(CaptureParameters())
        super.init()
        #if os(iOS)
        let center = NotificationCenter.default
        let endedToken = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] _ in
            self?.resumeInterruptedSessionIfNeeded()
        }
        let errorToken = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] _ in
            self?.resumeInterruptedSessionIfNeeded()
        }
        sessionObserverTokens = [endedToken, errorToken]
        #endif
        refreshAvailableCameras()
    }

    deinit {
        for token in sessionObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        #if os(iOS)
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotationCoordinator = nil
        rotatedObservedDevice = nil
        #endif
    }

    public var capabilityMatrix: CameraCapabilityMatrix {
        lock.withLock { activeCapabilityMatrixValue }
    }

    public var captureParameters: CaptureParameters {
        lock.withLock { activeParametersValue }
    }

    // MARK: - Device & Physical Lens Discovery (iOS Physical Lenses + macOS FaceTime & UVC Cameras)

    @discardableResult
    public func refreshAvailableCameras(preferredSourceID: String? = nil) -> [VideoSourceDescriptor] {
        #if os(iOS)
        return discoverIOSPhysicalLenses()
        #elseif os(macOS)
        return discoverMacCameras(preferredSourceID: preferredSourceID)
        #else
        return []
        #endif
    }

    #if os(iOS)
    private func discoverIOSPhysicalLenses() -> [VideoSourceDescriptor] {
        let deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera,
            .builtInUltraWideCamera,
            .builtInTelephotoCamera,
            .external
        ]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: .unspecified
        )

        var deviceMap: [String: AVCaptureDevice] = [:]
        var entries: [LensCapabilities] = []
        var teleIndex = 0
        var customIndex = 0
        var addedMultiOptical = false

        for device in discovery.devices {
            let lens: PhysicalLens
            switch (device.position, device.deviceType) {
            case (.back, .builtInTripleCamera), (.back, .builtInDualWideCamera), (.back, .builtInDualCamera):
                guard !addedMultiOptical else { continue }
                addedMultiOptical = true
                let switchFactors = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
                let hasUltraWide = (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera)
                let baseMultiplier = hasUltraWide ? (switchFactors.first ?? 2.0) : 1.0
                let minDisplay = max(0.5, Double(device.minAvailableVideoZoomFactor) / baseMultiplier)
                let maxOpticalDisplay = max(minDisplay, (switchFactors.last ?? baseMultiplier) / baseMultiplier)
                let maxLabel = maxOpticalDisplay >= 1.5 ? "\(Int(maxOpticalDisplay.rounded()))×" : "1×"
                let label = hasUltraWide ? "0.5–\(maxLabel) Opt" : "1–\(maxLabel) Opt"
                lens = PhysicalLens(
                    id: "back.optical.multi",
                    kind: .other(zoomLabel: label),
                    minZoomFactor: minDisplay,
                    maxZoomFactor: maxOpticalDisplay,
                    hardwareZoomMultiplier: baseMultiplier
                )

            case (.back, .builtInUltraWideCamera):
                lens = PhysicalLens(id: "back.ultrawide.0_5x", kind: .ultraWide0_5x, minZoomFactor: 1.0, maxZoomFactor: 1.0)

            case (.back, .builtInWideAngleCamera):
                lens = PhysicalLens(id: "back.wide.1x", kind: .wide1x, minZoomFactor: 1.0, maxZoomFactor: 1.0)

            case (.back, .builtInTelephotoCamera):
                teleIndex += 1
                let lowerName = device.localizedName.lowercased()
                if lowerName.contains("5x") || lowerName.contains("tetraprism") {
                    lens = PhysicalLens(id: "back.tele.5x", kind: .telephoto5x, minZoomFactor: 1.0, maxZoomFactor: 1.0)
                } else if lowerName.contains("2x") {
                    lens = PhysicalLens(id: "back.tele.2x", kind: .telephoto2x, minZoomFactor: 1.0, maxZoomFactor: 1.0)
                } else if teleIndex == 1 {
                    lens = PhysicalLens(id: "back.tele.3x", kind: .telephoto3x, minZoomFactor: 1.0, maxZoomFactor: 1.0)
                } else {
                    lens = PhysicalLens(id: "back.tele.\(teleIndex + 2)x", kind: .other(zoomLabel: "\(teleIndex + 2)×"), minZoomFactor: 1.0, maxZoomFactor: 1.0)
                }

            case (.front, _):
                lens = PhysicalLens(id: "front.1x", kind: .front, minZoomFactor: 1.0, maxZoomFactor: 1.0)

            default:
                customIndex += 1
                lens = PhysicalLens(
                    id: "ios.external.\(customIndex)",
                    kind: .other(zoomLabel: device.localizedName),
                    minZoomFactor: 1.0,
                    maxZoomFactor: 1.0
                )
            }

            let formats = CameraCapabilityBuilder.summarizeDeviceFormats(device)
            let caps = CameraCapabilityBuilder.buildLensCapabilities(
                lens: lens,
                formats: formats,
                isMacCamera: false
            )
            if !caps.availableResolutions.isEmpty {
                deviceMap[lens.id] = device
                entries.append(caps)
            }
        }

        let matrix: CameraCapabilityMatrix
        if entries.isEmpty {
            // iOS Simulator fallback: full iPhone Pro lens capability matrix
            matrix = CameraCapabilityMatrix.defaultIPhoneProMatrix(sourceID: "iphone.local")
        } else {
            matrix = CameraCapabilityMatrix(sourceID: "iphone.local", isMacCamera: false, lensEntries: entries)
        }

        lock.withLock {
            discoveredDevicesByLensID = deviceMap
            activeCapabilityMatrixValue = matrix
            activeParametersValue = matrix.validatedParameters(activeParametersValue)
        }

        return [
            VideoSourceDescriptor(
                id: "iphone.local",
                kind: .remoteIPhone,
                displayName: "iPhone Camera",
                isConnected: true,
                isPairedTrusted: true
            )
        ]
    }
    #endif

    #if os(macOS)
    private func discoverMacCameras(preferredSourceID: String?) -> [VideoSourceDescriptor] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video,
            position: .unspecified
        )

        var sources: [VideoSourceDescriptor] = []
        var macDeviceMap: [String: AVCaptureDevice] = [:]
        var matricesBySourceID: [String: CameraCapabilityMatrix] = [:]

        for device in discovery.devices {
            let lowerType = device.deviceType.rawValue.lowercased()
            let lowerModel = device.modelID.lowercased()
            let lowerName = device.localizedName.lowercased()
            if lowerType.contains("continuity")
                || lowerModel.contains("continuity")
                || lowerModel.contains("iphone")
                || lowerName.contains("continuity")
                || (device.deviceType != .builtInWideAngleCamera && lowerName.contains("iphone")) {
                continue
            }

            let sourceID = device.uniqueID
            let isBuiltInFaceTime = (device.deviceType == .builtInWideAngleCamera) || lowerName.contains("facetime")
            let kind: VideoSourceKind = isBuiltInFaceTime ? .macBuiltInFaceTime : .macExternalCamera

            let lens = PhysicalLens(
                id: "mac.\(sourceID)",
                kind: .macCamera,
                minZoomFactor: 1.0,
                maxZoomFactor: 4.0
            )
            let formats = CameraCapabilityBuilder.summarizeDeviceFormats(device)
            let caps = CameraCapabilityBuilder.buildLensCapabilities(
                lens: lens,
                formats: formats,
                isMacCamera: true
            )

            macDeviceMap[sourceID] = device
            if !caps.availableResolutions.isEmpty {
                matricesBySourceID[sourceID] = CameraCapabilityMatrix(
                    sourceID: sourceID,
                    isMacCamera: true,
                    lensEntries: [caps]
                )
            } else {
                matricesBySourceID[sourceID] = CameraCapabilityMatrix.defaultMacFaceTimeMatrix(sourceID: sourceID)
            }

            sources.append(
                VideoSourceDescriptor(
                    id: sourceID,
                    kind: kind,
                    displayName: device.localizedName,
                    isConnected: device.isConnected,
                    isPairedTrusted: true
                )
            )
        }

        sources.sort { lhs, rhs in
            if lhs.kind == rhs.kind { return false }
            return lhs.kind == .macBuiltInFaceTime
        }

        if sources.isEmpty {
            let fallbackID = preferredSourceID ?? "mac.facetime"
            let fallback = CameraCapabilityMatrix.defaultMacFaceTimeMatrix(sourceID: fallbackID)
            lock.withLock {
                discoveredMacDevicesBySourceID = [:]
                discoveredDevicesByLensID = [:]
                activeCapabilityMatrixValue = fallback
                activeParametersValue = fallback.validatedParameters(activeParametersValue)
            }
            return []
        }

        let chosenSourceID = preferredSourceID.flatMap { matricesBySourceID[$0] != nil ? $0 : nil } ?? sources[0].id
        let chosenMatrix = matricesBySourceID[chosenSourceID] ?? CameraCapabilityMatrix.defaultMacFaceTimeMatrix(sourceID: chosenSourceID)

        lock.withLock {
            discoveredMacDevicesBySourceID = macDeviceMap
            if let dev = macDeviceMap[chosenSourceID], let lensID = chosenMatrix.lenses.first?.id {
                discoveredDevicesByLensID = [lensID: dev]
            }
            activeCapabilityMatrixValue = chosenMatrix
            activeParametersValue = chosenMatrix.validatedParameters(activeParametersValue)
        }

        return sources
    }
    #endif

    /// Atomically switches the active Mac camera source (`FaceTime HD` or external UVC camera),
    /// re-validating `captureParameters` against the selected camera's `CameraCapabilityMatrix`
    /// and reconfiguring the running `AVCaptureSession` on `sessionQueue`.
    @discardableResult
    public func selectMacCameraSource(sourceID: String) -> CameraCapabilityMatrix {
        _ = refreshAvailableCameras(preferredSourceID: sourceID)
        let (matrix, validated) = lock.withLock { () -> (CameraCapabilityMatrix, CaptureParameters) in
            var v = activeCapabilityMatrixValue.validatedParameters(activeParametersValue)
            v.sdrColorPipelineEnabled = true
            activeParametersValue = v
            return (activeCapabilityMatrixValue, v)
        }
        previewEncoder.orientation = validated.orientation
        previewEncoder.captureParameters = validated
        sessionQueue.async { [weak self] in
            self?.reconfigureHardwareDeviceIfRunning(with: validated)
        }
        return matrix
    }

    // MARK: - Capture Parameter Configuration & SDR Rec.709 Lock

    @discardableResult
    public func applyCaptureParameters(_ requested: CaptureParameters) -> CaptureParameters {
        let (prev, validated) = lock.withLock { () -> (CaptureParameters, CaptureParameters) in
            let p = activeParametersValue
            var v = activeCapabilityMatrixValue.validatedParameters(requested)
            v.sdrColorPipelineEnabled = true
            activeParametersValue = v
            return (p, v)
        }

        let needsSessionReconfigure =
            prev.lensID != validated.lensID
            || prev.resolution != validated.resolution
            || prev.fps != validated.fps
            || prev.codec != validated.codec
            || prev.targetBitrateMbps != validated.targetBitrateMbps
            || prev.orientation != validated.orientation
            || prev.autoRotateOrientation != validated.autoRotateOrientation
            || prev.sdrColorPipelineEnabled != validated.sdrColorPipelineEnabled

        if needsSessionReconfigure {
            previewEncoder.orientation = validated.orientation
            previewEncoder.captureParameters = validated
            sessionQueue.async { [weak self] in
                self?.reconfigureHardwareDeviceIfRunning(with: validated)
            }
        } else if abs(prev.cameraZoomFactor - validated.cameraZoomFactor) > 0.0001 {
            _ = setCameraZoomFactor(validated.cameraZoomFactor)
        }
        return validated
    }

    public func applyPhysicalDeviceRotationAngle(_ angle: CGFloat) {
        let isRecorderIdle = (localRecorder.state == .idle)
        let isPortraitAngle = abs(angle - 90) < 10 || abs(angle - 270) < 10
        let autoOrient: CaptureOrientation = isPortraitAngle ? .portrait : .landscape

        let (autoRotateEnabled, orientationChanged, callback) = lock.withLock {
            () -> (Bool, Bool, (@Sendable (CaptureOrientation) -> Void)?) in
            guard activeParametersValue.autoRotateOrientation else {
                return (false, false, nil)
            }
            let changed = isRecorderIdle && (autoOrient != activeParametersValue.orientation)
            if changed {
                activeParametersValue.orientation = autoOrient
            }
            return (true, changed, onAutoRotatedOrientationChangedValue)
        }

        guard autoRotateEnabled else { return }

        if orientationChanged {
            previewEncoder.orientation = autoOrient
            callback?(autoOrient)
        }

        #if os(iOS)
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let currentParams = self.captureParameters
            guard currentParams.autoRotateOrientation else { return }
            if let captureConnection = self.videoDataOutput.connection(with: .video),
               captureConnection.isVideoRotationAngleSupported(angle),
               (self.localRecorder.state == .idle || autoOrient == currentParams.orientation) {
                captureConnection.videoRotationAngle = angle
            }
        }
        #endif
    }

    public func setCameraZoomFactor(_ requestedZoom: Double) -> Double {
        let (clamped, hwTarget, shouldScheduleDrain) = lock.withLock { () -> (Double, Double, Bool) in
            let lens = activeCapabilityMatrixValue.capabilities(forLensID: activeParametersValue.lensID)?.lens
                ?? PhysicalLens.defaultIPhoneWide
            let z = lens.clampZoom(requestedZoom)
            activeParametersValue.cameraZoomFactor = z
            let hw = z * lens.hardwareZoomMultiplier
            pendingHardwareZoomFactor = hw
            let schedule = !isDrainingHardwareZoom
            if schedule {
                isDrainingHardwareZoom = true
            }
            return (z, hw, schedule)
        }

        #if os(iOS)
        if shouldScheduleDrain {
            sessionQueue.async { [weak self] in
                self?.drainPendingHardwareZoom()
            }
        }
        #else
        _ = hwTarget
        _ = shouldScheduleDrain
        #endif
        return clamped
    }

    #if os(iOS)
    private func drainPendingHardwareZoom() {
        while true {
            let nextHwZoom = lock.withLock { () -> Double? in
                guard let z = pendingHardwareZoomFactor else {
                    isDrainingHardwareZoom = false
                    return nil
                }
                pendingHardwareZoomFactor = nil
                return z
            }
            guard let targetZoom = nextHwZoom else { return }
            guard let device = currentVideoInput?.device else { continue }
            do {
                try device.lockForConfiguration()
                let hwClamped = min(max(CGFloat(targetZoom), device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
                if device.isRampingVideoZoom {
                    device.cancelVideoZoomRamp()
                }
                let delta = abs(hwClamped - device.videoZoomFactor)
                if delta > 0.015 {
                    device.ramp(toVideoZoomFactor: hwClamped, withRate: 18.0)
                } else {
                    device.videoZoomFactor = hwClamped
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }
    #endif

    /// Live camera capture strictly uses hardware LANVid/VideoToolbox without CPU JPEG encoding (`emitWarmupJPEGsEnabled == false`).
    /// `forceJPEGTestOnly` exists solely for deterministic offline unit tests.
    public func setEmitJPEGFallbackFrames(_ enabled: Bool, forceJPEGTestOnly: Bool = false) {
        lock.withLock {
            emitWarmupJPEGsEnabled = forceJPEGTestOnly ? enabled : false
        }
    }

    public func startSession() {
        lock.withLock { shouldKeepRunningSession = true }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.lock.withLock({ self.shouldKeepRunningSession }) else { return }
            let params = self.captureParameters
            self.reconfigureHardwareDeviceIfRunning(with: params, forceAttachOutput: true)
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
            if let dev = self.currentVideoInput?.device {
                Self.lockDeviceFrameDuration(device: dev, fps: params.fps)
            }
        }
    }

    public func stopSession() {
        lock.withLock { shouldKeepRunningSession = false }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            #if os(iOS)
            self.rotationObservation?.invalidate()
            self.rotationObservation = nil
            self.rotationCoordinator = nil
            self.rotatedObservedDevice = nil
            #endif
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
        }
    }

    #if os(iOS)
    private func resumeInterruptedSessionIfNeeded() {
        guard lock.withLock({ shouldKeepRunningSession }) else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ self.shouldKeepRunningSession }) && !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
        }
    }
    #endif

    /// Injects a captured or synthetic `CVPixelBuffer` through the complete SDR Rec.709 dual-output pipeline
    /// (Zero-Copy Idle Fast Path + Local Monitor + Independent Full-Res `LocalTakeVideoRecorder` + Low-Latency `LANVidPreviewVideoEncoder`).
    public var measuredIncomingCameraFPS: Double {
        let now = ClockSyncEngine.monotonicSeconds()
        return lock.withLock {
            cameraFrameTimestamps.removeAll { (now - $0) > 1.0 }
            return Double(cameraFrameTimestamps.count)
        }
    }

    public var hardwareSensorDiagnosticSummary: String {
        #if os(iOS)
        guard let dev = currentVideoInput?.device else { return "none" }
        let d = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
        let expMs = CMTimeGetSeconds(dev.exposureDuration) * 1000.0
        let minDurMs = CMTimeGetSeconds(dev.activeVideoMinFrameDuration) * 1000.0
        let maxDurMs = CMTimeGetSeconds(dev.activeVideoMaxFrameDuration) * 1000.0
        let maxRangeFPS = dev.activeFormat.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
        return String(
            format: "%dx%d maxFmt:%.0ffps exp:%.1fms min/maxDur:%.1f/%.1fms thermal:%d",
            d.width, d.height, maxRangeFPS, expMs, minDurMs, maxDurMs,
            ProcessInfo.processInfo.thermalState.rawValue
        )
        #else
        return "mac"
        #endif
    }

    public func processIncomingCameraPixelBuffer(
        _ rawBuffer: CVPixelBuffer,
        presentationTime: CMTime
    ) {
        SDRRec709Pipeline.applyRec709Attachments(to: rawBuffer)
        let arrivalNow = ClockSyncEngine.monotonicSeconds()

        let recorderState = localRecorder.state
        let rawW = CVPixelBufferGetWidth(rawBuffer)
        let rawH = CVPixelBufferGetHeight(rawBuffer)
        let rawIsLandscape = rawW >= rawH
        let detectedOrientation: CaptureOrientation = (rawH > rawW) ? .portrait : .landscape

        let (params, orientationAutoSynced, autoRotateCallback, shouldEmitJPEG, lastJPEGTs) = lock.withLock {
            () -> (CaptureParameters, Bool, (@Sendable (CaptureOrientation) -> Void)?, Bool, Double) in
            cameraFrameTimestamps.append(arrivalNow)
            if cameraFrameTimestamps.count > 160 {
                cameraFrameTimestamps.removeFirst(cameraFrameTimestamps.count - 120)
            }
            var synced = false
            if activeParametersValue.autoRotateOrientation,
               rawW != rawH,
               recorderState == .idle,
               detectedOrientation != activeParametersValue.orientation {
                activeParametersValue.orientation = detectedOrientation
                synced = true
            }
            return (
                activeParametersValue,
                synced,
                onAutoRotatedOrientationChangedValue,
                emitWarmupJPEGsEnabled,
                lastJPEGFallbackEmitSeconds
            )
        }

        if orientationAutoSynced {
            previewEncoder.orientation = params.orientation
            autoRotateCallback?(params.orientation)
        }

        #if os(macOS)
        let softwareZoom = params.cameraZoomFactor
        #else
        let softwareZoom = 1.0
        #endif

        let orientationMatches = (rawIsLandscape == (params.orientation == .landscape))

        // Zero-copy fast path when idle, unzoomed, and camera orientation already matches capture parameters!
        let orientedBuffer: CVPixelBuffer
        if recorderState == .idle && softwareZoom <= 1.001 && orientationMatches {
            orientedBuffer = rawBuffer
        } else if recorderState != .idle && params.autoRotateOrientation && rawW != rawH && softwareZoom <= 1.001 {
            // Keep rotated hardware ISP output upright without cropping it back into the stale orientation.
            let dims = params.outputDimensions
            let targetW = rawIsLandscape ? max(dims.width, dims.height) : min(dims.width, dims.height)
            let targetH = rawIsLandscape ? min(dims.width, dims.height) : max(dims.width, dims.height)
            if rawW == targetW && rawH == targetH {
                orientedBuffer = rawBuffer
            } else {
                orientedBuffer = (try? scaler.renderTransformedBuffer(
                    sourceBuffer: rawBuffer,
                    crop: .fullFrame,
                    additionalCenterZoom: softwareZoom,
                    outputWidth: targetW,
                    outputHeight: targetH,
                    pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    useLanczosHighQuality: false
                )) ?? rawBuffer
            }
        } else {
            let dims = params.outputDimensions
            orientedBuffer = (try? scaler.renderTransformedBuffer(
                sourceBuffer: rawBuffer,
                crop: .fullFrame,
                additionalCenterZoom: softwareZoom,
                outputWidth: dims.width,
                outputHeight: dims.height,
                pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                useLanczosHighQuality: false
            )) ?? rawBuffer
        }

        // 1. Local UI monitor (on iOS, FullscreenCameraPreviewView renders directly via AVCaptureVideoPreviewLayer;
        //    only box & invoke onLocalPreviewFrame when a listener is attached!)
        if let localPreviewHandler = onLocalPreviewFrame {
            localPreviewHandler(SendablePixelBufferBox(orientedBuffer), presentationTime)
        }

        // 2. Low-latency LANVid Preview Encoder FIRST (ultra-fast non-blocking 1-slot mailbox,
        //    so local file writer I/O never delays or drops live preview FPS during recording!)
        previewEncoder.submitCapturedFrame(
            orientedBuffer,
            presentationTime: presentationTime,
            captureFPS: params.fps
        )

        // 3. Independent Original-Quality Local MOV Recorder (unaffected by LANVid preview preset or Wi-Fi congestion!)
        if recorderState != .idle {
            if let recTimestamp = try? localRecorder.appendFrame(orientedBuffer, presentationTime: presentationTime) {
                onActiveRecordingFrameTimestamp?(recTimestamp)
            }
        }

        // 4. Disabled in live camera capture (`shouldEmitJPEG == false`); runs only when `forceJPEGTestOnly == true` in unit tests.
        if shouldEmitJPEG {
            let nowSec = presentationTime.isNumeric ? CMTimeGetSeconds(presentationTime) : ClockSyncEngine.monotonicSeconds()
            if (nowSec - lastJPEGTs) >= 0.10 {
                lock.withLock { lastJPEGFallbackEmitSeconds = nowSec }
                if let jpegPkt = jpegCodec.encodePacket(from: orientedBuffer, captureTimestampSeconds: nowSec) {
                    onJPEGFallbackPacketGenerated?(jpegPkt)
                }
            }
        }
    }

    private func reconfigureHardwareDeviceIfRunning(with params: CaptureParameters, forceAttachOutput: Bool = false) {
        let device: AVCaptureDevice? = lock.withLock {
            if let byLens = discoveredDevicesByLensID[params.lensID] {
                return byLens
            }
            return discoveredDevicesByLensID.values.first ?? discoveredMacDevicesBySourceID.values.first
        }
        guard let device else { return }

        captureSession.beginConfiguration()
        #if os(iOS)
        captureSession.automaticallyConfiguresCaptureDeviceForWideColor = false
        if captureSession.canSetSessionPreset(.inputPriority) {
            captureSession.sessionPreset = .inputPriority
        }
        #endif

        if currentVideoInput?.device.uniqueID != device.uniqueID {
            if let oldInput = currentVideoInput {
                captureSession.removeInput(oldInput)
                currentVideoInput = nil
            }
            if let newInput = try? AVCaptureDeviceInput(device: device), captureSession.canAddInput(newInput) {
                captureSession.addInput(newInput)
                currentVideoInput = newInput
            }
        }

        if forceAttachOutput || !captureSession.outputs.contains(videoDataOutput) {
            videoDataOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            ]
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
            if captureSession.canAddOutput(videoDataOutput) {
                captureSession.addOutput(videoDataOutput)
            }
        }

        let zoomMultiplier = lock.withLock {
            activeCapabilityMatrixValue.capabilities(forLensID: params.lensID)?.lens.hardwareZoomMultiplier ?? 1.0
        }
        Self.configureDeviceForSDRRec709(device: device, parameters: params, hardwareZoomMultiplier: zoomMultiplier)
        captureSession.commitConfiguration()

        // Re-lock sensor frame duration AFTER commitConfiguration() so iOS never resets FPS to auto/low-light 30fps!
        Self.lockDeviceFrameDuration(device: device, fps: params.fps)

        #if os(iOS)
        configureHardwareRotationCoordinator(for: device)
        #endif
    }

    #if os(iOS)
    private func configureHardwareRotationCoordinator(for device: AVCaptureDevice) {
        if rotatedObservedDevice !== device || rotationCoordinator == nil {
            rotationObservation?.invalidate()
            rotationObservation = nil
            rotatedObservedDevice = device

            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            rotationCoordinator = coordinator
            rotationObservation = coordinator.observe(
                \.videoRotationAngleForHorizonLevelCapture,
                options: [.new]
            ) { [weak self] coord, _ in
                let angle = coord.videoRotationAngleForHorizonLevelCapture
                self?.sessionQueue.async { [weak self] in
                    self?.applyObservedHardwareRotationAngle(angle)
                }
            }
        }

        let currentParams = captureParameters
        if currentParams.autoRotateOrientation {
            if let coordinator = rotationCoordinator {
                applyObservedHardwareRotationAngle(coordinator.videoRotationAngleForHorizonLevelCapture)
            }
        } else {
            let lockedAngle: CGFloat = (currentParams.orientation == .portrait) ? 90.0 : 0.0
            if let captureConnection = videoDataOutput.connection(with: .video),
               captureConnection.isVideoRotationAngleSupported(lockedAngle) {
                captureConnection.videoRotationAngle = lockedAngle
            }
        }
    }

    private func applyObservedHardwareRotationAngle(_ angle: CGFloat) {
        let isRecorderIdle = (localRecorder.state == .idle)
        let isPortraitAngle = abs(angle - 90) < 10 || abs(angle - 270) < 10
        let autoOrient: CaptureOrientation = isPortraitAngle ? .portrait : .landscape

        let (autoRotateEnabled, currentOrientation, orientationChanged, callback) = lock.withLock {
            () -> (Bool, CaptureOrientation, Bool, (@Sendable (CaptureOrientation) -> Void)?) in
            guard activeParametersValue.autoRotateOrientation else {
                return (false, activeParametersValue.orientation, false, nil)
            }
            let prev = activeParametersValue.orientation
            let changed = isRecorderIdle && (autoOrient != prev)
            if changed {
                activeParametersValue.orientation = autoOrient
            }
            return (true, prev, changed, onAutoRotatedOrientationChangedValue)
        }

        guard autoRotateEnabled else { return }

        if let captureConnection = videoDataOutput.connection(with: .video),
           captureConnection.isVideoRotationAngleSupported(angle),
           (isRecorderIdle || autoOrient == currentOrientation) {
            captureConnection.videoRotationAngle = angle
        }

        if orientationChanged {
            previewEncoder.orientation = autoOrient
            callback?(autoOrient)
        }
    }
    #endif

    private static func configureDeviceForSDRRec709(
        device: AVCaptureDevice,
        parameters: CaptureParameters,
        hardwareZoomMultiplier: Double = 1.0
    ) {
        let desiredDims = parameters.resolution.landscapeDimensions
        let targetFPS = Double(parameters.fps)

        // Select best matching sensor format (preferring sRGB color space + exact resolution, or 4K for 1440p scaling)
        var bestFormat: AVCaptureDevice.Format?
        var bestScore = Int.min

        for fmt in device.formats {
            let desc = fmt.formatDescription
            guard CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Video else { continue }
            let d = CMVideoFormatDescriptionGetDimensions(desc)
            let supportsFPS = fmt.videoSupportedFrameRateRanges.contains {
                targetFPS + 0.05 >= $0.minFrameRate && targetFPS - 0.05 <= $0.maxFrameRate
            }
            guard supportsFPS else { continue }

            let w = Int(d.width)
            let h = Int(d.height)
            guard w >= desiredDims.width && h >= desiredDims.height else { continue }

            var score = 0
            if w == desiredDims.width && h == desiredDims.height {
                score += 10_000
            } else if parameters.resolution == .r1440p && w == 3840 && h == 2160 {
                score += 8_000
            } else {
                score -= (w - desiredDims.width)
            }
            if fmt.supportedColorSpaces.contains(.sRGB) {
                score += 2_000
            }
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            if subType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
                score += 500
            }
            #if os(iOS)
            if fmt.isVideoBinned {
                score += 200
            }
            if !fmt.isHighestPhotoQualitySupported {
                score += 150
            }
            #endif
            if score > bestScore {
                bestScore = score
                bestFormat = fmt
            }
        }

        do {
            try device.lockForConfiguration()
            if let chosen = bestFormat {
                device.activeFormat = chosen
            }

            // Strictly enforce SDR sRGB / Rec.709 pipeline (disable HDR & low-light FPS drops!)
            #if os(iOS)
            device.automaticallyAdjustsVideoHDREnabled = false
            if device.activeFormat.isVideoHDRSupported && device.isVideoHDREnabled {
                device.isVideoHDREnabled = false
            }
            if device.isLowLightBoostSupported {
                device.automaticallyEnablesLowLightBoostWhenAvailable = false
            }
            #endif

            if device.activeFormat.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }

            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, parameters.fps)))
            let canLockFPS = device.activeFormat.videoSupportedFrameRateRanges.contains {
                let sec = frameDuration.seconds
                return sec >= ($0.minFrameDuration.seconds - 1e-5) && sec <= ($0.maxFrameDuration.seconds + 1e-5)
            }
            if canLockFPS {
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
            }

            #if os(iOS)
            let hwZoom = min(
                max(CGFloat(parameters.cameraZoomFactor * hardwareZoomMultiplier), device.minAvailableVideoZoomFactor),
                device.maxAvailableVideoZoomFactor
            )
            device.videoZoomFactor = hwZoom
            #endif

            device.unlockForConfiguration()
        } catch {}
    }

    private static func lockDeviceFrameDuration(device: AVCaptureDevice, fps: Int) {
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        let canLockFPS = device.activeFormat.videoSupportedFrameRateRanges.contains {
            let sec = frameDuration.seconds
            return sec >= ($0.minFrameDuration.seconds - 1e-5) && sec <= ($0.maxFrameDuration.seconds + 1e-5)
        }
        guard canLockFPS else { return }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            #if os(iOS)
            if fps >= 48 {
                let minExp = device.activeFormat.minExposureDuration
                let maxExp = device.activeFormat.maxExposureDuration
                let clampedExp = CMTimeMaximum(minExp, CMTimeMinimum(frameDuration, maxExp))
                if clampedExp.isNumeric && clampedExp.seconds > 0 {
                    device.activeMaxExposureDuration = clampedExp
                }
            } else {
                device.activeMaxExposureDuration = .invalid
            }
            #endif
            device.unlockForConfiguration()
        } catch {}
    }
}

extension CameraCaptureManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        processIncomingCameraPixelBuffer(pb, presentationTime: pts)
    }
}

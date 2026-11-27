import Foundation
import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import StudioCore

// MARK: - Pause-Compensated Live Crop Keyframe Recorder (`CropKeyframeRecorder`)

public final class CropKeyframeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var keyframesValue: [CropKeyframe] = []
    private var isActiveValue: Bool = false
    private var isPausedValue: Bool = false
    private var latestCropWhilePaused: NormalizedCropRect?

    public init() {}

    public var keyframes: [CropKeyframe] {
        lock.withLock { keyframesValue }
    }

    public var hasAnyCroppedKeyframe: Bool {
        lock.withLock { keyframesValue.contains(where: \.crop.isCropped) }
    }

    public func start(initialCrop: NormalizedCropRect = .fullFrame) {
        lock.withLock {
            keyframesValue = [CropKeyframe(timeSeconds: 0.0, crop: initialCrop)]
            isActiveValue = true
            isPausedValue = false
            latestCropWhilePaused = nil
        }
    }

    public func pause() {
        lock.withLock {
            guard isActiveValue else { return }
            isPausedValue = true
        }
    }

    public func resume(atTakeTimeSeconds takeTimeSeconds: Double) {
        lock.withLock {
            guard isActiveValue else { return }
            isPausedValue = false
            if let deferred = latestCropWhilePaused {
                appendKeyframeLocked(crop: deferred, at: takeTimeSeconds)
                latestCropWhilePaused = nil
            }
        }
    }

    public func recordCropChange(_ crop: NormalizedCropRect, atTakeTimeSeconds takeTimeSeconds: Double) {
        lock.withLock {
            guard isActiveValue else { return }
            if isPausedValue {
                latestCropWhilePaused = crop
                return
            }
            appendKeyframeLocked(crop: crop, at: takeTimeSeconds)
        }
    }

    public func stop() -> [CropKeyframe] {
        lock.withLock {
            isActiveValue = false
            isPausedValue = false
            latestCropWhilePaused = nil
            return keyframesValue
        }
    }

    public func reset() {
        lock.withLock {
            keyframesValue.removeAll()
            isActiveValue = false
            isPausedValue = false
            latestCropWhilePaused = nil
        }
    }

    private func appendKeyframeLocked(crop: NormalizedCropRect, at rawSeconds: Double) {
        let t = max(0.0, rawSeconds)
        if let last = keyframesValue.last {
            if last.crop == crop && abs(t - last.timeSeconds) < 0.02 {
                return
            }
            if abs(t - last.timeSeconds) < 1e-4 {
                keyframesValue[keyframesValue.count - 1] = CropKeyframe(timeSeconds: t, crop: crop)
                return
            }
        }
        keyframesValue.append(CropKeyframe(timeSeconds: t, crop: crop))
    }
}

// MARK: - Animated Crop/Zoom Video Renderer, MOV Muxer & Bitrate Inspector (`TakeAssembler`)

public struct VideoTrackMetrics: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Double
    public var durationSeconds: Double
    public var totalSampleBytes: Int64
    public var averageBitrateMbps: Double
    public var fourCC: String
    public var hasRec709ColorTags: Bool

    public init(
        width: Int,
        height: Int,
        fps: Double,
        durationSeconds: Double,
        totalSampleBytes: Int64,
        averageBitrateMbps: Double,
        fourCC: String,
        hasRec709ColorTags: Bool
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.durationSeconds = durationSeconds
        self.totalSampleBytes = totalSampleBytes
        self.averageBitrateMbps = averageBitrateMbps
        self.fourCC = fourCC
        self.hasRec709ColorTags = hasRec709ColorTags
    }
}

public struct StereoFloatAudioPayload: Sendable {
    public var left: [Float]
    public var right: [Float]
    public var sampleRate: MasterSampleRate

    public init(left: [Float], right: [Float], sampleRate: MasterSampleRate) {
        let count = max(left.count, right.count)
        if left.count == count {
            self.left = left
        } else {
            self.left = left + Array(repeating: 0.0, count: count - left.count)
        }
        if right.count == count {
            self.right = right
        } else {
            self.right = right + Array(repeating: 0.0, count: count - right.count)
        }
        self.sampleRate = sampleRate
    }

    public var frameCount: Int { left.count }
}

public final class TakeAssembler: @unchecked Sendable {
    private let scaler = PixelBufferScaler()

    public init() {}

    // MARK: - Exact Video Track Bitrate & Format Inspector

    public static func measureVideoTrackAverageBitrateMbps(at fileURL: URL) async throws -> Double {
        let metrics = try await measureVideoTrackMetrics(at: fileURL)
        return metrics.averageBitrateMbps
    }

    public static func measureVideoTrackMetrics(at fileURL: URL) async throws -> VideoTrackMetrics {
        let asset = AVURLAsset(url: fileURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else {
            throw StudioMediaError.noVideoTrackFound
        }

        let naturalSize = try await vTrack.load(.naturalSize)
        let preferredTransform = try await vTrack.load(.preferredTransform)
        let transformedSize = naturalSize.applying(preferredTransform)
        let width = max(1, Int(abs(transformedSize.width).rounded()))
        let height = max(1, Int(abs(transformedSize.height).rounded()))

        let nominalFPS = Double(try await vTrack.load(.nominalFrameRate))
        let fps = nominalFPS > 0.1 ? nominalFPS : 30.0

        let trackSegments = (try? await vTrack.load(.segments)) ?? []
        let presentedSegmentSeconds = trackSegments
            .filter { !$0.isEmpty }
            .reduce(0.0) { acc, seg in
                let d = seg.timeMapping.target.duration
                return acc + (d.isNumeric && d.seconds > 0 ? d.seconds : 0.0)
            }
        let trackTimeRange = try await vTrack.load(.timeRange)
        let assetDuration = try await asset.load(.duration)
        let rawDur: Double
        if presentedSegmentSeconds > 0.001 {
            rawDur = presentedSegmentSeconds
        } else if assetDuration.isNumeric && assetDuration.seconds > 0 {
            rawDur = assetDuration.seconds
        } else {
            rawDur = trackTimeRange.duration.isNumeric ? trackTimeRange.duration.seconds : 0.0
        }
        let durationSeconds = max(0.001, rawDur)

        var totalBytes = try await vTrack.load(.totalSampleDataLength)
        if totalBytes <= 0 {
            totalBytes = Self.sumCompressedSampleBytes(asset: asset, videoTrack: vTrack)
        }

        var fourCC = "avc1"
        var hasRec709 = false
        let formatDescs = try await vTrack.load(.formatDescriptions)
        if let firstDesc = formatDescs.first {
            let subType = CMFormatDescriptionGetMediaSubType(firstDesc)
            fourCC = Self.fourCCString(from: subType)
            hasRec709 = SDRRec709Pipeline.formatDescriptionHasRec709(firstDesc)
        }

        let averageMbps = (Double(max(0, totalBytes)) * 8.0) / durationSeconds / 1_000_000.0
        return VideoTrackMetrics(
            width: width,
            height: height,
            fps: fps,
            durationSeconds: durationSeconds,
            totalSampleBytes: totalBytes,
            averageBitrateMbps: averageMbps,
            fourCC: fourCC,
            hasRec709ColorTags: hasRec709
        )
    }

    private static func sumCompressedSampleBytes(asset: AVAsset, videoTrack: AVAssetTrack) -> Int64 {
        guard let reader = try? AVAssetReader(asset: asset) else { return 0 }
        let out = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return 0 }
        reader.add(out)
        guard reader.startReading() else { return 0 }

        var sum: Int64 = 0
        while let sbuf = out.copyNextSampleBuffer() {
            sum += Int64(CMSampleBufferGetTotalSampleSize(sbuf))
        }
        return sum
    }

    public static func fourCCString(from code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "unkn"
    }

    // MARK: - Complete Mac Take Assembly (Animated Crop + Optional Full-Frame + Master Stereo Out)

    public func assembleMacTake(
        takeID: UUID = UUID(),
        sourceVideoURL: URL,
        captureParameters: CaptureParameters,
        cropKeyframes: [CropKeyframe],
        masterStereoAudio: StereoFloatAudioPayload?,
        masterAudioFormat: MasterAudioFormat,
        saveOptions: RecordingSaveOptions,
        stemFilePaths: [TakeStemDescriptor] = [],
        overwriteExisting: Bool = false
    ) async throws -> CompletedTakeRecord {
        let folderURL = URL(fileURLWithPath: saveOptions.macSaveFolderPath, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let effectiveCodec: VideoCodecOption
        let effectiveAudioFormat: MasterAudioFormat
        if saveOptions.compactH264AACMode {
            effectiveCodec = (captureParameters.codec == .h264Compatible) ? .h264Compatible : .h264
            effectiveAudioFormat = .aac160k
        } else {
            effectiveCodec = captureParameters.codec
            effectiveAudioFormat = masterAudioFormat
        }

        let effectiveSampleRate = masterStereoAudio?.sampleRate ?? .hz48000
        let baseName = Self.resolveUniqueTakeBaseName(
            prefix: saveOptions.customFileNamePrefix,
            inFolder: folderURL,
            overwriteExisting: overwriteExisting
        )
        let primaryOutputURL = folderURL.appendingPathComponent("\(baseName).mov")
        let hasActiveCrop = cropKeyframes.contains(where: \.crop.isCropped)

        var fullFrameOutputPath: String?

        if hasActiveCrop {
            // 1. Render primary animated cropped MOV
            try await renderMOV(
                sourceVideoURL: sourceVideoURL,
                destinationURL: primaryOutputURL,
                codec: effectiveCodec,
                targetBitrateMbps: captureParameters.targetBitrateMbps,
                outputDimensions: captureParameters.outputDimensions,
                fps: captureParameters.fps,
                cropKeyframes: cropKeyframes,
                forceReencodeVideo: true,
                stereoAudio: masterStereoAudio,
                audioFormat: effectiveAudioFormat
            )

            // 2. When `keepFullFrameWhenCropped` is enabled on Mac, also export `<TakeName>_FullFrame.mov`!
            if saveOptions.keepFullFrameWhenCropped {
                let fullFrameURL = folderURL.appendingPathComponent("\(baseName)_FullFrame.mov")
                let srcMetrics = try await Self.measureVideoTrackMetrics(at: sourceVideoURL)
                let canPassthroughFull = (srcMetrics.fourCC == effectiveCodec.fourCCString)
                try await renderMOV(
                    sourceVideoURL: sourceVideoURL,
                    destinationURL: fullFrameURL,
                    codec: effectiveCodec,
                    targetBitrateMbps: captureParameters.targetBitrateMbps,
                    outputDimensions: (srcMetrics.width, srcMetrics.height),
                    fps: captureParameters.fps,
                    cropKeyframes: [],
                    forceReencodeVideo: !canPassthroughFull,
                    stereoAudio: masterStereoAudio,
                    audioFormat: effectiveAudioFormat
                )
                fullFrameOutputPath = fullFrameURL.path
            }
        } else {
            let srcMetrics = try await Self.measureVideoTrackMetrics(at: sourceVideoURL)
            let canPassthrough = (srcMetrics.fourCC == effectiveCodec.fourCCString)
            try await renderMOV(
                sourceVideoURL: sourceVideoURL,
                destinationURL: primaryOutputURL,
                codec: effectiveCodec,
                targetBitrateMbps: captureParameters.targetBitrateMbps,
                outputDimensions: (srcMetrics.width, srcMetrics.height),
                fps: captureParameters.fps,
                cropKeyframes: [],
                forceReencodeVideo: !canPassthrough,
                stereoAudio: masterStereoAudio,
                audioFormat: effectiveAudioFormat
            )
        }

        let finalMetrics = try await Self.measureVideoTrackMetrics(at: primaryOutputURL)
        return CompletedTakeRecord(
            id: takeID,
            displayName: "\(baseName).mov",
            createdAt: Date(),
            outputFileURLPath: primaryOutputURL.path,
            fullFrameFileURLPath: fullFrameOutputPath,
            stemFilePaths: stemFilePaths,
            resolutionWidth: finalMetrics.width,
            resolutionHeight: finalMetrics.height,
            fps: finalMetrics.fps,
            videoCodec: effectiveCodec,
            audioFormat: effectiveAudioFormat,
            sampleRate: effectiveSampleRate,
            durationSeconds: finalMetrics.durationSeconds,
            measuredVideoAverageBitrateMbps: finalMetrics.averageBitrateMbps,
            savedToIPhonePhotosAssetID: nil
        )
    }

    // MARK: - Reverse Mac-Mixer-to-iPhone-Photos Muxer & Standalone iPhone Finalizer

    /// Muxes the original high-quality iPhone video with the finished stereo mix transferred from Mac
    /// (or local iPhone audio) so it can be saved directly into iPhone «Фото» (`PHPhotoLibrary`).
    public func muxIPhoneVideoWithAudioFile(
        iPhoneVideoURL: URL,
        audioFileURL: URL?,
        destinationMOVURL: URL,
        captureParameters: CaptureParameters,
        cropKeyframes: [CropKeyframe] = [],
        audioFormat: MasterAudioFormat = .aac160k,
        sampleRate: MasterSampleRate = .hz48000,
        compactH264AACMode: Bool = false
    ) async throws -> CompletedTakeRecord {
        let stereoPayload: StereoFloatAudioPayload?
        if let audioFileURL {
            stereoPayload = try await Self.decodeAudioFileToStereoFloat(
                at: audioFileURL,
                targetSampleRate: sampleRate
            )
        } else {
            stereoPayload = nil
        }

        let effectiveCodec: VideoCodecOption = compactH264AACMode
            ? ((captureParameters.codec == .h264Compatible) ? .h264Compatible : .h264)
            : captureParameters.codec
        let effectiveAudioFormat: MasterAudioFormat = compactH264AACMode ? .aac160k : audioFormat

        let hasCrop = cropKeyframes.contains(where: \.crop.isCropped)
        let srcMetrics = try await Self.measureVideoTrackMetrics(at: iPhoneVideoURL)
        let canPassthrough = !hasCrop && (srcMetrics.fourCC == effectiveCodec.fourCCString)

        try await renderMOV(
            sourceVideoURL: iPhoneVideoURL,
            destinationURL: destinationMOVURL,
            codec: effectiveCodec,
            targetBitrateMbps: captureParameters.targetBitrateMbps,
            outputDimensions: hasCrop ? captureParameters.outputDimensions : (srcMetrics.width, srcMetrics.height),
            fps: captureParameters.fps,
            cropKeyframes: cropKeyframes,
            forceReencodeVideo: !canPassthrough,
            stereoAudio: stereoPayload,
            audioFormat: effectiveAudioFormat
        )

        let metrics = try await Self.measureVideoTrackMetrics(at: destinationMOVURL)
        return CompletedTakeRecord(
            displayName: destinationMOVURL.lastPathComponent,
            outputFileURLPath: destinationMOVURL.path,
            fullFrameFileURLPath: nil,
            stemFilePaths: [],
            resolutionWidth: metrics.width,
            resolutionHeight: metrics.height,
            fps: metrics.fps,
            videoCodec: effectiveCodec,
            audioFormat: effectiveAudioFormat,
            sampleRate: sampleRate,
            durationSeconds: metrics.durationSeconds,
            measuredVideoAverageBitrateMbps: metrics.averageBitrateMbps,
            savedToIPhonePhotosAssetID: nil
        )
    }

    // MARK: - Core MOV Composition & Muxing Pipeline

    public func renderMOV(
        sourceVideoURL: URL,
        destinationURL: URL,
        codec: VideoCodecOption,
        targetBitrateMbps: Int,
        outputDimensions: (width: Int, height: Int),
        fps: Int,
        cropKeyframes: [CropKeyframe],
        forceReencodeVideo: Bool,
        stereoAudio: StereoFloatAudioPayload?,
        audioFormat: MasterAudioFormat
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let asset = AVURLAsset(url: sourceVideoURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let srcVideoTrack = videoTracks.first else {
            throw StudioMediaError.noVideoTrackFound
        }
        let trackTransform = try await srcVideoTrack.load(.preferredTransform)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw StudioMediaError.assetReaderInitializationFailed(error.localizedDescription)
        }

        let hasCrop = cropKeyframes.contains(where: \.crop.isCropped)
        let mustDecodeAndEncode = forceReencodeVideo || hasCrop

        let videoReaderOutput: AVAssetReaderTrackOutput
        if mustDecodeAndEncode {
            let decodeAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            videoReaderOutput = AVAssetReaderTrackOutput(track: srcVideoTrack, outputSettings: decodeAttrs)
        } else {
            videoReaderOutput = AVAssetReaderTrackOutput(track: srcVideoTrack, outputSettings: nil)
        }
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw StudioMediaError.assetReaderInitializationFailed("Cannot attach video reader output.")
        }
        reader.add(videoReaderOutput)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mov)
        } catch {
            throw StudioMediaError.assetWriterInitializationFailed(error.localizedDescription)
        }

        let outW = max(2, outputDimensions.width & ~1)
        let outH = max(2, outputDimensions.height & ~1)

        let videoWriterInput: AVAssetWriterInput
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?

        if mustDecodeAndEncode {
            let vSettings = LocalTakeVideoRecorder.makeVideoOutputSettings(
                width: outW,
                height: outH,
                fps: fps,
                codec: codec,
                targetBitrateMbps: targetBitrateMbps
            )
            videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
            videoWriterInput.expectsMediaDataInRealTime = false
            let pbAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoWriterInput,
                sourcePixelBufferAttributes: pbAttrs
            )
        } else {
            let formatDescs = try await srcVideoTrack.load(.formatDescriptions)
            videoWriterInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: nil,
                sourceFormatHint: formatDescs.first
            )
            videoWriterInput.transform = trackTransform
            videoWriterInput.expectsMediaDataInRealTime = false
        }

        guard writer.canAdd(videoWriterInput) else {
            throw StudioMediaError.assetWriterInitializationFailed("Cannot add video writer input.")
        }
        writer.add(videoWriterInput)

        // Optional Master Stereo Out audio input
        var audioWriterInput: AVAssetWriterInput?
        if let stereoAudio, stereoAudio.frameCount > 0 {
            let aSettings = Self.makeMasterAudioOutputSettings(
                format: audioFormat,
                sampleRate: stereoAudio.sampleRate
            )
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
            aInput.expectsMediaDataInRealTime = false
            if writer.canAdd(aInput) {
                writer.add(aInput)
                audioWriterInput = aInput
            }
        }

        guard reader.startReading() else {
            throw StudioMediaError.assetReaderInitializationFailed(reader.error?.localizedDescription ?? "Reader start failed.")
        }
        guard writer.startWriting() else {
            throw StudioMediaError.assetWriterInitializationFailed(writer.error?.localizedDescription ?? "Writer start failed.")
        }
        writer.startSession(atSourceTime: .zero)

        final class VideoPumpState: @unchecked Sendable {
            let readerOut: AVAssetReaderTrackOutput
            let writerIn: AVAssetWriterInput
            let pbAdaptor: AVAssetWriterInputPixelBufferAdaptor?
            var originVideoPTS: CMTime?
            var lastRelativePTS: CMTime = .zero
            var frameError: Error?

            init(
                readerOut: AVAssetReaderTrackOutput,
                writerIn: AVAssetWriterInput,
                pbAdaptor: AVAssetWriterInputPixelBufferAdaptor?
            ) {
                self.readerOut = readerOut
                self.writerIn = writerIn
                self.pbAdaptor = pbAdaptor
            }
        }
        let vState = VideoPumpState(
            readerOut: videoReaderOutput,
            writerIn: videoWriterInput,
            pbAdaptor: adaptor
        )
        let localScaler = self.scaler

        // Concurrently pump video and audio inputs on dedicated serial queues so AVAssetWriter's
        // A/V interleave buffer NEVER stalls or deadlocks!
        try await ConcurrentAssetWriterPump.pumpVideoAndAudioConcurrently(
            videoInput: videoWriterInput,
            produceNextVideoFrame: {
                guard let sampleBuffer = vState.readerOut.copyNextSampleBuffer() else {
                    return false
                }
                let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                if vState.originVideoPTS == nil && rawPTS.isNumeric {
                    vState.originVideoPTS = rawPTS
                }
                let relativePTS = (rawPTS.isNumeric && vState.originVideoPTS != nil)
                    ? CMTimeSubtract(rawPTS, vState.originVideoPTS!)
                    : .zero
                vState.lastRelativePTS = relativePTS
                let ptsSeconds = max(0.0, CMTimeGetSeconds(relativePTS))

                if mustDecodeAndEncode, let pb = CMSampleBufferGetImageBuffer(sampleBuffer), let pbAdaptor = vState.pbAdaptor {
                    let interpolatedCrop = hasCrop
                        ? NormalizedCropRect.interpolate(keyframes: cropKeyframes, at: ptsSeconds, fallback: .fullFrame)
                        : .fullFrame
                    do {
                        let renderedPB = try localScaler.renderTransformedBuffer(
                            sourceBuffer: pb,
                            crop: interpolatedCrop,
                            outputWidth: outW,
                            outputHeight: outH,
                            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            useLanczosHighQuality: hasCrop
                        )
                        return pbAdaptor.append(renderedPB, withPresentationTime: relativePTS)
                    } catch {
                        vState.frameError = error
                        return false
                    }
                } else {
                    if let origin = vState.originVideoPTS,
                       CMTimeCompare(origin, .zero) != 0,
                       let retimed = Self.retimeSampleBuffer(sampleBuffer, newPTS: relativePTS) {
                        return vState.writerIn.append(retimed)
                    } else {
                        return vState.writerIn.append(sampleBuffer)
                    }
                }
            },
            audioInput: audioWriterInput,
            stereoAudio: stereoAudio
        )

        if let frameError = vState.frameError {
            writer.cancelWriting()
            throw frameError
        }

        let oneFrameCM = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        let videoEndPTS = CMTimeAdd(vState.lastRelativePTS, oneFrameCM)
        if videoEndPTS.isNumeric && videoEndPTS.seconds > 0 {
            writer.endSession(atSourceTime: videoEndPTS)
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }

        if writer.status == .failed {
            throw StudioMediaError.assetWriterInitializationFailed(writer.error?.localizedDescription ?? "MOV finalize failed.")
        }
    }

    // MARK: - Audio Encoding Helpers (`AAC 160 kbps`, `PCM 16-bit`, `PCM 24-bit`)

    public static func makeMasterAudioOutputSettings(
        format: MasterAudioFormat,
        sampleRate: MasterSampleRate
    ) -> [String: Any] {
        switch format {
        case .aac160k:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate.doubleValue,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160_000
            ]
        case .pcm16:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate.doubleValue,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        case .pcm24:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate.doubleValue,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        }
    }

    internal static func makeFloat32StereoAudioFormatDescription(sampleRate: Int) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var formatDesc: CMAudioFormatDescription?
        let descStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard descStatus == noErr, let valid = formatDesc else {
            throw StudioMediaError.assetWriterInitializationFailed("Failed to create CMAudioFormatDescription.")
        }
        return valid
    }

    internal static func makeStereoFloatSampleBufferChunk(
        payload: StereoFloatAudioPayload,
        audioFormatDesc: CMAudioFormatDescription,
        startFrame: Int,
        frameCount: Int,
        sampleRate: Int
    ) -> CMSampleBuffer? {
        guard frameCount > 0 else { return nil }
        let byteLength = frameCount * 2 * MemoryLayout<Float>.size

        var interleaved = [Float](repeating: 0.0, count: frameCount * 2)
        for f in 0..<frameCount {
            let idx = startFrame + f
            interleaved[f * 2] = max(-1.0, min(1.0, payload.left[idx]))
            interleaved[f * 2 + 1] = max(-1.0, min(1.0, payload.right[idx]))
        }

        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteLength,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteLength,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let block = blockBuffer else {
            return nil
        }

        interleaved.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                _ = CMBlockBufferReplaceDataBytes(
                    with: base,
                    blockBuffer: block,
                    offsetIntoDestination: 0,
                    dataLength: byteLength
                )
            }
        }

        var sampleBuffer: CMSampleBuffer?
        let pts = CMTime(value: Int64(startFrame), timescale: CMTimeScale(sampleRate))
        let sbStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: audioFormatDesc,
            sampleCount: frameCount,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        return sbStatus == noErr ? sampleBuffer : nil
    }

    public static func decodeAudioFileToStereoFloat(
        at fileURL: URL,
        targetSampleRate: MasterSampleRate
    ) async throws -> StereoFloatAudioPayload {
        let asset = AVURLAsset(url: fileURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let aTrack = audioTracks.first else {
            throw StudioMediaError.audioFileReadFailed("No audio track found in \(fileURL.lastPathComponent).")
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw StudioMediaError.audioFileReadFailed(error.localizedDescription)
        }

        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate.doubleValue,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: aTrack, outputSettings: outSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            throw StudioMediaError.audioFileReadFailed("Cannot attach audio reader output.")
        }
        reader.add(trackOutput)
        guard reader.startReading() else {
            throw StudioMediaError.audioFileReadFailed(reader.error?.localizedDescription ?? "Audio reader failed.")
        }
        return Self.drainStereoFloatReaderOutput(trackOutput, sampleRate: targetSampleRate)
    }

    private static func drainStereoFloatReaderOutput(
        _ output: AVAssetReaderTrackOutput,
        sampleRate: MasterSampleRate
    ) -> StereoFloatAudioPayload {
        var left: [Float] = []
        var right: [Float] = []

        while let sbuf = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sbuf) else { continue }
            let totalBytes = CMBlockBufferGetDataLength(block)
            let floatCount = totalBytes / MemoryLayout<Float>.size
            guard floatCount >= 2 else { continue }
            var interleaved = [Float](repeating: 0.0, count: floatCount)
            if CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: totalBytes, destination: &interleaved) == kCMBlockBufferNoErr {
                let frameCount = floatCount / 2
                left.reserveCapacity(left.count + frameCount)
                right.reserveCapacity(right.count + frameCount)
                for i in 0..<frameCount {
                    left.append(interleaved[i * 2])
                    right.append(interleaved[i * 2 + 1])
                }
            }
        }
        return StereoFloatAudioPayload(left: left, right: right, sampleRate: sampleRate)
    }

    private static func retimeSampleBuffer(_ sampleBuffer: CMSampleBuffer, newPTS: CMTime) -> CMSampleBuffer? {
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0 else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: newPTS,
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }

    private static func resolveUniqueTakeBaseName(
        prefix: String,
        inFolder folderURL: URL,
        overwriteExisting: Bool
    ) -> String {
        let sanitized = RecordingSaveOptions.sanitizeFileNamePrefix(prefix)
        let firstCandidate = folderURL.appendingPathComponent("\(sanitized).mov")
        if overwriteExisting || !FileManager.default.fileExists(atPath: firstCandidate.path) {
            return sanitized
        }
        var index = 2
        while index < 10_000 {
            let candidateName = String(format: "%@_%03d", sanitized, index)
            let url = folderURL.appendingPathComponent("\(candidateName).mov")
            if !FileManager.default.fileExists(atPath: url.path) {
                return candidateName
            }
            index += 1
        }
        return "\(sanitized)_\(UUID().uuidString.prefix(6))"
    }
}

// MARK: - Deadlock-Free Concurrent A/V Pull Pump for `AVAssetWriter` (`ConcurrentAssetWriterPump`)

internal enum ConcurrentAssetWriterPump {
    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        var isFinished: Bool {
            lock.withLock { finished }
        }

        func claimFinish() -> Bool {
            lock.withLock {
                if finished { return false }
                finished = true
                return true
            }
        }
    }

    private struct UncheckedSendable<Value>: @unchecked Sendable {
        let value: Value
    }

    static func pumpVideoAndAudioConcurrently(
        videoInput: AVAssetWriterInput,
        produceNextVideoFrame: @escaping @Sendable () -> Bool,
        audioInput: AVAssetWriterInput?,
        stereoAudio: StereoFloatAudioPayload?
    ) async throws {
        var preparedAudioDesc: CMAudioFormatDescription?
        if audioInput != nil, let stereoAudio, stereoAudio.frameCount > 0 {
            preparedAudioDesc = try TakeAssembler.makeFloat32StereoAudioFormatDescription(
                sampleRate: stereoAudio.sampleRate.rawValue
            )
        }
        let vInBox = UncheckedSendable(value: videoInput)
        let aInBox = UncheckedSendable(value: audioInput)
        let descBox = UncheckedSendable(value: preparedAudioDesc)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()

            // 1. Video track pull pump on dedicated serial queue
            group.enter()
            let videoQueue = DispatchQueue(label: "com.pashamac.iphonestudio.assetwriter.video")
            let videoGate = OnceGate()
            vInBox.value.requestMediaDataWhenReady(on: videoQueue) {
                if videoGate.isFinished { return }
                while vInBox.value.isReadyForMoreMediaData {
                    let keepGoing = produceNextVideoFrame()
                    if !keepGoing {
                        if videoGate.claimFinish() {
                            vInBox.value.markAsFinished()
                            group.leave()
                        }
                        return
                    }
                }
            }

            // 2. Audio track pull pump on independent dedicated serial queue
            if let aInput = aInBox.value,
               let stereoAudio,
               stereoAudio.frameCount > 0,
               let audioDesc = descBox.value {
                let singleAIn = UncheckedSendable(value: aInput)
                let singleDesc = UncheckedSendable(value: audioDesc)
                group.enter()
                let audioQueue = DispatchQueue(label: "com.pashamac.iphonestudio.assetwriter.audio")
                let audioGate = OnceGate()
                final class AudioCursorBox: @unchecked Sendable {
                    var cursor: Int = 0
                }
                let cursorBox = AudioCursorBox()
                let totalFrames = stereoAudio.frameCount
                let sr = stereoAudio.sampleRate.rawValue
                let chunkFrames = 4096

                singleAIn.value.requestMediaDataWhenReady(on: audioQueue) {
                    if audioGate.isFinished { return }
                    while singleAIn.value.isReadyForMoreMediaData {
                        if cursorBox.cursor >= totalFrames {
                            if audioGate.claimFinish() {
                                singleAIn.value.markAsFinished()
                                group.leave()
                            }
                            return
                        }
                        let count = min(chunkFrames, totalFrames - cursorBox.cursor)
                        guard let sbuf = TakeAssembler.makeStereoFloatSampleBufferChunk(
                            payload: stereoAudio,
                            audioFormatDesc: singleDesc.value,
                            startFrame: cursorBox.cursor,
                            frameCount: count,
                            sampleRate: sr
                        ) else {
                            if audioGate.claimFinish() {
                                singleAIn.value.markAsFinished()
                                group.leave()
                            }
                            return
                        }
                        let appended = singleAIn.value.append(sbuf)
                        cursorBox.cursor += count
                        if !appended {
                            if audioGate.claimFinish() {
                                singleAIn.value.markAsFinished()
                                group.leave()
                            }
                            return
                        }
                    }
                }
            } else if let aInput = aInBox.value {
                aInput.markAsFinished()
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                continuation.resume()
            }
        }
    }
}

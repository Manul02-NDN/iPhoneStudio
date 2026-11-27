import Foundation
import AVFoundation
import Photos
import StudioCore

// MARK: - Cross-Platform Photos Library Saver & Mac Editor Import Helper (`PhotosMediaService`)

public struct ImportedEditorVideoPackage: Equatable, Sendable {
    public var stagedVideoURL: URL
    public var projectModel: NLEProjectModel
    public var metrics: VideoTrackMetrics

    public init(
        stagedVideoURL: URL,
        projectModel: NLEProjectModel,
        metrics: VideoTrackMetrics
    ) {
        self.stagedVideoURL = stagedVideoURL
        self.projectModel = projectModel
        self.metrics = metrics
    }
}

public final class PhotosMediaService: @unchecked Sendable {
    /// Injectable saver closure (`(URL) async throws -> String`) enabling both real `PHPhotoLibrary`
    /// saves in production AND deterministic TCC-free automated verification in CLI tests.
    public typealias PhotoLibrarySaverClosure = @Sendable (URL) async throws -> String

    private let customSaver: PhotoLibrarySaverClosure?
    private let takeAssembler = TakeAssembler()

    public init(customSaver: PhotoLibrarySaverClosure? = nil) {
        self.customSaver = customSaver
    }

    /// Saves a finalized `.mov` video file into `PHPhotoLibrary`, returning the created `PHAsset.localIdentifier`.
    public func saveVideoToPhotoLibrary(at fileURL: URL) async throws -> String {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw StudioMediaError.photosSaveFailed("Video file does not exist at \(fileURL.path).")
        }

        if let customSaver {
            return try await customSaver(fileURL)
        }

        let authStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authStatus == .authorized || authStatus == .limited else {
            throw StudioMediaError.photosAuthorizationDenied
        }

        return try await withCheckedThrowingContinuation { continuation in
            var createdIdentifier: String?
            PHPhotoLibrary.shared().performChanges({
                if let req = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: fileURL) {
                    createdIdentifier = req.placeholderForCreatedAsset?.localIdentifier
                }
            }, completionHandler: { success, error in
                if success, let id = createdIdentifier {
                    continuation.resume(returning: id)
                } else {
                    let msg = error?.localizedDescription ?? "PHPhotoLibrary performChanges failed."
                    continuation.resume(throwing: StudioMediaError.photosSaveFailed(msg))
                }
            })
        }
    }

    /// Complete iPhone Gallery workflow (Section 5.4 & Section 5.6):
    /// - Standalone mode (`macMixedAudioURL == nil`): saves original iPhone `.mov` directly to Photos.
    /// - Connected Mac Mixer mode (`macMixedAudioURL != nil`): muxes original iPhone video + finished stereo audio
    ///   received from Mac over Wi-Fi into a final `.mov`, saves to `PHPhotoLibrary`, and returns `CompletedTakeRecord`.
    public func finalizeAndSaveTakeToIPhonePhotos(
        iPhoneVideoURL: URL,
        macMixedAudioURL: URL?,
        workingDirectoryURL: URL,
        takePrefix: String = "StudioTake",
        captureParameters: CaptureParameters,
        cropKeyframes: [CropKeyframe] = [],
        audioFormat: MasterAudioFormat = .aac160k,
        sampleRate: MasterSampleRate = .hz48000,
        compactH264AACMode: Bool = false
    ) async throws -> CompletedTakeRecord {
        try FileManager.default.createDirectory(at: workingDirectoryURL, withIntermediateDirectories: true)
        let cleanPrefix = RecordingSaveOptions.sanitizeFileNamePrefix(takePrefix)
        let muxedURL = workingDirectoryURL.appendingPathComponent("\(cleanPrefix)_GalleryFinal.mov")

        var record: CompletedTakeRecord
        if macMixedAudioURL != nil || cropKeyframes.contains(where: \.crop.isCropped) || compactH264AACMode {
            record = try await takeAssembler.muxIPhoneVideoWithAudioFile(
                iPhoneVideoURL: iPhoneVideoURL,
                audioFileURL: macMixedAudioURL,
                destinationMOVURL: muxedURL,
                captureParameters: captureParameters,
                cropKeyframes: cropKeyframes,
                audioFormat: audioFormat,
                sampleRate: sampleRate,
                compactH264AACMode: compactH264AACMode
            )
        } else {
            if iPhoneVideoURL != muxedURL {
                try? FileManager.default.removeItem(at: muxedURL)
                try FileManager.default.copyItem(at: iPhoneVideoURL, to: muxedURL)
            }
            let metrics = try await TakeAssembler.measureVideoTrackMetrics(at: muxedURL)
            record = CompletedTakeRecord(
                displayName: muxedURL.lastPathComponent,
                outputFileURLPath: muxedURL.path,
                fullFrameFileURLPath: nil,
                stemFilePaths: [],
                resolutionWidth: metrics.width,
                resolutionHeight: metrics.height,
                fps: metrics.fps,
                videoCodec: captureParameters.codec,
                audioFormat: audioFormat,
                sampleRate: sampleRate,
                durationSeconds: metrics.durationSeconds,
                measuredVideoAverageBitrateMbps: metrics.averageBitrateMbps,
                savedToIPhonePhotosAssetID: nil
            )
        }

        let assetID = try await saveVideoToPhotoLibrary(at: URL(fileURLWithPath: record.outputFileURLPath))
        record.savedToIPhonePhotosAssetID = assetID
        return record
    }

    /// Exports a `PHAsset` video from `PHPhotoLibrary` to a local staging URL for transfer/editing on Mac.
    public func exportPHAssetVideoToFile(
        asset: PHAsset,
        destinationURL: URL
    ) async throws -> URL {
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let avAsset: AVAsset = try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { loadedAsset, _, info in
                if let loadedAsset {
                    continuation.resume(returning: loadedAsset)
                } else {
                    let errMsg = (info?[PHImageErrorKey] as? Error)?.localizedDescription ?? "Unable to load PHAsset video."
                    continuation.resume(throwing: StudioMediaError.photosSaveFailed(errMsg))
                }
            }
        }

        if let urlAsset = avAsset as? AVURLAsset {
            try FileManager.default.copyItem(at: urlAsset.url, to: destinationURL)
            return destinationURL
        }

        guard let exportSession = AVAssetExportSession(asset: avAsset, presetName: AVAssetExportPresetPassthrough) else {
            throw StudioMediaError.photosSaveFailed("Failed to create passthrough export session.")
        }
        try await exportSession.export(to: destinationURL, as: .mov)
        return destinationURL
    }

    /// Stages an imported video file (from iPhone Photos transfer or local disk) and builds a ready-to-edit `NLEProjectModel`.
    public func prepareImportedVideoForMacEditing(
        sourceVideoURL: URL,
        stagingDirectoryURL: URL,
        companionStems: [TakeStemDescriptor] = []
    ) async throws -> ImportedEditorVideoPackage {
        try FileManager.default.createDirectory(at: stagingDirectoryURL, withIntermediateDirectories: true)
        let stagedURL: URL
        if sourceVideoURL.deletingLastPathComponent().standardizedFileURL == stagingDirectoryURL.standardizedFileURL {
            stagedURL = sourceVideoURL
        } else {
            let dest = stagingDirectoryURL.appendingPathComponent(sourceVideoURL.lastPathComponent)
            if dest != sourceVideoURL {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: sourceVideoURL, to: dest)
            }
            stagedURL = dest
        }

        let metrics = try await TakeAssembler.measureVideoTrackMetrics(at: stagedURL)
        let asset = AVURLAsset(url: stagedURL)
        let audioTracksInMOV = (try? await asset.loadTracks(withMediaType: .audio)) ?? []

        var nleTracks: [NLEAudioTrackModel] = []
        if !companionStems.isEmpty {
            for stem in companionStems {
                nleTracks.append(
                    NLEAudioTrackModel(
                        title: stem.sourceName,
                        filePath: stem.filePath,
                        isEmbeddedVideoAudio: false
                    )
                )
            }
        } else if !audioTracksInMOV.isEmpty {
            nleTracks.append(
                NLEAudioTrackModel(
                    title: "Camera / Mix Audio",
                    filePath: stagedURL.path,
                    isEmbeddedVideoAudio: true
                )
            )
        }

        let model = NLEProjectModel(
            sourceVideoPath: stagedURL.path,
            originalDurationSeconds: metrics.durationSeconds,
            audioTracks: nleTracks
        )
        return ImportedEditorVideoPackage(
            stagedVideoURL: stagedURL,
            projectModel: model,
            metrics: metrics
        )
    }
}

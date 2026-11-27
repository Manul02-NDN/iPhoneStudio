import Foundation
import StudioCore
import StudioLANVid

public enum StudioMediaConstants {
    public static let stemSampleRateHz: Double = 48_000.0
    public static let stemBitDepth: Int = 24
    public static let minDelayMilliseconds: Int = -150
    public static let maxDelayMilliseconds: Int = 150
    public static let delayReferenceBaselineMilliseconds: Int = 150
}

public enum StudioMediaError: Error, LocalizedError, Equatable, Sendable {
    case pixelBufferAllocationFailed
    case compressionSessionCreationFailed(OSStatus)
    case compressionEncodeFailed(OSStatus)
    case decompressionSessionCreationFailed(OSStatus)
    case decompressionDecodeFailed(OSStatus)
    case missingFormatDescription
    case assetWriterInitializationFailed(String)
    case assetReaderInitializationFailed(String)
    case noVideoTrackFound
    case recorderInvalidState(String)
    case photosAuthorizationDenied
    case photosSaveFailed(String)
    case audioFileWriteFailed(String)
    case audioFileReadFailed(String)
    case audioEngineRenderFailed(String)
    case audioUnitInstantiationFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .pixelBufferAllocationFailed:
            return "Failed to allocate SDR Rec.709 CVPixelBuffer."
        case .compressionSessionCreationFailed(let status):
            return "Failed to create VideoToolbox compression session (OSStatus \(status))."
        case .compressionEncodeFailed(let status):
            return "VideoToolbox frame encoding failed (OSStatus \(status))."
        case .decompressionSessionCreationFailed(let status):
            return "Failed to create VideoToolbox decompression session (OSStatus \(status))."
        case .decompressionDecodeFailed(let status):
            return "VideoToolbox frame decoding failed (OSStatus \(status))."
        case .missingFormatDescription:
            return "Missing H.264/HEVC parameter sets for format description."
        case .assetWriterInitializationFailed(let reason):
            return "Failed to initialize AVAssetWriter: \(reason)"
        case .assetReaderInitializationFailed(let reason):
            return "Failed to initialize AVAssetReader: \(reason)"
        case .noVideoTrackFound:
            return "Source media contains no video track."
        case .recorderInvalidState(let reason):
            return "Invalid recorder lifecycle state: \(reason)"
        case .photosAuthorizationDenied:
            return "Photos library access was denied."
        case .photosSaveFailed(let reason):
            return "Failed to save video to Photos: \(reason)"
        case .audioFileWriteFailed(let reason):
            return "Failed to write audio file: \(reason)"
        case .audioFileReadFailed(let reason):
            return "Failed to read audio file: \(reason)"
        case .audioEngineRenderFailed(let reason):
            return "Audio engine rendering failed: \(reason)"
        case .audioUnitInstantiationFailed(let reason):
            return "Failed to instantiate Audio Unit effect: \(reason)"
        case .cancelled:
            return "Media operation was cancelled."
        }
    }
}

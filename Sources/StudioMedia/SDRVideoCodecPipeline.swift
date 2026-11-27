import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers
import VideoToolbox
import StudioCore
import StudioLANVid

// MARK: - Dedicated SDR Rec.709 Color Pipeline (`SDRRec709Pipeline`)

public enum SDRRec709Pipeline {
    /// Explicit ITU-R BT.709 SDR color dictionary for `AVAssetWriterInput` (`AVVideoColorPropertiesKey`).
    public static var avVideoColorProperties: [String: Any] {
        [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
    }

    /// Stamps explicit ITU-R BT.709-2 SDR color attachments onto a `CVPixelBuffer`.
    public static func applyRec709Attachments(to pixelBuffer: CVPixelBuffer) {
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            .shouldPropagate
        )
    }

    /// Verifies that a `CVPixelBuffer` carries ITU-R BT.709 SDR primaries, transfer function, and YCbCr matrix.
    public static func hasRec709Attachments(_ pixelBuffer: CVPixelBuffer) -> Bool {
        guard let primariesObj = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, nil),
              let transferObj = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil),
              let matrixObj = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) else {
            return false
        }
        let primaries = (primariesObj as? String) ?? ""
        let transfer = (transferObj as? String) ?? ""
        let matrix = (matrixObj as? String) ?? ""
        return primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
            && transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
            && matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    }

    /// Verifies that a `CMFormatDescription` carries ITU-R BT.709 color tags (or non-HDR Rec.709 extensions).
    public static func formatDescriptionHasRec709(_ formatDescription: CMFormatDescription) -> Bool {
        guard let exts = CMFormatDescriptionGetExtensions(formatDescription) as? [String: Any] else {
            return false
        }
        let primaries = exts[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
        let transfer = exts[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        let matrix = exts[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        return primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
            && transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
            && matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    }

    /// Configures a `VTCompressionSession` with explicit Rec.709 SDR color properties.
    public static func configureCompressionSessionRec709(_ session: VTCompressionSession) {
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_ColorPrimaries,
            value: kCVImageBufferColorPrimaries_ITU_R_709_2
        )
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_TransferFunction,
            value: kCVImageBufferTransferFunction_ITU_R_709_2
        )
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_YCbCrMatrix,
            value: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        )
    }

    /// Allocates an IOSurface-backed SDR Rec.709 `CVPixelBuffer` (`420v` by default).
    public static func makeRec709PixelBuffer(
        width: Int,
        height: Int,
        pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ) throws -> CVPixelBuffer {
        let attrs: [String: Any] = [
            kCVPixelBufferWidthKey as String: max(2, width),
            kCVPixelBufferHeightKey as String: max(2, height),
            kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            max(2, width),
            max(2, height),
            pixelFormat,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let buffer = pb else {
            throw StudioMediaError.pixelBufferAllocationFailed
        }
        applyRec709Attachments(to: buffer)
        return buffer
    }

    /// Generates a deterministic moving-pattern SDR Rec.709 `420v` `CVPixelBuffer` with rich spatial detail & motion.
    public static func makeSyntheticMovingRec709Frame(
        width: Int,
        height: Int,
        frameIndex: Int
    ) throws -> CVPixelBuffer {
        let pb = try makeRec709PixelBuffer(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let w = CVPixelBufferGetWidthOfPlane(pb, 0)
        let h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)?.assumingMemoryBound(to: UInt8.self) {
            let barX = (frameIndex * 23) % max(1, w)
            let barW = max(36, w / 10)
            let bar2X = (w - 1 - ((frameIndex * 31) % max(1, w)))
            let panX = frameIndex * 6
            let panY = frameIndex * 3
            for row in 0..<h {
                let rowPtr = yBase + row * yStride
                let baseLuma = 28 + ((row * 140) / max(1, h))
                let gridRow = (row + panY) >> 6
                var col = 0
                while col + 64 <= w {
                    let gridCol = (col + panX) >> 6
                    let mod = ((gridCol &* 19) ^ (gridRow &* 31)) & 0x2F
                    memset(rowPtr + col, Int32(min(220, baseLuma + mod)), 64)
                    col += 64
                }
                while col < w {
                    rowPtr[col] = UInt8(min(220, baseLuma))
                    col += 1
                }
                let endCol = min(w, barX + barW)
                if endCol > barX {
                    memset(rowPtr + barX, 232, endCol - barX)
                }
                let b2Start = max(0, min(w - 1, bar2X - barW / 2))
                let b2End = min(w, b2Start + barW / 2)
                if b2End > b2Start {
                    memset(rowPtr + b2Start, 184, b2End - b2Start)
                }
            }
        }

        let uvW = CVPixelBufferGetWidthOfPlane(pb, 1)
        let uvH = CVPixelBufferGetHeightOfPlane(pb, 1)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)?.assumingMemoryBound(to: UInt8.self) {
            let cbBase = UInt8(96 + ((frameIndex * 5) % 64))
            let crBase = UInt8(160 - ((frameIndex * 3) % 64))
            var pattern: [UInt8] = [cbBase, crBase, cbBase, crBase]
            let rowByteCount = uvW * 2
            for row in 0..<uvH {
                let rowPtr = uvBase + row * uvStride
                memset_pattern4(rowPtr, &pattern, rowByteCount)
            }
        }
        return pb
    }

    /// Generates a crisp 4-quadrant SDR Rec.709 `32BGRA` or `420v` frame for visual crop/pan verification:
    /// - Top-Left `(x < 0.5, y < 0.5)`: Pure Studio Red `(R=230, G=30, B=30)`
    /// - Top-Right `(x >= 0.5, y < 0.5)`: Pure Studio Green `(R=30, G=220, B=40)`
    /// - Bottom-Left `(x < 0.5, y >= 0.5)`: Pure Studio Blue `(R=35, G=70, B=235)`
    /// - Bottom-Right `(x >= 0.5, y >= 0.5)`: Bright Studio Yellow `(R=235, G=220, B=30)`
    public static func makeColorQuadrantRec709Frame(
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        let bgra = try makeRec709PixelBuffer(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_32BGRA
        )
        CVPixelBufferLockBaseAddress(bgra, [])
        defer { CVPixelBufferUnlockBaseAddress(bgra, []) }

        let w = CVPixelBufferGetWidth(bgra)
        let h = CVPixelBufferGetHeight(bgra)
        let stride = CVPixelBufferGetBytesPerRow(bgra)
        guard let base = CVPixelBufferGetBaseAddress(bgra)?.assumingMemoryBound(to: UInt8.self) else {
            return bgra
        }

        let midX = w / 2
        let midY = h / 2
        for row in 0..<h {
            let isTop = row < midY
            let rowPtr = base + row * stride
            for col in 0..<w {
                let isLeft = col < midX
                // Subtle spatial micro-texture (+/- 12 code values) ensures hardware H.264/HEVC encodes real texture
                // bits rather than zero-bit SKIP blocks while keeping each quadrant unmistakably pure R/G/B/Y!
                let tex = UInt8(((row * 7 + col * 13) & 0x0F))
                let r: UInt8
                let g: UInt8
                let b: UInt8
                switch (isTop, isLeft) {
                case (true, true):   (r, g, b) = (225 + tex, 22, 22)           // Top-Left: Red
                case (true, false):  (r, g, b) = (22, 215 + tex, 30)           // Top-Right: Green
                case (false, true):  (r, g, b) = (28, 60, 225 + tex)           // Bottom-Left: Blue
                case (false, false): (r, g, b) = (225 + tex, 212 + tex, 24)    // Bottom-Right: Yellow
                }
                let px = rowPtr + col * 4
                px[0] = b
                px[1] = g
                px[2] = r
                px[3] = 255
            }
        }
        return bgra
    }

    /// Samples an `(R, G, B)` color tuple in `0...255` at top-left normalized `(normalizedX, normalizedY)` from any `CVPixelBuffer`.
    public static func sampleRGBPixel(
        in pixelBuffer: CVPixelBuffer,
        normalizedX: Double,
        normalizedY: Double,
        ciContext: CIContext? = nil
    ) -> (r: Int, g: Int, b: Int) {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let clampedX = min(max(0.0, normalizedX), 0.999)
        let clampedY = min(max(0.0, normalizedY), 0.999)
        let pxX = min(w - 1, max(0, Int(clampedX * Double(w))))
        let pxYTop = min(h - 1, max(0, Int(clampedY * Double(h))))

        let ctx = ciContext ?? PixelBufferScaler.makeDefaultRec709CIContext()
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        // Convert top-left pxYTop into CoreImage bottom-left Y
        let ciY = Double(h - 1 - pxYTop)
        var rgba = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        ctx.render(
            ciImage,
            toBitmap: &rgba,
            rowBytes: 4,
            bounds: CGRect(x: Double(pxX), y: ciY, width: 1.0, height: 1.0),
            format: .RGBA8,
            colorSpace: colorSpace
        )
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }
}

// MARK: - Metal-Accelerated SDR Rec.709 Scaler, Rotator & Animated Crop Renderer (`PixelBufferScaler`)

public final class PixelBufferScaler: @unchecked Sendable {
    private struct PoolKey: Hashable {
        let width: Int
        let height: Int
        let pixelFormat: OSType
    }

    private let ciContext: CIContext
    private let rec709ColorSpace: CGColorSpace
    private let lock = NSLock()
    private var poolCache: [PoolKey: CVPixelBufferPool] = [:]
    private let vtTransferLock = NSLock()
    private var vtTransferSession: VTPixelTransferSession?

    public private(set) var hardwareTransferCount: UInt64 = 0
    public private(set) var pooledBufferAllocationCount: UInt64 = 0

    public init() {
        let cs = CGColorSpace(name: CGColorSpace.itur_709)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        self.rec709ColorSpace = cs
        self.ciContext = Self.makeDefaultRec709CIContext(colorSpace: cs)

        var createdSession: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &createdSession) == noErr,
           let vtSession = createdSession {
            VTSessionSetProperty(vtSession, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal)
            VTSessionSetProperty(vtSession, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(vtSession, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(vtSession, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(vtSession, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            self.vtTransferSession = vtSession
        }
    }

    deinit {
        if let vtSession = vtTransferSession {
            VTPixelTransferSessionInvalidate(vtSession)
            vtTransferSession = nil
        }
    }

    public static func makeDefaultRec709CIContext(colorSpace: CGColorSpace? = nil) -> CIContext {
        let cs = colorSpace
            ?? CGColorSpace(name: CGColorSpace.itur_709)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let options: [CIContextOption: Any] = [
            .workingColorSpace: cs,
            .outputColorSpace: cs,
            .cacheIntermediates: false,
            .highQualityDownsample: true
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }

    /// Scales, crops (`NormalizedCropRect` with top-left origin), and optionally applies digital `zoomFactor`
    /// and Portrait/Landscape aspect framing, outputting a pooled Rec.709 `CVPixelBuffer` of exact `(outputWidth, outputHeight)`.
    public func renderTransformedBuffer(
        sourceBuffer: CVPixelBuffer,
        crop: NormalizedCropRect = .fullFrame,
        additionalCenterZoom: Double = 1.0,
        outputWidth: Int,
        outputHeight: Int,
        pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        useLanczosHighQuality: Bool = false
    ) throws -> CVPixelBuffer {
        let targetW = max(2, outputWidth & ~1)
        let targetH = max(2, outputHeight & ~1)
        let srcW = CVPixelBufferGetWidth(sourceBuffer)
        let srcH = CVPixelBufferGetHeight(sourceBuffer)

        var effectiveCrop = crop
        if additionalCenterZoom > 1.001 {
            effectiveCrop = effectiveCrop.zoomIn(around: effectiveCrop.center, factor: additionalCenterZoom)
        }

        // Fast zero-copy path if dimensions, format, and full-frame match
        if !effectiveCrop.isCropped
            && srcW == targetW
            && srcH == targetH
            && CVPixelBufferGetPixelFormatType(sourceBuffer) == pixelFormat {
            SDRRec709Pipeline.applyRec709Attachments(to: sourceBuffer)
            return sourceBuffer
        }

        let dstBuffer = try allocatePooledBuffer(width: targetW, height: targetH, pixelFormat: pixelFormat)

        // Ultra-fast hardware VTPixelTransferSession path when full-frame, unzoomed, and aspect ratios match!
        let srcAspect = Double(srcW) / Double(max(1, srcH))
        let dstAspect = Double(targetW) / Double(max(1, targetH))
        if !useLanczosHighQuality,
           crop == .fullFrame,
           !effectiveCrop.isCropped,
           additionalCenterZoom <= 1.001,
           abs(srcAspect - dstAspect) <= 0.015 {
            let transferredInHardware: Bool = vtTransferLock.withLock {
                guard let vtSession = vtTransferSession else { return false }
                if VTPixelTransferSessionTransferImage(vtSession, from: sourceBuffer, to: dstBuffer) == noErr {
                    hardwareTransferCount &+= 1
                    return true
                }
                return false
            }
            if transferredInHardware {
                SDRRec709Pipeline.applyRec709Attachments(to: dstBuffer)
                return dstBuffer
            }
        }

        var image = CIImage(cvPixelBuffer: sourceBuffer)
        let extent = image.extent

        // 1. Apply aspect-locked NormalizedCropRect (converting top-left normalized Y to CIImage bottom-left Y!)
        if effectiveCrop.isCropped {
            let cw = max(2.0, effectiveCrop.width * extent.width)
            let ch = max(2.0, effectiveCrop.height * extent.height)
            let cx = extent.origin.x + effectiveCrop.x * extent.width
            let cy = extent.origin.y + (1.0 - effectiveCrop.y - effectiveCrop.height) * extent.height
            let ciCropRect = CGRect(x: cx, y: cy, width: cw, height: ch).intersection(extent)

            if let cropFilter = CIFilter(name: "CICrop") {
                cropFilter.setValue(image, forKey: kCIInputImageKey)
                cropFilter.setValue(CIVector(cgRect: ciCropRect), forKey: "inputRectangle")
                if let croppedOut = cropFilter.outputImage {
                    image = croppedOut
                } else {
                    image = image.cropped(to: ciCropRect)
                }
            } else {
                image = image.cropped(to: ciCropRect)
            }
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
        }

        // 2. Center-crop if source aspect ratio differs from target orientation (e.g., 16:9 sensor -> 9:16 portrait)
        let curExtent = image.extent
        let curAspect = curExtent.width / max(1.0, curExtent.height)
        if abs(curAspect - dstAspect) > 0.01 {
            let fitRect: CGRect
            if curAspect > dstAspect {
                let newW = curExtent.height * dstAspect
                let offsetX = (curExtent.width - newW) * 0.5
                fitRect = CGRect(x: curExtent.origin.x + offsetX, y: curExtent.origin.y, width: newW, height: curExtent.height)
            } else {
                let newH = curExtent.width / dstAspect
                let offsetY = (curExtent.height - newH) * 0.5
                fitRect = CGRect(x: curExtent.origin.x, y: curExtent.origin.y + offsetY, width: curExtent.width, height: newH)
            }
            image = image.cropped(to: fitRect)
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
        }

        // 3. Scale cleanly to exact (targetW, targetH)
        let preScaleExtent = image.extent
        let sx = Double(targetW) / max(1.0, preScaleExtent.width)
        let sy = Double(targetH) / max(1.0, preScaleExtent.height)

        if useLanczosHighQuality, let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            // Pass finite-extent image to CILanczosScaleTransform, then clamp & crop exact target bounds
            lanczos.setValue(image, forKey: kCIInputImageKey)
            lanczos.setValue(sy, forKey: kCIInputScaleKey)
            lanczos.setValue(sx / max(1e-6, sy), forKey: kCIInputAspectRatioKey)
            if let scaled = lanczos.outputImage {
                let shifted = scaled.transformed(
                    by: CGAffineTransform(translationX: -scaled.extent.origin.x, y: -scaled.extent.origin.y)
                )
                image = shifted
                    .clampedToExtent()
                    .cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            } else {
                image = image
                    .clampedToExtent()
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                    .cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            }
        } else {
            image = image
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        }

        ciContext.render(
            image,
            to: dstBuffer,
            bounds: CGRect(x: 0, y: 0, width: targetW, height: targetH),
            colorSpace: rec709ColorSpace
        )
        SDRRec709Pipeline.applyRec709Attachments(to: dstBuffer)
        return dstBuffer
    }

    public func allocatePooledBuffer(
        width: Int,
        height: Int,
        pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ) throws -> CVPixelBuffer {
        let safeW = max(2, width & ~1)
        let safeH = max(2, height & ~1)
        let key = PoolKey(width: safeW, height: safeH, pixelFormat: pixelFormat)
        let pool: CVPixelBufferPool? = lock.withLock {
            if let cached = poolCache[key] {
                return cached
            }
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 6
            ]
            let pixelAttrs: [String: Any] = [
                kCVPixelBufferWidthKey as String: safeW,
                kCVPixelBufferHeightKey as String: safeH,
                kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                poolAttrs as CFDictionary,
                pixelAttrs as CFDictionary,
                &created
            )
            if let created {
                poolCache[key] = created
            }
            return created
        }

        if let pool {
            var pb: CVPixelBuffer?
            if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess,
               let valid = pb {
                lock.withLock { pooledBufferAllocationCount &+= 1 }
                SDRRec709Pipeline.applyRec709Attachments(to: valid)
                return valid
            }
        }
        return try SDRRec709Pipeline.makeRec709PixelBuffer(width: safeW, height: safeH, pixelFormat: pixelFormat)
    }
}

// MARK: - AVCC/HVCC <-> Annex-B Elementary Stream Converter (`AnnexBFormatConverter`)

public enum AnnexBFormatConverter {
    private static let startCode4 = Data([0x00, 0x00, 0x00, 0x01])

    /// Converts an encoded `CMSampleBuffer` from `VTCompressionSession` into an Annex-B byte buffer,
    /// prepending SPS/PPS (H.264) or VPS/SPS/PPS (HEVC) on every keyframe.
    public static func sampleBufferToAnnexB(
        _ sampleBuffer: CMSampleBuffer,
        codec: VideoCodecOption
    ) -> (annexB: Data, isKeyframe: Bool, pts90kHz: UInt64)? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return nil
        }

        let isKeyframe = Self.isSampleBufferKeyframe(sampleBuffer)
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsSeconds = pts.isNumeric ? max(0.0, CMTimeGetSeconds(pts)) : 0.0
        let pts90kHz = UInt64((ptsSeconds * 90_000.0).rounded())

        var annexB = Data()
        var nalHeaderLength: Int32 = 4

        if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if codec == .hevc {
                var paramCount: Int = 0
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: 0,
                    parameterSetPointerOut: nil,
                    parameterSetSizeOut: nil,
                    parameterSetCountOut: &paramCount,
                    nalUnitHeaderLengthOut: &nalHeaderLength
                )
                if isKeyframe && paramCount > 0 {
                    for idx in 0..<paramCount {
                        var ptr: UnsafePointer<UInt8>?
                        var size: Int = 0
                        let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                            formatDesc,
                            parameterSetIndex: idx,
                            parameterSetPointerOut: &ptr,
                            parameterSetSizeOut: &size,
                            parameterSetCountOut: nil,
                            nalUnitHeaderLengthOut: nil
                        )
                        if status == noErr, let ptr, size > 0 {
                            annexB.append(startCode4)
                            annexB.append(ptr, count: size)
                        }
                    }
                }
            } else {
                var paramCount: Int = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: 0,
                    parameterSetPointerOut: nil,
                    parameterSetSizeOut: nil,
                    parameterSetCountOut: &paramCount,
                    nalUnitHeaderLengthOut: &nalHeaderLength
                )
                if isKeyframe && paramCount > 0 {
                    for idx in 0..<paramCount {
                        var ptr: UnsafePointer<UInt8>?
                        var size: Int = 0
                        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                            formatDesc,
                            parameterSetIndex: idx,
                            parameterSetPointerOut: &ptr,
                            parameterSetSizeOut: &size,
                            parameterSetCountOut: nil,
                            nalUnitHeaderLengthOut: nil
                        )
                        if status == noErr, let ptr, size > 0 {
                            annexB.append(startCode4)
                            annexB.append(ptr, count: size)
                        }
                    }
                }
            }
        }

        let headerBytes = max(1, min(4, Int(nalHeaderLength)))
        var totalLength: Int = 0
        var rawPtr: UnsafeMutablePointer<CChar>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &rawPtr
        )

        if status == kCMBlockBufferNoErr, let rawPtr, totalLength > 0 {
            let bytes = UnsafeRawPointer(rawPtr).assumingMemoryBound(to: UInt8.self)
            var offset = 0
            while offset + headerBytes <= totalLength {
                var nalLen = 0
                for b in 0..<headerBytes {
                    nalLen = (nalLen << 8) | Int(bytes[offset + b])
                }
                offset += headerBytes
                guard nalLen > 0, offset + nalLen <= totalLength else { break }
                annexB.append(startCode4)
                annexB.append(bytes + offset, count: nalLen)
                offset += nalLen
            }
        } else {
            // Non-contiguous CMBlockBuffer fallback
            let total = CMBlockBufferGetDataLength(dataBuffer)
            var contiguous = [UInt8](repeating: 0, count: total)
            if total > 0, CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: total, destination: &contiguous) == kCMBlockBufferNoErr {
                var offset = 0
                while offset + headerBytes <= total {
                    var nalLen = 0
                    for b in 0..<headerBytes {
                        nalLen = (nalLen << 8) | Int(contiguous[offset + b])
                    }
                    offset += headerBytes
                    guard nalLen > 0, offset + nalLen <= total else { break }
                    annexB.append(startCode4)
                    annexB.append(contentsOf: contiguous[offset..<(offset + nalLen)])
                    offset += nalLen
                }
            }
        }

        guard !annexB.isEmpty else { return nil }
        return (annexB, isKeyframe, pts90kHz)
    }

    public static func isSampleBufferKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            return !notSync
        }
        return true
    }

    /// Splits an Annex-B byte buffer into individual NAL unit payloads (stripping `00 00 00 01` and `00 00 01` start codes).
    public static func splitAnnexBNALUnits(_ annexB: Data) -> [Data] {
        let count = annexB.count
        guard count >= 4 else { return [] }

        var nals: [Data] = []
        annexB.withUnsafeBytes { rawBuf in
            guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            var startOffsets: [(nalBodyStart: Int, startCodeBegin: Int)] = []

            var i = 0
            while i + 2 < count {
                if bytes[i] == 0x00 && bytes[i + 1] == 0x00 {
                    if bytes[i + 2] == 0x01 {
                        let codeBegin = (i > 0 && bytes[i - 1] == 0x00) ? (i - 1) : i
                        let bodyStart = i + 3
                        if bodyStart < count {
                            startOffsets.append((bodyStart, codeBegin))
                        }
                        i += 3
                        continue
                    } else if i + 3 < count && bytes[i + 2] == 0x00 && bytes[i + 3] == 0x01 {
                        let codeBegin = i
                        let bodyStart = i + 4
                        if bodyStart < count {
                            startOffsets.append((bodyStart, codeBegin))
                        }
                        i += 4
                        continue
                    }
                }
                i += 1
            }

            for idx in 0..<startOffsets.count {
                let bodyStart = startOffsets[idx].nalBodyStart
                let bodyEnd = (idx + 1 < startOffsets.count) ? startOffsets[idx + 1].startCodeBegin : count
                if bodyEnd > bodyStart {
                    nals.append(Data(bytes: bytes + bodyStart, count: bodyEnd - bodyStart))
                }
            }
        }
        return nals
    }

    /// Extracts parameter sets (`VPS`/`SPS`/`PPS`) and builds 4-byte length-prefixed AVCC/HVCC VCL data.
    public static func parseAnnexBAccessUnit(
        _ annexB: Data,
        codec: VideoCodecOption
    ) -> (parameterSets: [Data], lengthPrefixedVCL: Data) {
        let nals = splitAnnexBNALUnits(annexB)
        var vps: Data?
        var sps: Data?
        var pps: Data?
        var avccData = Data()

        for nal in nals where !nal.isEmpty {
            if codec == .hevc {
                let nalType = (nal[nal.startIndex] >> 1) & 0x3F
                switch nalType {
                case 32:
                    vps = nal
                case 33:
                    sps = nal
                case 34:
                    pps = nal
                case 35:
                    // Skip AUD
                    continue
                default:
                    var beLen = UInt32(nal.count).bigEndian
                    withUnsafeBytes(of: &beLen) { avccData.append(contentsOf: $0) }
                    avccData.append(nal)
                }
            } else {
                let nalType = nal[nal.startIndex] & 0x1F
                switch nalType {
                case 7:
                    sps = nal
                case 8:
                    pps = nal
                case 9:
                    // Skip AUD
                    continue
                default:
                    var beLen = UInt32(nal.count).bigEndian
                    withUnsafeBytes(of: &beLen) { avccData.append(contentsOf: $0) }
                    avccData.append(nal)
                }
            }
        }

        var params: [Data] = []
        if codec == .hevc {
            if let vps, let sps, let pps {
                params = [vps, sps, pps]
            }
        } else {
            if let sps, let pps {
                params = [sps, pps]
            }
        }
        return (params, avccData)
    }

    public static func createVideoFormatDescription(
        from parameterSets: [Data],
        codec: VideoCodecOption
    ) throws -> CMVideoFormatDescription {
        let count = parameterSets.count
        guard (codec == .hevc && count >= 3) || (codec != .hevc && count >= 2) else {
            throw StudioMediaError.missingFormatDescription
        }

        // Hold stable contiguous byte buffers during C pointer array call
        let byteArrays = parameterSets.map { [UInt8]($0) }
        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        pointers.reserveCapacity(count)
        sizes.reserveCapacity(count)

        var formatDesc: CMFormatDescription?
        let status: OSStatus = byteArrays.withUnsafeBufferPointers { buffers in
            for buf in buffers {
                if let base = buf.baseAddress {
                    pointers.append(base)
                    sizes.append(buf.count)
                }
            }
            if codec == .hevc {
                return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: pointers.count,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    extensions: Self.rec709FormatExtensions as CFDictionary,
                    formatDescriptionOut: &formatDesc
                )
            } else {
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: pointers.count,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &formatDesc
                )
            }
        }

        guard status == noErr, let valid = formatDesc else {
            throw StudioMediaError.decompressionSessionCreationFailed(status)
        }
        return valid
    }

    private static var rec709FormatExtensions: [CFString: Any] {
        [
            kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
    }
}

private extension Array where Element == [UInt8] {
    func withUnsafeBufferPointers<R>(_ body: ([UnsafeBufferPointer<UInt8>]) -> R) -> R {
        var collected: [UnsafeBufferPointer<UInt8>] = []
        collected.reserveCapacity(count)
        func recurse(_ index: Int) -> R {
            if index == count {
                return body(collected)
            }
            return self[index].withUnsafeBufferPointer { buf in
                collected.append(buf)
                return recurse(index + 1)
            }
        }
        return recurse(0)
    }
}

// MARK: - JPEG Warmup & Prolonged Signal-Loss Fallback Codec (`JPEGPreviewCodec`)

public final class JPEGPreviewCodec: @unchecked Sendable {
    private let ciContext: CIContext
    private let colorSpace: CGColorSpace
    private let scaler = PixelBufferScaler()
    private let lock = NSLock()
    private var nextSequence: UInt64 = 1

    public init() {
        let cs = CGColorSpace(name: CGColorSpace.itur_709)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        self.colorSpace = cs
        self.ciContext = PixelBufferScaler.makeDefaultRec709CIContext(colorSpace: cs)
    }

    public func encodePacket(
        from pixelBuffer: CVPixelBuffer,
        maxDimension: Int = 960,
        compressionQuality: Double = 0.62,
        captureTimestampSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) -> JPEGFallbackFramePacket? {
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let longest = max(srcW, srcH)
        let workingBuffer: CVPixelBuffer
        if longest > maxDimension, maxDimension >= 160 {
            let scale = Double(maxDimension) / Double(longest)
            let dstW = max(2, Int((Double(srcW) * scale).rounded()) & ~1)
            let dstH = max(2, Int((Double(srcH) * scale).rounded()) & ~1)
            workingBuffer = (try? scaler.renderTransformedBuffer(
                sourceBuffer: pixelBuffer,
                outputWidth: dstW,
                outputHeight: dstH
            )) ?? pixelBuffer
        } else {
            workingBuffer = pixelBuffer
        }

        let w = CVPixelBufferGetWidth(workingBuffer)
        let h = CVPixelBufferGetHeight(workingBuffer)
        let ciImage = CIImage(cvPixelBuffer: workingBuffer)
        let opts: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: min(max(compressionQuality, 0.2), 0.95)
        ]
        guard let jpegData = ciContext.jpegRepresentation(of: ciImage, colorSpace: colorSpace, options: opts) else {
            return nil
        }

        let seq = lock.withLock { () -> UInt64 in
            let s = nextSequence
            nextSequence &+= 1
            return s
        }
        return JPEGFallbackFramePacket(
            frameSequence: seq,
            width: w,
            height: h,
            captureTimestampSeconds: captureTimestampSeconds,
            jpegBytes: jpegData
        )
    }

    public func decodeToRec709PixelBuffer(_ jpegBytes: Data) -> CVPixelBuffer? {
        guard let ciImage = CIImage(data: jpegBytes) else { return nil }
        let w = max(2, Int(ciImage.extent.width.rounded()) & ~1)
        let h = max(2, Int(ciImage.extent.height.rounded()) & ~1)
        guard let pb = try? scaler.allocatePooledBuffer(width: w, height: h) else {
            return nil
        }
        let shifted = ciImage.transformed(
            by: CGAffineTransform(translationX: -ciImage.extent.origin.x, y: -ciImage.extent.origin.y)
        )
        ciContext.render(
            shifted,
            to: pb,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            colorSpace: colorSpace
        )
        SDRRec709Pipeline.applyRec709Attachments(to: pb)
        return pb
    }
}

// MARK: - Hardware Low-Latency LANVid Preview Encoder (`LANVidPreviewVideoEncoder`)

public struct SendablePixelBufferBox: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer

    public init(_ pixelBuffer: CVPixelBuffer) {
        self.pixelBuffer = pixelBuffer
    }
}

public struct EncodedPreviewAccessUnit: Sendable {
    public var annexBData: Data
    public var pts90kHz: UInt64
    public var isKeyframe: Bool
    public var codec: VideoCodecOption
    public var preset: PreviewPreset
    public var width: Int
    public var height: Int

    public init(
        annexBData: Data,
        pts90kHz: UInt64,
        isKeyframe: Bool,
        codec: VideoCodecOption,
        preset: PreviewPreset,
        width: Int,
        height: Int
    ) {
        self.annexBData = annexBData
        self.pts90kHz = pts90kHz
        self.isKeyframe = isKeyframe
        self.codec = codec
        self.preset = preset
        self.width = width
        self.height = height
    }
}

public final class LANVidPreviewVideoEncoder: @unchecked Sendable {
    private final class EncoderSlot {
        var session: VTCompressionSession?
        var configuredWidth: Int = 0
        var configuredHeight: Int = 0
        var configuredCodec: VideoCodecOption = .hevc
        var configuredBitrateBps: Int = 0
        var configuredMaxFPS: Int = 0
        var forceIDRNextFrame: Bool = true
        var lastSubmittedFrameSeconds: Double?

        func invalidate() {
            if let s = session {
                VTCompressionSessionInvalidate(s)
                session = nil
            }
            configuredWidth = 0
            configuredHeight = 0
            configuredBitrateBps = 0
            configuredMaxFPS = 0
            lastSubmittedFrameSeconds = nil
        }
    }

    private let lock = NSLock()
    private let vtLock = NSLock()
    public let scaler = PixelBufferScaler()

    private let standaloneSlot = EncoderSlot()

    private var codecValue: VideoCodecOption
    private var requestedPresetValue: PreviewPreset
    private var orientationValue: CaptureOrientation
    private var previewMatchesRecordingQualityValue: Bool = false
    private var captureParametersValue: CaptureParameters = CaptureParameters()
    private var hasConfiguredCaptureParameters: Bool = false
    private var pairedSenderValue: LANVidSenderEngine?
    private var publicBroadcasterValue: LANVidPublicBroadcaster?
    private var onEncodedPrimaryAccessUnitValue: (@Sendable (EncodedPreviewAccessUnit) -> Void)?
    private var encodedFrameCountValue: UInt64 = 0
    private var forcedIDRCountValue: UInt64 = 0

    public init(
        codec: VideoCodecOption = .hevc,
        requestedPreset: PreviewPreset = .p1080Detailed,
        orientation: CaptureOrientation = .landscape,
        pairedSender: LANVidSenderEngine? = nil,
        publicBroadcaster: LANVidPublicBroadcaster? = nil
    ) {
        self.codecValue = codec
        self.requestedPresetValue = requestedPreset
        self.orientationValue = orientation
        self.pairedSenderValue = pairedSender
        self.publicBroadcasterValue = publicBroadcaster
    }

    deinit {
        vtLock.withLock {
            standaloneSlot.invalidate()
        }
    }

    public var codec: VideoCodecOption {
        get { lock.withLock { codecValue } }
        set {
            let (changed, sender) = lock.withLock { () -> (Bool, LANVidSenderEngine?) in
                guard codecValue != newValue else { return (false, nil) }
                codecValue = newValue
                standaloneSlot.forceIDRNextFrame = true
                return (true, pairedSenderValue)
            }
            if changed {
                sender?.forceKeyframe()
            }
        }
    }

    public var requestedPreset: PreviewPreset {
        get { lock.withLock { requestedPresetValue } }
        set {
            let (sender, currentOrientation, matchRec, recParams, hasParams) = lock.withLock {
                () -> (LANVidSenderEngine?, CaptureOrientation, Bool, CaptureParameters, Bool) in
                requestedPresetValue = newValue
                return (
                    pairedSenderValue,
                    orientationValue,
                    previewMatchesRecordingQualityValue,
                    captureParametersValue,
                    hasConfiguredCaptureParameters
                )
            }
            if matchRec || hasParams {
                Self.forwardStreamProfile(
                    to: sender,
                    preset: newValue,
                    orientation: currentOrientation,
                    matchRecording: matchRec,
                    recordingParameters: recParams
                )
            } else {
                sender?.updatePreset(newValue, orientation: currentOrientation)
            }
        }
    }

    public var orientation: CaptureOrientation {
        get { lock.withLock { orientationValue } }
        set {
            let (sender, currentPreset, matchRec, recParams, hasParams) = lock.withLock {
                () -> (LANVidSenderEngine?, PreviewPreset, Bool, CaptureParameters, Bool) in
                orientationValue = newValue
                return (
                    pairedSenderValue,
                    requestedPresetValue,
                    previewMatchesRecordingQualityValue,
                    captureParametersValue,
                    hasConfiguredCaptureParameters
                )
            }
            if matchRec || hasParams {
                Self.forwardStreamProfile(
                    to: sender,
                    preset: currentPreset,
                    orientation: newValue,
                    matchRecording: matchRec,
                    recordingParameters: recParams
                )
            } else {
                sender?.updatePreset(currentPreset, orientation: newValue)
            }
        }
    }

    public var previewMatchesRecordingQuality: Bool {
        get { lock.withLock { previewMatchesRecordingQualityValue } }
        set {
            let (sender, currentPreset, currentOrientation, recParams) = lock.withLock {
                () -> (LANVidSenderEngine?, PreviewPreset, CaptureOrientation, CaptureParameters) in
                previewMatchesRecordingQualityValue = newValue
                return (pairedSenderValue, requestedPresetValue, orientationValue, captureParametersValue)
            }
            Self.forwardStreamProfile(
                to: sender,
                preset: currentPreset,
                orientation: currentOrientation,
                matchRecording: newValue,
                recordingParameters: recParams
            )
        }
    }

    public var captureParameters: CaptureParameters {
        get { lock.withLock { captureParametersValue } }
        set {
            let (sender, currentPreset, currentOrientation, matchRec) = lock.withLock {
                () -> (LANVidSenderEngine?, PreviewPreset, CaptureOrientation, Bool) in
                captureParametersValue = newValue
                hasConfiguredCaptureParameters = true
                return (pairedSenderValue, requestedPresetValue, orientationValue, previewMatchesRecordingQualityValue)
            }
            Self.forwardStreamProfile(
                to: sender,
                preset: currentPreset,
                orientation: currentOrientation,
                matchRecording: matchRec,
                recordingParameters: newValue
            )
        }
    }

    public var pairedSender: LANVidSenderEngine? {
        get { lock.withLock { pairedSenderValue } }
        set {
            let (currentPreset, currentOrientation, matchRec, recParams, hasParams) = lock.withLock {
                () -> (PreviewPreset, CaptureOrientation, Bool, CaptureParameters, Bool) in
                pairedSenderValue = newValue
                return (
                    requestedPresetValue,
                    orientationValue,
                    previewMatchesRecordingQualityValue,
                    captureParametersValue,
                    hasConfiguredCaptureParameters
                )
            }
            if let newValue, (matchRec || hasParams) {
                Self.forwardStreamProfile(
                    to: newValue,
                    preset: currentPreset,
                    orientation: currentOrientation,
                    matchRecording: matchRec,
                    recordingParameters: recParams
                )
            }
        }
    }

    public func syncStreamProfile(
        preset: PreviewPreset,
        orientation: CaptureOrientation,
        matchRecording: Bool,
        recordingParameters: CaptureParameters
    ) {
        let sender = lock.withLock { () -> LANVidSenderEngine? in
            requestedPresetValue = preset
            orientationValue = orientation
            previewMatchesRecordingQualityValue = matchRecording
            captureParametersValue = recordingParameters
            hasConfiguredCaptureParameters = true
            return pairedSenderValue
        }
        Self.forwardStreamProfile(
            to: sender,
            preset: preset,
            orientation: orientation,
            matchRecording: matchRecording,
            recordingParameters: recordingParameters
        )
    }

    private static func forwardStreamProfile(
        to sender: LANVidSenderEngine?,
        preset: PreviewPreset,
        orientation: CaptureOrientation,
        matchRecording: Bool,
        recordingParameters: CaptureParameters
    ) {
        sender?.updateStreamProfile(
            preset: preset,
            orientation: orientation,
            matchRecording: matchRecording,
            recordingResolution: recordingParameters.resolution,
            recordingFPS: recordingParameters.fps,
            recordingBitrateMbps: recordingParameters.targetBitrateMbps
        )
    }

    public var publicBroadcaster: LANVidPublicBroadcaster? {
        get { lock.withLock { publicBroadcasterValue } }
        set { lock.withLock { publicBroadcasterValue = newValue } }
    }

    public var onEncodedPrimaryAccessUnit: (@Sendable (EncodedPreviewAccessUnit) -> Void)? {
        get { lock.withLock { onEncodedPrimaryAccessUnitValue } }
        set { lock.withLock { onEncodedPrimaryAccessUnitValue = newValue } }
    }

    public var droppedStaleFrames: UInt64 {
        lock.withLock { pairedSenderValue }?.droppedStaleFrames ?? 0
    }

    public var encodedFrameCount: UInt64 {
        lock.withLock { encodedFrameCountValue }
    }

    public var forcedIDRCount: UInt64 {
        lock.withLock { forcedIDRCountValue }
    }

    /// Forces the very next encoded frame to be an instantaneous IDR keyframe and signals `pairedSender`.
    public func forceNextKeyframe() {
        let sender = lock.withLock { () -> LANVidSenderEngine? in
            standaloneSlot.forceIDRNextFrame = true
            forcedIDRCountValue &+= 1
            return pairedSenderValue
        }
        sender?.forceKeyframe()
    }

    /// Zero-copy non-blocking real-time capture submission into `pairedSender` and `publicBroadcaster`.
    /// Returns `nil` immediately in `< 1 µs` without allocating or encoding when neither output is attached.
    @discardableResult
    public func submitCapturedFrame(
        _ sourceBuffer: CVPixelBuffer,
        presentationTime: CMTime,
        captureFPS: Int = 60
    ) -> EncodedPreviewAccessUnit? {
        let (sender, broadcaster) = lock.withLock {
            (pairedSenderValue, publicBroadcasterValue)
        }
        guard sender != nil || broadcaster != nil else {
            return nil
        }

        let ptsSeconds = presentationTime.isNumeric
            ? CMTimeGetSeconds(presentationTime)
            : ClockSyncEngine.monotonicSeconds()

        sender?.submitPixelBuffer(
            sourceBuffer,
            presentationTimeSeconds: ptsSeconds,
            captureFPS: captureFPS
        )
        broadcaster?.submitPixelBuffer(
            sourceBuffer,
            presentationTimeSeconds: ptsSeconds,
            captureFPS: captureFPS
        )
        return nil
    }

    /// Zero-B-frame hardware `VTCompressionSession` path for standalone Annex-B codec pipeline verification.
    @discardableResult
    public func encodeStandaloneAccessUnit(
        _ sourceBuffer: CVPixelBuffer,
        presentationTime: CMTime,
        captureFPS: Int = 60,
        preset: PreviewPreset? = nil,
        orientation: CaptureOrientation? = nil,
        codec: VideoCodecOption? = nil
    ) throws -> EncodedPreviewAccessUnit? {
        let ptsSec = presentationTime.isNumeric
            ? max(0.0, CMTimeGetSeconds(presentationTime))
            : ClockSyncEngine.monotonicSeconds()

        let (defaultCodec, defaultOrientation, defaultPreset, matchRecording, recParams) = lock.withLock {
            (codecValue, orientationValue, requestedPresetValue, previewMatchesRecordingQualityValue, captureParametersValue)
        }

        let effectivePreset: PreviewPreset
        let overrideDimensions: (width: Int, height: Int)?
        let overrideBitrateBps: Int?
        let overrideMaxFPS: Int?

        if let explicitPreset = preset {
            effectivePreset = explicitPreset
            overrideDimensions = nil
            overrideBitrateBps = nil
            overrideMaxFPS = nil
        } else if matchRecording {
            effectivePreset = PreviewPreset.maxPreset(for: recParams.resolution)
            let effOrient = orientation ?? defaultOrientation
            overrideDimensions = recParams.resolution.dimensions(for: effOrient)
            overrideBitrateBps = max(500_000, recParams.targetBitrateMbps * 1_000_000)
            overrideMaxFPS = min(120, max(15, captureFPS))
        } else {
            effectivePreset = defaultPreset
            overrideDimensions = nil
            overrideBitrateBps = nil
            overrideMaxFPS = nil
        }
        let effectiveOrientation = orientation ?? defaultOrientation
        let effectiveCodec = codec ?? defaultCodec

        let au = try vtLock.withLock {
            try encodeSingleSlotLocked(
                slot: standaloneSlot,
                sourceBuffer: sourceBuffer,
                presentationTime: presentationTime,
                ptsSeconds: ptsSec,
                captureFPS: captureFPS,
                preset: effectivePreset,
                orientation: effectiveOrientation,
                codec: effectiveCodec,
                overrideDimensions: overrideDimensions,
                overrideBitrateBps: overrideBitrateBps,
                overrideMaxFPS: overrideMaxFPS
            )
        }

        if let au {
            let cb = lock.withLock { () -> (@Sendable (EncodedPreviewAccessUnit) -> Void)? in
                encodedFrameCountValue &+= 1
                return onEncodedPrimaryAccessUnitValue
            }
            cb?(au)
        }
        return au
    }

    public func shutdown() {
        vtLock.withLock {
            standaloneSlot.invalidate()
        }
    }

    private func encodeSingleSlotLocked(
        slot: EncoderSlot,
        sourceBuffer: CVPixelBuffer,
        presentationTime: CMTime,
        ptsSeconds: Double,
        captureFPS: Int,
        preset: PreviewPreset,
        orientation: CaptureOrientation,
        codec: VideoCodecOption,
        overrideDimensions: (width: Int, height: Int)? = nil,
        overrideBitrateBps: Int? = nil,
        overrideMaxFPS: Int? = nil
    ) throws -> EncodedPreviewAccessUnit? {
        let targetFPS = overrideMaxFPS ?? min(max(15, captureFPS), min(preset.maxFPS, 60))

        // Enforce <= 60 fps / preset FPS cap (e.g., cleanly decimating 120 fps capture to 60 fps preview!)
        let shouldForceIDR = lock.withLock { slot.forceIDRNextFrame }
        if !shouldForceIDR, let prevSec = slot.lastSubmittedFrameSeconds {
            let minInterval = (1.0 / Double(targetFPS)) * 0.82
            if (ptsSeconds - prevSec) >= 0 && (ptsSeconds - prevSec) < minInterval {
                return nil
            }
        }
        slot.lastSubmittedFrameSeconds = ptsSeconds

        let dims = overrideDimensions ?? preset.dimensions(for: orientation)
        let targetW = max(2, dims.width & ~1)
        let targetH = max(2, dims.height & ~1)
        let targetBps = overrideBitrateBps ?? Int(preset.targetEncodeBitrateBps)

        try ensureCompressionSessionLocked(
            slot: slot,
            width: targetW,
            height: targetH,
            codec: codec,
            bitrateBps: targetBps,
            maxFPS: targetFPS
        )
        guard let session = slot.session else {
            throw StudioMediaError.compressionSessionCreationFailed(-1)
        }

        let scaledBuffer = try scaler.renderTransformedBuffer(
            sourceBuffer: sourceBuffer,
            outputWidth: targetW,
            outputHeight: targetH,
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            useLanczosHighQuality: false
        )

        let forceKeyframeNow = lock.withLock { () -> Bool in
            let f = slot.forceIDRNextFrame
            slot.forceIDRNextFrame = false
            return f
        }

        var frameProps: [CFString: Any] = [:]
        if forceKeyframeNow {
            frameProps[kVTEncodeFrameOptionKey_ForceKeyFrame] = kCFBooleanTrue
        }

        var emittedSampleBuffer: CMSampleBuffer?
        var callbackStatus: OSStatus = noErr
        let duration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))

        let encodeStatus = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: scaledBuffer,
            presentationTimeStamp: presentationTime,
            duration: duration,
            frameProperties: frameProps.isEmpty ? nil : (frameProps as CFDictionary),
            infoFlagsOut: nil
        ) { status, _, sampleBuffer in
            callbackStatus = status
            emittedSampleBuffer = sampleBuffer
        }
        guard encodeStatus == noErr else {
            throw StudioMediaError.compressionEncodeFailed(encodeStatus)
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: presentationTime)

        guard callbackStatus == noErr,
              let sbuf = emittedSampleBuffer,
              let converted = AnnexBFormatConverter.sampleBufferToAnnexB(sbuf, codec: codec) else {
            return nil
        }

        return EncodedPreviewAccessUnit(
            annexBData: converted.annexB,
            pts90kHz: converted.pts90kHz,
            isKeyframe: converted.isKeyframe,
            codec: codec,
            preset: preset,
            width: targetW,
            height: targetH
        )
    }

    private func ensureCompressionSessionLocked(
        slot: EncoderSlot,
        width: Int,
        height: Int,
        codec: VideoCodecOption,
        bitrateBps: Int,
        maxFPS: Int
    ) throws {
        if let existing = slot.session,
           slot.configuredWidth == width,
           slot.configuredHeight == height,
           slot.configuredCodec == codec {
            if slot.configuredBitrateBps != bitrateBps || slot.configuredMaxFPS != maxFPS {
                Self.applyDynamicRateControl(session: existing, bitrateBps: bitrateBps, maxFPS: maxFPS)
                slot.configuredBitrateBps = bitrateBps
                slot.configuredMaxFPS = maxFPS
            }
            return
        }

        slot.invalidate()

        let codecType: CMVideoCodecType = (codec == .hevc) ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var encoderSpec: [CFString: Any] = [:]
        #if os(macOS)
        encoderSpec[kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder] = kCFBooleanTrue
        #endif
        let srcBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: srcBufferAttrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let session = created else {
            throw StudioMediaError.compressionSessionCreationFailed(status)
        }

        // Ultra-low-latency zero-B-frame, zero-frame-delay hardware configuration
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: "Priority" as CFString, value: 80 as CFNumber)
        if #available(macOS 11.0, iOS 14.0, *) {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        }

        switch codec {
        case .h264:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        case .h264Compatible:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        case .hevc:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        }

        SDRRec709Pipeline.configureCompressionSessionRec709(session)
        Self.applyDynamicRateControl(session: session, bitrateBps: bitrateBps, maxFPS: maxFPS)
        VTCompressionSessionPrepareToEncodeFrames(session)

        slot.session = session
        slot.configuredWidth = width
        slot.configuredHeight = height
        slot.configuredCodec = codec
        slot.configuredBitrateBps = bitrateBps
        slot.configuredMaxFPS = maxFPS
        lock.withLock { slot.forceIDRNextFrame = true }
    }

    private static func applyDynamicRateControl(session: VTCompressionSession, bitrateBps: Int, maxFPS: Int) {
        let safeBps = max(400_000, bitrateBps)
        let safeFPS = max(15, min(60, maxFPS))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: safeBps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: safeFPS as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: safeFPS as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1.0 as CFNumber)
    }
}

// MARK: - Hardware LANVid & JPEG Fallback Preview Decoder (`LANVidPreviewVideoDecoder`)

public struct DecodedPreviewFrame: @unchecked Sendable {
    public var pixelBuffer: CVPixelBuffer
    public var width: Int
    public var height: Int
    public var ptsSeconds: Double
    public var transportMode: PreviewTransportMode
    public var isKeyframe: Bool

    public init(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        ptsSeconds: Double,
        transportMode: PreviewTransportMode,
        isKeyframe: Bool
    ) {
        self.pixelBuffer = pixelBuffer
        self.width = width
        self.height = height
        self.ptsSeconds = ptsSeconds
        self.transportMode = transportMode
        self.isKeyframe = isKeyframe
    }
}

public final class LANVidPreviewVideoDecoder: @unchecked Sendable {
    private let vtLock = NSLock()
    private let stateLock = NSLock()
    private var decompressionSession: VTDecompressionSession?
    private var activeFormatDescription: CMVideoFormatDescription?
    private var cachedParameterSets: [Data] = []
    private var activeCodec: VideoCodecOption?

    private let jpegCodec = JPEGPreviewCodec()
    private weak var receiverEngineValue: LANVidReceiverEngine?
    private var onDecodedPreviewFrameValue: (@Sendable (DecodedPreviewFrame) -> Void)?
    private var decodedLANVidFrameCountValue: UInt64 = 0
    private var decodedJPEGFallbackFrameCountValue: UInt64 = 0
    private var formatReconfigurationCountValue: UInt64 = 0
    private var decodeErrorCountValue: UInt64 = 0

    public var receiverEngine: LANVidReceiverEngine? {
        get { stateLock.withLock { receiverEngineValue } }
        set { stateLock.withLock { receiverEngineValue = newValue } }
    }

    public var onDecodedPreviewFrame: (@Sendable (DecodedPreviewFrame) -> Void)? {
        get { stateLock.withLock { onDecodedPreviewFrameValue } }
        set { stateLock.withLock { onDecodedPreviewFrameValue = newValue } }
    }

    public var decodedLANVidFrameCount: UInt64 {
        stateLock.withLock { decodedLANVidFrameCountValue }
    }

    public var decodedJPEGFallbackFrameCount: UInt64 {
        stateLock.withLock { decodedJPEGFallbackFrameCountValue }
    }

    public var formatReconfigurationCount: UInt64 {
        stateLock.withLock { formatReconfigurationCountValue }
    }

    public var decodeErrorCount: UInt64 {
        stateLock.withLock { decodeErrorCountValue }
    }

    public init(receiverEngine: LANVidReceiverEngine? = nil) {
        self.receiverEngineValue = receiverEngine
        if let receiverEngine {
            attach(to: receiverEngine)
        }
    }

    deinit {
        vtLock.withLock {
            invalidateSessionLocked()
        }
    }

    public func attach(to receiver: LANVidReceiverEngine) {
        stateLock.withLock {
            self.receiverEngineValue = receiver
        }
        receiver.onVideoFrame = { [weak self] pb, _, tsUs, isKeyframe in
            guard let self else { return }
            SDRRec709Pipeline.applyRec709Attachments(to: pb)
            let frame = DecodedPreviewFrame(
                pixelBuffer: pb,
                width: CVPixelBufferGetWidth(pb),
                height: CVPixelBufferGetHeight(pb),
                ptsSeconds: Double(tsUs) / 1_000_000.0,
                transportMode: .lanvidPrivate,
                isKeyframe: isKeyframe
            )
            let cb = self.stateLock.withLock { () -> (@Sendable (DecodedPreviewFrame) -> Void)? in
                self.decodedLANVidFrameCountValue &+= 1
                return self.onDecodedPreviewFrameValue
            }
            cb?(frame)
        }
    }

    /// Decodes raw Annex-B H.264/HEVC elementary stream into an SDR Rec.709 `CVPixelBuffer`.
    @discardableResult
    public func decodeAnnexB(
        _ annexBData: Data,
        codec: VideoCodecOption,
        pts90kHz: UInt64,
        isKeyframe: Bool
    ) throws -> DecodedPreviewFrame {
        let parsed = AnnexBFormatConverter.parseAnnexBAccessUnit(annexBData, codec: codec)
        guard !parsed.lengthPrefixedVCL.isEmpty else {
            stateLock.withLock { decodeErrorCountValue &+= 1 }
            throw StudioMediaError.decompressionDecodeFailed(-12909)
        }

        let decoded: DecodedPreviewFrame = try vtLock.withLock {
            if !parsed.parameterSets.isEmpty {
                if parsed.parameterSets != cachedParameterSets || activeCodec != codec || activeFormatDescription == nil {
                    let newFormatDesc = try AnnexBFormatConverter.createVideoFormatDescription(
                        from: parsed.parameterSets,
                        codec: codec
                    )
                    if let existingSession = decompressionSession,
                       VTDecompressionSessionCanAcceptFormatDescription(existingSession, formatDescription: newFormatDesc) {
                        activeFormatDescription = newFormatDesc
                        cachedParameterSets = parsed.parameterSets
                        activeCodec = codec
                    } else {
                        if decompressionSession != nil {
                            stateLock.withLock { formatReconfigurationCountValue &+= 1 }
                        }
                        invalidateSessionLocked()
                        try createDecompressionSessionLocked(formatDescription: newFormatDesc)
                        cachedParameterSets = parsed.parameterSets
                        activeCodec = codec
                    }
                }
            }

            guard let formatDesc = activeFormatDescription, let session = decompressionSession else {
                throw StudioMediaError.missingFormatDescription
            }

            let vclLength = parsed.lengthPrefixedVCL.count
            var blockBuffer: CMBlockBuffer?
            let allocStatus = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: vclLength,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: vclLength,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &blockBuffer
            )
            guard allocStatus == kCMBlockBufferNoErr, let block = blockBuffer else {
                stateLock.withLock { decodeErrorCountValue &+= 1 }
                throw StudioMediaError.decompressionDecodeFailed(allocStatus)
            }

            parsed.lengthPrefixedVCL.withUnsafeBytes { rawBuf in
                if let base = rawBuf.baseAddress {
                    _ = CMBlockBufferReplaceDataBytes(
                        with: base,
                        blockBuffer: block,
                        offsetIntoDestination: 0,
                        dataLength: vclLength
                    )
                }
            }

            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1500, timescale: 90_000),
                presentationTimeStamp: CMTime(value: Int64(pts90kHz), timescale: 90_000),
                decodeTimeStamp: .invalid
            )
            var sampleSize = vclLength
            var sampleBuffer: CMSampleBuffer?
            let sbStatus = CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDesc,
                sampleCount: 1,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 1,
                sampleSizeArray: &sampleSize,
                sampleBufferOut: &sampleBuffer
            )
            guard sbStatus == noErr, let sbuf = sampleBuffer else {
                stateLock.withLock { decodeErrorCountValue &+= 1 }
                throw StudioMediaError.decompressionDecodeFailed(sbStatus)
            }

            var decodedPixelBuffer: CVPixelBuffer?
            var decodeCallbackStatus: OSStatus = noErr
            let decStatus = VTDecompressionSessionDecodeFrame(
                session,
                sampleBuffer: sbuf,
                flags: [],
                infoFlagsOut: nil
            ) { status, _, imageBuffer, _, _ in
                decodeCallbackStatus = status
                decodedPixelBuffer = imageBuffer
            }
            if decStatus == noErr {
                VTDecompressionSessionWaitForAsynchronousFrames(session)
            }

            guard decStatus == noErr, decodeCallbackStatus == noErr, let outPB = decodedPixelBuffer else {
                stateLock.withLock { decodeErrorCountValue &+= 1 }
                throw StudioMediaError.decompressionDecodeFailed(decStatus != noErr ? decStatus : decodeCallbackStatus)
            }

            SDRRec709Pipeline.applyRec709Attachments(to: outPB)
            let w = CVPixelBufferGetWidth(outPB)
            let h = CVPixelBufferGetHeight(outPB)

            return DecodedPreviewFrame(
                pixelBuffer: outPB,
                width: w,
                height: h,
                ptsSeconds: Double(pts90kHz) / 90_000.0,
                transportMode: .lanvidPrivate,
                isKeyframe: isKeyframe
            )
        }

        let (rx, cb) = stateLock.withLock { () -> (LANVidReceiverEngine?, (@Sendable (DecodedPreviewFrame) -> Void)?) in
            decodedLANVidFrameCountValue &+= 1
            return (receiverEngineValue, onDecodedPreviewFrameValue)
        }
        rx?.jpegCoordinator.recordCleanLANVidFrame(
            width: decoded.width,
            height: decoded.height,
            isKeyframe: isKeyframe
        )
        cb?(decoded)
        return decoded
    }

    /// Ingests an inbound JPEG fallback frame, rendering it ONLY while `JPEGFallbackCoordinator` is in `.jpegFallback` mode.
    @discardableResult
    public func ingestJPEGFallbackPacket(
        _ packet: JPEGFallbackFramePacket,
        arrivalSeconds: Double = ClockSyncEngine.monotonicSeconds()
    ) -> DecodedPreviewFrame? {
        let rx = stateLock.withLock { receiverEngineValue }
        if let coordinator = rx?.jpegCoordinator {
            let accepted = coordinator.recordJPEGFallbackFrame(
                byteCount: packet.jpegBytes.count,
                width: packet.width,
                height: packet.height,
                at: arrivalSeconds
            )
            guard accepted else {
                return nil
            }
        }

        guard let pb = jpegCodec.decodeToRec709PixelBuffer(packet.jpegBytes) else {
            return nil
        }
        let frame = DecodedPreviewFrame(
            pixelBuffer: pb,
            width: CVPixelBufferGetWidth(pb),
            height: CVPixelBufferGetHeight(pb),
            ptsSeconds: packet.captureTimestampSeconds,
            transportMode: .jpegFallback,
            isKeyframe: true
        )
        let cb = stateLock.withLock { () -> (@Sendable (DecodedPreviewFrame) -> Void)? in
            decodedJPEGFallbackFrameCountValue &+= 1
            return onDecodedPreviewFrameValue
        }
        cb?(frame)
        return frame
    }

    public func reset() {
        vtLock.withLock {
            invalidateSessionLocked()
            cachedParameterSets.removeAll()
            activeCodec = nil
        }
    }

    private func createDecompressionSessionLocked(formatDescription: CMVideoFormatDescription) throws {
        let destAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: destAttrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard status == noErr, let session = created else {
            throw StudioMediaError.decompressionSessionCreationFailed(status)
        }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        self.decompressionSession = session
        self.activeFormatDescription = formatDescription
    }

    private func invalidateSessionLocked() {
        if let s = decompressionSession {
            VTDecompressionSessionInvalidate(s)
            decompressionSession = nil
        }
        activeFormatDescription = nil
    }
}

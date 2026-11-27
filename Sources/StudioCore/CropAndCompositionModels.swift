import Foundation
import CoreGraphics

public struct NormalizedCropRect: Codable, Equatable, Hashable, Sendable {
    public static let minNormalizedSpan: Double = 0.10
    public static let maxNormalizedSpan: Double = 1.00
    public static let fullFrame = NormalizedCropRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)

    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        // Preserve source aspect ratio in normalized [0, 1] coordinates: width == height
        let requestedSpan = max(Self.minNormalizedSpan, min(Self.maxNormalizedSpan, max(width, height)))
        let clampedX = min(max(0.0, x), 1.0 - requestedSpan)
        let clampedY = min(max(0.0, y), 1.0 - requestedSpan)
        self.x = clampedX
        self.y = clampedY
        self.width = requestedSpan
        self.height = requestedSpan
    }

    public var isCropped: Bool {
        width < 0.999 || height < 0.999
    }

    public var effectiveZoomMagnification: Double {
        1.0 / max(Self.minNormalizedSpan, width)
    }

    public var center: CGPoint {
        CGPoint(x: x + width * 0.5, y: y + height * 0.5)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public func pixelRect(forFrameWidth frameWidth: Int, frameHeight: Int) -> CGRect {
        let w = Double(max(1, frameWidth))
        let h = Double(max(1, frameHeight))
        return CGRect(
            x: (x * w).rounded(),
            y: (y * h).rounded(),
            width: max(2.0, (width * w).rounded()),
            height: max(2.0, (height * h).rounded())
        )
    }

    /// Creates an aspect-locked crop rect from a mouse marquee drag in normalized [0, 1] coordinates.
    public static func fromAspectLockedMarquee(
        start: CGPoint,
        current: CGPoint,
        minimumDragThreshold: Double = 0.02
    ) -> NormalizedCropRect? {
        let sx = min(max(0.0, Double(start.x)), 1.0)
        let sy = min(max(0.0, Double(start.y)), 1.0)
        let cx = min(max(0.0, Double(current.x)), 1.0)
        let cy = min(max(0.0, Double(current.y)), 1.0)

        let dx = cx - sx
        let dy = cy - sy
        let rawSpan = max(abs(dx), abs(dy))
        guard rawSpan >= minimumDragThreshold else {
            return nil
        }

        let span = min(max(rawSpan, Self.minNormalizedSpan), Self.maxNormalizedSpan)
        let originX = dx >= 0 ? sx : (sx - span)
        let originY = dy >= 0 ? sy : (sy - span)
        return NormalizedCropRect(x: originX, y: originY, width: span, height: span)
    }

    /// Converts a marquee inside the currently visible (already cropped) viewport into full-frame normalized coordinates.
    public func applyingViewportMarquee(
        start: CGPoint,
        current: CGPoint,
        minimumDragThreshold: Double = 0.02
    ) -> NormalizedCropRect? {
        let mappedStart = CGPoint(
            x: x + min(max(0.0, Double(start.x)), 1.0) * width,
            y: y + min(max(0.0, Double(start.y)), 1.0) * height
        )
        let mappedCurrent = CGPoint(
            x: x + min(max(0.0, Double(current.x)), 1.0) * width,
            y: y + min(max(0.0, Double(current.y)), 1.0) * height
        )
        return Self.fromAspectLockedMarquee(
            start: mappedStart,
            current: mappedCurrent,
            minimumDragThreshold: minimumDragThreshold * width
        )
    }

    /// Double-click zoom around a normalized full-frame target point.
    public func zoomIn(around normalizedPoint: CGPoint, factor: Double = 2.0) -> NormalizedCropRect {
        let safeFactor = max(1.05, factor)
        let newSpan = max(Self.minNormalizedSpan, min(Self.maxNormalizedSpan, width / safeFactor))
        let targetX = min(max(0.0, Double(normalizedPoint.x)), 1.0)
        let targetY = min(max(0.0, Double(normalizedPoint.y)), 1.0)
        let newX = targetX - newSpan * 0.5
        let newY = targetY - newSpan * 0.5
        return NormalizedCropRect(x: newX, y: newY, width: newSpan, height: newSpan)
    }

    /// `+` button zoom step keeping current center anchored.
    public func stepZoomIn(stepFactor: Double = 1.25) -> NormalizedCropRect {
        zoomIn(around: center, factor: max(1.05, stepFactor))
    }

    /// `-` button zoom step keeping current center anchored and clamping back to `fullFrame`.
    public func stepZoomOut(stepFactor: Double = 1.25) -> NormalizedCropRect {
        let safeFactor = max(1.05, stepFactor)
        let newSpan = min(Self.maxNormalizedSpan, width * safeFactor)
        if newSpan >= 0.999 {
            return .fullFrame
        }
        let c = center
        return NormalizedCropRect(
            x: Double(c.x) - newSpan * 0.5,
            y: Double(c.y) - newSpan * 0.5,
            width: newSpan,
            height: newSpan
        )
    }

    /// Translates the crop region by `(deltaX, deltaY)` in normalized full-frame space, clamped within `[0, 1]`.
    public func panned(deltaX: Double, deltaY: Double) -> NormalizedCropRect {
        NormalizedCropRect(
            x: x + deltaX,
            y: y + deltaY,
            width: width,
            height: height
        )
    }

    /// Recenters the crop region at `normalizedCenter` while preserving zoom level.
    public func centered(at normalizedCenter: CGPoint) -> NormalizedCropRect {
        NormalizedCropRect(
            x: Double(normalizedCenter.x) - width * 0.5,
            y: Double(normalizedCenter.y) - height * 0.5,
            width: width,
            height: height
        )
    }

    /// Smoothly evaluates animated crop keyframes at `timeSeconds` for post-recording composition.
    public static func interpolate(
        keyframes: [CropKeyframe],
        at timeSeconds: Double,
        fallback: NormalizedCropRect = .fullFrame
    ) -> NormalizedCropRect {
        guard !keyframes.isEmpty else { return fallback }
        let sorted = keyframes.sorted { $0.timeSeconds < $1.timeSeconds }
        if timeSeconds <= sorted[0].timeSeconds {
            return sorted[0].crop
        }
        if let last = sorted.last, timeSeconds >= last.timeSeconds {
            return last.crop
        }

        for idx in 0..<(sorted.count - 1) {
            let k0 = sorted[idx]
            let k1 = sorted[idx + 1]
            if timeSeconds >= k0.timeSeconds && timeSeconds <= k1.timeSeconds {
                let dt = k1.timeSeconds - k0.timeSeconds
                guard dt > 1e-6 else { return k1.crop }
                let rawT = (timeSeconds - k0.timeSeconds) / dt
                // Smoothstep easing prevents abrupt velocity corners when user drags crop live
                let t = rawT * rawT * (3.0 - 2.0 * rawT)
                let span = k0.crop.width + (k1.crop.width - k0.crop.width) * t
                let interpX = k0.crop.x + (k1.crop.x - k0.crop.x) * t
                let interpY = k0.crop.y + (k1.crop.y - k0.crop.y) * t
                return NormalizedCropRect(x: interpX, y: interpY, width: span, height: span)
            }
        }
        return sorted.last?.crop ?? fallback
    }
}

public struct CropKeyframe: Codable, Equatable, Hashable, Sendable {
    public var timeSeconds: Double
    public var crop: NormalizedCropRect

    public init(timeSeconds: Double, crop: NormalizedCropRect) {
        self.timeSeconds = max(0.0, timeSeconds)
        self.crop = crop
    }
}

public enum MinimapCorner: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .topLeading: return l10n.tr(.minimapSnapCornerTopLeading)
        case .topTrailing: return l10n.tr(.minimapSnapCornerTopTrailing)
        case .bottomLeading: return l10n.tr(.minimapSnapCornerBottomLeading)
        case .bottomTrailing: return l10n.tr(.minimapSnapCornerBottomTrailing)
        }
    }

    public static func nearestCorner(for point: CGPoint, in containerSize: CGSize) -> MinimapCorner {
        let midX = max(1.0, containerSize.width) * 0.5
        let midY = max(1.0, containerSize.height) * 0.5
        let isLeading = point.x < midX
        let isTop = point.y < midY
        switch (isTop, isLeading) {
        case (true, true): return .topLeading
        case (true, false): return .topTrailing
        case (false, true): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }
}

public struct MinimapLayoutState: Codable, Equatable, Hashable, Sendable {
    public static let minWidthPoints: Double = 140.0
    public static let maxWidthPoints: Double = 360.0
    public static let defaultWidthPoints: Double = 210.0

    public var pinnedCorner: MinimapCorner
    public var widthPoints: Double

    public init(
        pinnedCorner: MinimapCorner = .bottomTrailing,
        widthPoints: Double = Self.defaultWidthPoints
    ) {
        self.pinnedCorner = pinnedCorner
        self.widthPoints = Self.clampWidth(widthPoints)
    }

    public static func clampWidth(_ value: Double) -> Double {
        min(max(value, minWidthPoints), maxWidthPoints)
    }

    public func resized(toWidth proposedWidth: Double) -> MinimapLayoutState {
        MinimapLayoutState(pinnedCorner: pinnedCorner, widthPoints: Self.clampWidth(proposedWidth))
    }

    public func snapped(to corner: MinimapCorner) -> MinimapLayoutState {
        MinimapLayoutState(pinnedCorner: corner, widthPoints: widthPoints)
    }
}

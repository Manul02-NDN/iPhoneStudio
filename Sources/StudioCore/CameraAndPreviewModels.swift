import Foundation

// MARK: - Video Source & Lens Models

public enum VideoSourceKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case remoteIPhone
    case macBuiltInFaceTime
    case macExternalCamera

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .remoteIPhone: return l10n.tr(.sourceRemoteIPhone)
        case .macBuiltInFaceTime: return l10n.tr(.sourceMacBuiltInFaceTime)
        case .macExternalCamera: return l10n.tr(.sourceMacExternalCamera)
        }
    }
}

public struct VideoSourceDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: VideoSourceKind
    public var displayName: String
    public var isConnected: Bool
    public var isPairedTrusted: Bool
    public var isWiredConnection: Bool

    public init(
        id: String,
        kind: VideoSourceKind,
        displayName: String,
        isConnected: Bool,
        isPairedTrusted: Bool,
        isWiredConnection: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.isConnected = isConnected
        self.isPairedTrusted = isPairedTrusted
        self.isWiredConnection = isWiredConnection
    }
}

public enum LensKind: Codable, Equatable, Hashable, Sendable {
    case ultraWide0_5x
    case wide1x
    case telephoto2x
    case telephoto3x
    case telephoto5x
    case front
    case macCamera
    case other(zoomLabel: String)

    public var shortBadgeLabel: String {
        switch self {
        case .ultraWide0_5x: return "0.5×"
        case .wide1x: return "1×"
        case .telephoto2x: return "2×"
        case .telephoto3x: return "3×"
        case .telephoto5x: return "5×"
        case .front: return "Front"
        case .macCamera: return "Mac"
        case .other(let zoomLabel): return zoomLabel
        }
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .ultraWide0_5x: return l10n.tr(.lensUltraWide0_5x)
        case .wide1x: return l10n.tr(.lensWide1x)
        case .telephoto2x: return l10n.tr(.lensTelephoto2x)
        case .telephoto3x: return l10n.tr(.lensTelephoto3x)
        case .telephoto5x: return l10n.tr(.lensTelephoto5x)
        case .front: return l10n.tr(.lensFront)
        case .macCamera: return l10n.tr(.lensMacCamera)
        case .other(let zoomLabel): return l10n.tr(.lensCustomFormat, zoomLabel)
        }
    }
}

public struct PhysicalLens: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: LensKind
    public var minZoomFactor: Double
    public var maxZoomFactor: Double
    public var hardwareZoomMultiplier: Double

    public init(
        id: String,
        kind: LensKind,
        minZoomFactor: Double = 1.0,
        maxZoomFactor: Double = 5.0,
        hardwareZoomMultiplier: Double = 1.0
    ) {
        self.id = id
        self.kind = kind
        let safeMin = max(0.5, minZoomFactor)
        self.minZoomFactor = safeMin
        self.maxZoomFactor = max(safeMin, maxZoomFactor)
        self.hardwareZoomMultiplier = max(0.1, hardwareZoomMultiplier)
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, minZoomFactor, maxZoomFactor, hardwareZoomMultiplier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.kind = try c.decode(LensKind.self, forKey: .kind)
        let safeMin = max(0.5, try c.decode(Double.self, forKey: .minZoomFactor))
        self.minZoomFactor = safeMin
        self.maxZoomFactor = max(safeMin, try c.decode(Double.self, forKey: .maxZoomFactor))
        self.hardwareZoomMultiplier = max(0.1, (try? c.decodeIfPresent(Double.self, forKey: .hardwareZoomMultiplier)) ?? 1.0)
    }

    public func clampZoom(_ factor: Double) -> Double {
        min(max(factor, minZoomFactor), maxZoomFactor)
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        kind.localizedName(using: l10n)
    }

    public static let defaultIPhoneWide = PhysicalLens(
        id: "back.wide.1x",
        kind: .wide1x,
        minZoomFactor: 1.0,
        maxZoomFactor: 10.0
    )

    public static let defaultMacPrimary = PhysicalLens(
        id: "mac.primary",
        kind: .macCamera,
        minZoomFactor: 1.0,
        maxZoomFactor: 4.0
    )
}

/// Unified Optical-first -> Crop (+5.0x max) zoom mapping and UI indicator helper.
public struct UnifiedZoomState: Equatable, Sendable {
    public static let maxAddedCropZoom: Double = 5.0

    public let opticalMin: Double
    public let opticalMax: Double
    public let totalMax: Double
    public let opticalZoom: Double
    public let addedCropZoom: Double
    public let totalZoom: Double

    public var isUsingCrop: Bool { addedCropZoom > 0.01 }
    public var hasOpticalRange: Bool { opticalMax > opticalMin + 0.01 }

    /// Fraction of the unified slider occupied by the optical zoom segment (`0.0 ... 1.0`).
    public var opticalSliderFraction: Double {
        let span = max(0.01, totalMax - opticalMin)
        return min(1.0, max(0.0, (opticalMax - opticalMin) / span))
    }

    /// Current total zoom normalized across `[opticalMin, totalMax]` (`0.0 ... 1.0`).
    public var normalizedProgress: Double {
        let span = max(0.01, totalMax - opticalMin)
        return min(1.0, max(0.0, (totalZoom - opticalMin) / span))
    }

    public init(lens: PhysicalLens, opticalZoom: Double, cropRect: NormalizedCropRect) {
        let oMin = max(0.5, lens.minZoomFactor)
        let oMax = max(oMin, lens.maxZoomFactor)
        self.opticalMin = oMin
        self.opticalMax = oMax
        self.totalMax = oMax + Self.maxAddedCropZoom

        if cropRect.isCropped {
            let added = min(Self.maxAddedCropZoom, max(0.0, cropRect.effectiveZoomMagnification - 1.0))
            self.opticalZoom = oMax
            self.addedCropZoom = added
            self.totalZoom = min(self.totalMax, oMax + added)
        } else {
            let opt = min(oMax, max(oMin, opticalZoom))
            self.opticalZoom = opt
            self.addedCropZoom = 0.0
            self.totalZoom = opt
        }
    }

    /// Splits a requested unified zoom value into `(opticalZoom, cropMagnification)` where
    /// optical zoom is always exhausted first before digital crop begins (`1.0x ... 6.0x`).
    public static func decompose(
        totalZoom requested: Double,
        for lens: PhysicalLens
    ) -> (opticalZoom: Double, cropMagnification: Double) {
        let oMin = max(0.5, lens.minZoomFactor)
        let oMax = max(oMin, lens.maxZoomFactor)
        let tMax = oMax + maxAddedCropZoom
        let clamped = min(max(requested, oMin), tMax)
        if clamped <= oMax + 0.0001 {
            return (clamped, 1.0)
        }
        let added = min(maxAddedCropZoom, clamped - oMax)
        return (oMax, 1.0 + added)
    }
}

// MARK: - Resolution, Orientation, Codec & Bitrate Table

public enum CaptureResolution: String, CaseIterable, Codable, Comparable, Hashable, Sendable {
    case r480p
    case r720p
    case r1080p
    case r1440p
    case r2160p

    private var sortRank: Int {
        switch self {
        case .r480p: return 0
        case .r720p: return 1
        case .r1080p: return 2
        case .r1440p: return 3
        case .r2160p: return 4
        }
    }

    public static func < (lhs: CaptureResolution, rhs: CaptureResolution) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    public var displayLabel: String {
        switch self {
        case .r480p: return "480p"
        case .r720p: return "720p HD"
        case .r1080p: return "Full HD (1080p)"
        case .r1440p: return "2K / 1440p"
        case .r2160p: return "4K (2160p)"
        }
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .r480p: return l10n.tr(.resolution480p)
        case .r720p: return l10n.tr(.resolution720p)
        case .r1080p: return l10n.tr(.resolution1080p)
        case .r1440p: return l10n.tr(.resolution1440p)
        case .r2160p: return l10n.tr(.resolution2160p)
        }
    }

    public var landscapeDimensions: (width: Int, height: Int) {
        switch self {
        case .r480p: return (854, 480)
        case .r720p: return (1280, 720)
        case .r1080p: return (1920, 1080)
        case .r1440p: return (2560, 1440)
        case .r2160p: return (3840, 2160)
        }
    }

    public func dimensions(for orientation: CaptureOrientation) -> (width: Int, height: Int) {
        let base = landscapeDimensions
        switch orientation {
        case .landscape:
            return base
        case .portrait:
            return (width: base.height, height: base.width)
        }
    }
}

public enum CaptureOrientation: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case landscape
    case portrait

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .landscape: return l10n.tr(.orientationLandscape)
        case .portrait: return l10n.tr(.orientationPortrait)
        }
    }
}

public enum VideoCodecOption: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case h264
    case h264Compatible
    case hevc

    public var fourCCString: String {
        switch self {
        case .h264, .h264Compatible: return "avc1"
        case .hevc: return "hvc1"
        }
    }

    public var isHEVC: Bool {
        self == .hevc
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .h264: return l10n.tr(.codecH264)
        case .h264Compatible: return l10n.tr(.codecH264Compatible)
        case .hevc: return l10n.tr(.codecHEVC)
        }
    }
}

public enum BitrateTable {
    public static func availableMbps(
        codec: VideoCodecOption,
        resolution: CaptureResolution,
        fps: Int
    ) -> [Int] {
        let isHEVC = (codec == .hevc)
        let is120Plus = fps >= 90
        let is60Tier = fps >= 48 && fps < 90

        switch (resolution, isHEVC) {
        case (.r480p, false):
            if is60Tier || is120Plus {
                return [4, 6, 10, 12]
            }
            return [2, 4, 6, 8]
        case (.r480p, true):
            if is60Tier || is120Plus {
                return [2, 4, 6, 8]
            }
            return [1, 2, 4, 6]

        case (.r720p, false):
            if is120Plus {
                return [16, 24, 35, 45]
            } else if is60Tier {
                return [10, 16, 24, 30]
            }
            return [6, 10, 15, 20]
        case (.r720p, true):
            if is120Plus {
                return [10, 16, 24, 32]
            } else if is60Tier {
                return [6, 10, 16, 22]
            }
            return [4, 8, 12, 16]

        case (.r1080p, false):
            if is120Plus {
                return [35, 55, 80, 100]
            } else if is60Tier {
                return [20, 35, 50, 70]
            }
            return [12, 20, 30, 45]
        case (.r1080p, true):
            if is120Plus {
                return [25, 45, 65, 85]
            } else if is60Tier {
                return [15, 25, 40, 55]
            }
            return [8, 15, 25, 35]

        case (.r1440p, false):
            if is120Plus {
                return [55, 85, 120, 160]
            } else if is60Tier {
                return [35, 55, 80, 110]
            }
            return [20, 35, 50, 75]
        case (.r1440p, true):
            if is120Plus {
                return [40, 65, 95, 125]
            } else if is60Tier {
                return [25, 40, 60, 85]
            }
            return [14, 25, 40, 60]

        case (.r2160p, false):
            if is120Plus {
                return [90, 140, 200]
            } else if is60Tier {
                return [55, 85, 120, 160]
            }
            return [35, 55, 80, 120]
        case (.r2160p, true):
            if is120Plus {
                return [70, 110, 160]
            } else if is60Tier {
                return [40, 65, 100, 140]
            }
            return [25, 40, 60, 90]
        }
    }

    public static func defaultMbps(
        codec: VideoCodecOption,
        resolution: CaptureResolution,
        fps: Int
    ) -> Int {
        let tiers = availableMbps(codec: codec, resolution: resolution, fps: fps)
        if tiers.count >= 2 {
            return tiers[1]
        }
        return tiers.first ?? 20
    }

    public static func nearestValidMbps(
        requested: Int,
        codec: VideoCodecOption,
        resolution: CaptureResolution,
        fps: Int
    ) -> Int {
        let tiers = availableMbps(codec: codec, resolution: resolution, fps: fps)
        guard let best = tiers.min(by: { abs($0 - requested) < abs($1 - requested) }) else {
            return requested
        }
        return best
    }
}

// MARK: - Camera Capability Matrix & Capture Parameters

public struct LensCapabilities: Codable, Equatable, Sendable {
    public var lens: PhysicalLens
    public var supportedFPSByResolution: [CaptureResolution: [Int]]
    public var supportedCodecs: [VideoCodecOption]

    public init(
        lens: PhysicalLens,
        supportedFPSByResolution: [CaptureResolution: [Int]],
        supportedCodecs: [VideoCodecOption] = VideoCodecOption.allCases
    ) {
        self.lens = lens
        self.supportedFPSByResolution = supportedFPSByResolution
        self.supportedCodecs = supportedCodecs.isEmpty ? [.h264] : supportedCodecs
    }

    public var availableResolutions: [CaptureResolution] {
        CaptureResolution.allCases.filter { res in
            guard let fpsList = supportedFPSByResolution[res] else { return false }
            return !fpsList.isEmpty
        }
    }

    public func availableFPS(for resolution: CaptureResolution) -> [Int] {
        (supportedFPSByResolution[resolution] ?? []).sorted()
    }
}

public struct CameraCapabilityMatrix: Codable, Equatable, Sendable {
    public var sourceID: String
    public var isMacCamera: Bool
    public var lensEntries: [LensCapabilities]

    public init(
        sourceID: String,
        isMacCamera: Bool = false,
        lensEntries: [LensCapabilities]
    ) {
        self.sourceID = sourceID
        self.isMacCamera = isMacCamera
        self.lensEntries = lensEntries
    }

    public var lenses: [PhysicalLens] {
        lensEntries.map(\.lens)
    }

    public func capabilities(forLensID lensID: String) -> LensCapabilities? {
        lensEntries.first(where: { $0.lens.id == lensID }) ?? lensEntries.first
    }

    public func availableResolutions(forLensID lensID: String) -> [CaptureResolution] {
        capabilities(forLensID: lensID)?.availableResolutions ?? []
    }

    public func availableFPS(forLensID lensID: String, resolution: CaptureResolution) -> [Int] {
        capabilities(forLensID: lensID)?.availableFPS(for: resolution) ?? []
    }

    public func availableCodecs(forLensID lensID: String) -> [VideoCodecOption] {
        capabilities(forLensID: lensID)?.supportedCodecs ?? VideoCodecOption.allCases
    }

    public func validatedParameters(_ input: CaptureParameters) -> CaptureParameters {
        guard let lensEntry = capabilities(forLensID: input.lensID) else {
            return input
        }
        var result = input
        result.lensID = lensEntry.lens.id

        let validResolutions = lensEntry.availableResolutions
        if !validResolutions.contains(result.resolution),
           let fallbackRes = validResolutions.last {
            result.resolution = fallbackRes
        }

        let validFPS = lensEntry.availableFPS(for: result.resolution)
        if !validFPS.contains(result.fps),
           let nearestFPS = validFPS.min(by: { abs($0 - result.fps) < abs($1 - result.fps) }) {
            result.fps = nearestFPS
        }

        if !lensEntry.supportedCodecs.contains(result.codec),
           let firstCodec = lensEntry.supportedCodecs.first {
            result.codec = firstCodec
        }

        result.targetBitrateMbps = BitrateTable.nearestValidMbps(
            requested: result.targetBitrateMbps,
            codec: result.codec,
            resolution: result.resolution,
            fps: result.fps
        )
        result.cameraZoomFactor = lensEntry.lens.clampZoom(result.cameraZoomFactor)
        result.sdrColorPipelineEnabled = true
        return result
    }

    public static func defaultIPhoneProMatrix(sourceID: String = "iphone.default") -> CameraCapabilityMatrix {
        let standardFPS: [CaptureResolution: [Int]] = [
            .r480p: [30, 60],
            .r720p: [30, 60, 120],
            .r1080p: [30, 60, 120],
            .r1440p: [30, 60],
            .r2160p: [30, 60, 120]
        ]
        let ultraWideAndTeleFPS: [CaptureResolution: [Int]] = [
            .r480p: [30, 60],
            .r720p: [30, 60],
            .r1080p: [30, 60, 120],
            .r1440p: [30, 60],
            .r2160p: [30, 60]
        ]
        let frontFPS: [CaptureResolution: [Int]] = [
            .r480p: [30, 60],
            .r720p: [30, 60],
            .r1080p: [30, 60],
            .r1440p: [30, 60],
            .r2160p: [30, 60]
        ]
        return CameraCapabilityMatrix(
            sourceID: sourceID,
            isMacCamera: false,
            lensEntries: [
                LensCapabilities(
                    lens: PhysicalLens(id: "back.ultrawide.0_5x", kind: .ultraWide0_5x, minZoomFactor: 1.0, maxZoomFactor: 3.0),
                    supportedFPSByResolution: ultraWideAndTeleFPS
                ),
                LensCapabilities(
                    lens: PhysicalLens.defaultIPhoneWide,
                    supportedFPSByResolution: standardFPS
                ),
                LensCapabilities(
                    lens: PhysicalLens(id: "back.tele.3x", kind: .telephoto3x, minZoomFactor: 1.0, maxZoomFactor: 8.0),
                    supportedFPSByResolution: ultraWideAndTeleFPS
                ),
                LensCapabilities(
                    lens: PhysicalLens(id: "front.1x", kind: .front, minZoomFactor: 1.0, maxZoomFactor: 3.0),
                    supportedFPSByResolution: frontFPS
                )
            ]
        )
    }

    public static func defaultMacFaceTimeMatrix(sourceID: String = "mac.facetime") -> CameraCapabilityMatrix {
        let macFPS: [CaptureResolution: [Int]] = [
            .r480p: [15, 24, 25, 30],
            .r720p: [15, 24, 25, 30, 60],
            .r1080p: [15, 24, 25, 30]
        ]
        return CameraCapabilityMatrix(
            sourceID: sourceID,
            isMacCamera: true,
            lensEntries: [
                LensCapabilities(
                    lens: PhysicalLens.defaultMacPrimary,
                    supportedFPSByResolution: macFPS
                )
            ]
        )
    }
}

public struct CaptureParameters: Codable, Equatable, Sendable {
    public var lensID: String
    public var resolution: CaptureResolution
    public var fps: Int
    public var codec: VideoCodecOption
    public var targetBitrateMbps: Int
    public var orientation: CaptureOrientation
    public var autoRotateOrientation: Bool
    public var cameraZoomFactor: Double
    public var sdrColorPipelineEnabled: Bool

    public init(
        lensID: String = PhysicalLens.defaultIPhoneWide.id,
        resolution: CaptureResolution = .r1080p,
        fps: Int = 30,
        codec: VideoCodecOption = .h264,
        targetBitrateMbps: Int = 20,
        orientation: CaptureOrientation = .landscape,
        autoRotateOrientation: Bool = true,
        cameraZoomFactor: Double = 1.0,
        sdrColorPipelineEnabled: Bool = true
    ) {
        self.lensID = lensID
        self.resolution = resolution
        self.fps = fps
        self.codec = codec
        self.targetBitrateMbps = targetBitrateMbps
        self.orientation = orientation
        self.autoRotateOrientation = autoRotateOrientation
        self.cameraZoomFactor = cameraZoomFactor
        self.sdrColorPipelineEnabled = sdrColorPipelineEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case lensID, resolution, fps, codec, targetBitrateMbps, orientation, autoRotateOrientation, cameraZoomFactor, sdrColorPipelineEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.lensID = (try? c.decode(String.self, forKey: .lensID)) ?? PhysicalLens.defaultIPhoneWide.id
        self.resolution = (try? c.decode(CaptureResolution.self, forKey: .resolution)) ?? .r1080p
        self.fps = (try? c.decode(Int.self, forKey: .fps)) ?? 30
        self.codec = (try? c.decode(VideoCodecOption.self, forKey: .codec)) ?? .h264
        self.targetBitrateMbps = (try? c.decode(Int.self, forKey: .targetBitrateMbps)) ?? 20
        self.orientation = (try? c.decode(CaptureOrientation.self, forKey: .orientation)) ?? .landscape
        self.autoRotateOrientation = (try? c.decode(Bool.self, forKey: .autoRotateOrientation)) ?? true
        self.cameraZoomFactor = (try? c.decode(Double.self, forKey: .cameraZoomFactor)) ?? 1.0
        self.sdrColorPipelineEnabled = (try? c.decode(Bool.self, forKey: .sdrColorPipelineEnabled)) ?? true
    }

    public var outputDimensions: (width: Int, height: Int) {
        resolution.dimensions(for: orientation)
    }
}

// MARK: - Preview Presets & LANVid Telemetry Models

public enum PreviewPreset: String, CaseIterable, Codable, Comparable, Hashable, Sendable {
    case p480Light = "480p Light"
    case p720Smooth = "720p Smooth"
    case p1080Detailed = "1080p Detailed"
    case p1440_2K = "1440p 2K"
    case p2160_4K = "2160p 4K"

    private var sortRank: Int {
        switch self {
        case .p480Light: return 0
        case .p720Smooth: return 1
        case .p1080Detailed: return 2
        case .p1440_2K: return 3
        case .p2160_4K: return 4
        }
    }

    public static func < (lhs: PreviewPreset, rhs: PreviewPreset) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    public var displayLabel: String {
        rawValue
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .p480Light: return l10n.tr(.previewPreset480Light)
        case .p720Smooth: return l10n.tr(.previewPreset720Smooth)
        case .p1080Detailed: return l10n.tr(.previewPreset1080Detailed)
        case .p1440_2K: return l10n.tr(.previewPreset1440_2K)
        case .p2160_4K: return l10n.tr(.previewPreset2160_4K)
        }
    }

    public var landscapeDimensions: (width: Int, height: Int) {
        switch self {
        case .p480Light: return (854, 480)
        case .p720Smooth: return (1280, 720)
        case .p1080Detailed: return (1920, 1080)
        case .p1440_2K: return (2560, 1440)
        case .p2160_4K: return (3840, 2160)
        }
    }

    public func dimensions(for orientation: CaptureOrientation) -> (width: Int, height: Int) {
        let base = landscapeDimensions
        switch orientation {
        case .landscape: return base
        case .portrait: return (width: base.height, height: base.width)
        }
    }

    public var maxFPS: Int {
        switch self {
        case .p480Light: return 30
        case .p720Smooth, .p1080Detailed, .p1440_2K, .p2160_4K: return 60
        }
    }

    public var targetEncodeBitrateMbps: Double {
        switch self {
        case .p480Light: return 1.8
        case .p720Smooth: return 4.5
        case .p1080Detailed: return 9.0
        case .p1440_2K: return 16.0
        case .p2160_4K: return 28.0
        }
    }

    public var targetEncodeBitrateBps: Double {
        targetEncodeBitrateMbps * 1_000_000.0
    }

    /// Highest preview preset permitted for a given recording resolution.
    public static func maxPreset(for recordingResolution: CaptureResolution) -> PreviewPreset {
        switch recordingResolution {
        case .r480p: return .p480Light
        case .r720p: return .p720Smooth
        case .r1080p: return .p1080Detailed
        case .r1440p: return .p1440_2K
        case .r2160p: return .p2160_4K
        }
    }

    /// Preview presets capped from above by the currently selected recording resolution.
    public static func allowedPresets(cappedBy recordingResolution: CaptureResolution) -> [PreviewPreset] {
        let cap = maxPreset(for: recordingResolution)
        return allCases.filter { $0 <= cap }
    }

    /// Clamps this preview preset so it never exceeds the currently selected recording resolution.
    public func clamped(to recordingResolution: CaptureResolution) -> PreviewPreset {
        min(self, Self.maxPreset(for: recordingResolution))
    }

    public func stepDown() -> PreviewPreset {
        switch self {
        case .p2160_4K: return .p1440_2K
        case .p1440_2K: return .p1080Detailed
        case .p1080Detailed: return .p720Smooth
        case .p720Smooth, .p480Light: return .p480Light
        }
    }

    public func stepUp(cappedBy ceiling: PreviewPreset) -> PreviewPreset {
        let next: PreviewPreset
        switch self {
        case .p480Light: next = .p720Smooth
        case .p720Smooth: next = .p1080Detailed
        case .p1080Detailed: next = .p1440_2K
        case .p1440_2K, .p2160_4K: next = .p2160_4K
        }
        return min(next, ceiling)
    }
}

public enum PreviewLatencyMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case auto
    case manual

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .auto: return l10n.tr(.previewLatencyModeAuto)
        case .manual: return l10n.tr(.previewLatencyModeManual)
        }
    }
}

public struct PreviewLatencyConfig: Codable, Equatable, Hashable, Sendable {
    public static let minManualMilliseconds: Int = 10
    public static let maxManualMilliseconds: Int = 250

    public var mode: PreviewLatencyMode
    public var manualMilliseconds: Int

    public init(mode: PreviewLatencyMode = .auto, manualMilliseconds: Int = 40) {
        self.mode = mode
        self.manualMilliseconds = min(max(manualMilliseconds, Self.minManualMilliseconds), Self.maxManualMilliseconds)
    }

    public mutating func setManualMilliseconds(_ ms: Int) {
        manualMilliseconds = min(max(ms, Self.minManualMilliseconds), Self.maxManualMilliseconds)
    }
}

public enum PreviewTransportMode: String, Codable, Equatable, Hashable, Sendable {
    case lanvidPrivate
    case jpegFallback
    case localCameraDirect

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .lanvidPrivate: return l10n.tr(.previewTransportLANVidPrivate)
        case .jpegFallback: return l10n.tr(.previewTransportJPEGFallback)
        case .localCameraDirect: return l10n.tr(.previewTransportLocalDirect)
        }
    }
}

public enum NetworkBitrateDisplay: Codable, Equatable, Sendable {
    case measuredJpegBitsPerSecond(Double)
    case measuredLANVidMbps(Double)
    case unavailableForLANVid

    public func formattedLabel(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .measuredJpegBitsPerSecond(let bps):
            let mbps = max(0, bps) / 1_000_000.0
            return l10n.tr(.previewMeasuredBitrateMbpsFormat, mbps)
        case .measuredLANVidMbps(let mbps):
            return l10n.tr(.previewMeasuredBitrateMbpsFormat, max(0, mbps))
        case .unavailableForLANVid:
            return l10n.tr(.previewBitrateUnavailable)
        }
    }
}

public struct PreviewTelemetry: Codable, Equatable, Sendable {
    public var transportMode: PreviewTransportMode
    public var requestedPreset: PreviewPreset
    public var effectivePreset: PreviewPreset
    public var actualWidth: Int
    public var actualHeight: Int
    public var actualFPS: Double
    public var networkBitrate: NetworkBitrateDisplay
    public var rttMilliseconds: Double
    public var droppedStaleFrames: UInt64

    public init(
        transportMode: PreviewTransportMode = .lanvidPrivate,
        requestedPreset: PreviewPreset = .p1080Detailed,
        effectivePreset: PreviewPreset = .p1080Detailed,
        actualWidth: Int = 1920,
        actualHeight: Int = 1080,
        actualFPS: Double = 0,
        networkBitrate: NetworkBitrateDisplay = .measuredJpegBitsPerSecond(0),
        rttMilliseconds: Double = 0,
        droppedStaleFrames: UInt64 = 0
    ) {
        self.transportMode = transportMode
        self.requestedPreset = requestedPreset
        self.effectivePreset = effectivePreset
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.actualFPS = actualFPS
        if transportMode == .lanvidPrivate {
            if case .measuredLANVidMbps(let mbps) = networkBitrate, mbps > 0 {
                self.networkBitrate = .measuredLANVidMbps(mbps)
            } else {
                self.networkBitrate = .unavailableForLANVid
            }
        } else {
            self.networkBitrate = networkBitrate
        }
        self.rttMilliseconds = rttMilliseconds
        self.droppedStaleFrames = droppedStaleFrames
    }

    public var isAutoDowngraded: Bool {
        effectivePreset < requestedPreset
    }
}

public struct DiscoveredLANVidReceiverInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var ip: String
    public var port: UInt16
    public var rttMs: UInt32
    public var name: String
    public var os: String
    public var simd: String

    public var id: String { "\(ip):\(port)" }

    public init(
        ip: String,
        port: UInt16 = 5000,
        rttMs: UInt32 = 0,
        name: String = "",
        os: String = "",
        simd: String = ""
    ) {
        self.ip = ip
        self.port = port
        self.rttMs = rttMs
        self.name = name
        self.os = os
        self.simd = simd
    }
}

public struct PublicLANVidBroadcastConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var preset: PreviewPreset
    public var codec: VideoCodecOption
    public var targetHost: String
    public var targetPort: UInt16
    public var activeClientCount: Int
    public var discoveredReceivers: [DiscoveredLANVidReceiverInfo]
    public var advertisedURLs: [String]

    public init(
        isEnabled: Bool = false,
        preset: PreviewPreset = .p1080Detailed,
        codec: VideoCodecOption = .hevc,
        targetHost: String = "",
        targetPort: UInt16 = 5000,
        activeClientCount: Int = 0,
        discoveredReceivers: [DiscoveredLANVidReceiverInfo] = [],
        advertisedURLs: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.preset = preset
        self.codec = codec
        self.targetHost = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetPort = targetPort == 0 ? 5000 : targetPort
        self.activeClientCount = max(0, activeClientCount)
        self.discoveredReceivers = discoveredReceivers
        self.advertisedURLs = advertisedURLs
    }
}

import SwiftUI
import StudioCore

// MARK: - Settings Navigation Sections (Section 10.4 & 10.5)

public enum IOSSettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case camera
    case lanvidStreaming
    case saveAndTransfer
    case remoteMixer
    case deviceAndPairing

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .camera:
            return "camera.aperture"
        case .lanvidStreaming:
            return "dot.radiowaves.left.and.right"
        case .saveAndTransfer:
            return "externaldrive.badge.icloud"
        case .remoteMixer:
            return "slider.vertical.3"
        case .deviceAndPairing:
            return "iphone.radiowaves.left.and.right"
        }
    }

    public func localizedTitle(using l10n: LocalizationManager) -> String {
        switch self {
        case .camera:
            return l10n.tr(.panelCaptureTitle)
        case .lanvidStreaming:
            return l10n.tr(.publicLANVidBroadcastTitle)
        case .saveAndTransfer:
            return l10n.tr(.panelSaveTitle)
        case .remoteMixer:
            return l10n.tr(.remoteMixerTitle)
        case .deviceAndPairing:
            return l10n.tr(.toolbarVideoSource)
        }
    }
}

// MARK: - Section 10.2 Constant-Width / Dynamic-Height Bottom Panel Layout Calculator

public enum LiquidGlassPanelRowKind: String, Codable, Equatable, Hashable, Sendable {
    case headerStatusAndUtilities
    case pendingPairingPINBanner
    case quickCaptureParameters
    case connectedMacSummary
    case recordingTransport
    case statusOrTakeBanner
}

public struct LiquidGlassBottomPanelMetrics: Equatable, Sendable {
    public var panelWidth: CGFloat
    public var horizontalMargin: CGFloat
    public var cornerRadius: CGFloat
    public var isLandscapeContainer: Bool
    public var visibleRows: [LiquidGlassPanelRowKind]
    public var estimatedNaturalHeight: CGFloat

    public init(
        panelWidth: CGFloat,
        horizontalMargin: CGFloat,
        cornerRadius: CGFloat,
        isLandscapeContainer: Bool,
        visibleRows: [LiquidGlassPanelRowKind],
        estimatedNaturalHeight: CGFloat
    ) {
        self.panelWidth = panelWidth
        self.horizontalMargin = horizontalMargin
        self.cornerRadius = cornerRadius
        self.isLandscapeContainer = isLandscapeContainer
        self.visibleRows = visibleRows
        self.estimatedNaturalHeight = estimatedNaturalHeight
    }
}

public enum LiquidGlassBottomPanelLayoutCalculator {
    public static let horizontalMarginPoints: CGFloat = 12.0
    public static let cornerRadiusPoints: CGFloat = 28.0
    public static let maxLandscapePanelWidth: CGFloat = 640.0

    /// Strictly enforces Section 10.2:
    /// 1. Horizontal `panelWidth` depends ONLY on `containerSize` (`containerSize.width - 24` in portrait,
    ///    cleanly capped at `640` in wide landscape), remaining 100% identical across `.disconnected`,
    ///    `.connecting`, `.awaitingPIN`, and `.connected(...)` states!
    /// 2. Vertical height (`visibleRows` & `estimatedNaturalHeight`) dynamically adapts to active content.
    public static func computeMetrics(
        containerSize: CGSize,
        connectionStatus: StudioPeerNode.ConnectionStatus,
        hasPendingPairingPrompt: Bool = false,
        isPublicLANVidEnabled: Bool = false,
        lifecycleState: RecordingLifecycleState = .idle,
        hasActiveStatusBanner: Bool = false
    ) -> LiquidGlassBottomPanelMetrics {
        let safeWidth = max(264.0, containerSize.width)
        let safeHeight = max(264.0, containerSize.height)
        let isLandscape = safeWidth > safeHeight

        let availableWidth = max(240.0, safeWidth - (horizontalMarginPoints * 2.0))
        let lockedPanelWidth: CGFloat = isLandscape
            ? min(availableWidth, maxLandscapePanelWidth)
            : availableWidth

        var rows: [LiquidGlassPanelRowKind] = [.headerStatusAndUtilities]
        var naturalHeight: CGFloat = 28.0 + 38.0 // top/bottom padding + header row

        if hasPendingPairingPrompt {
            rows.append(.pendingPairingPINBanner)
            naturalHeight += 52.0
        }

        rows.append(.quickCaptureParameters)
        naturalHeight += 68.0

        if case .connected = connectionStatus {
            rows.append(.connectedMacSummary)
            naturalHeight += 36.0
        }

        rows.append(.recordingTransport)
        switch lifecycleState {
        case .idle:
            naturalHeight += 58.0
        case .preparing, .recording, .paused, .cancellingConfirmation:
            naturalHeight += 68.0
        case .finalizingTransfer, .processingAudioAndMuxing:
            naturalHeight += 64.0
        }

        if isPublicLANVidEnabled {
            naturalHeight += 4.0
        }

        if hasActiveStatusBanner {
            rows.append(.statusOrTakeBanner)
            naturalHeight += 44.0
        }

        return LiquidGlassBottomPanelMetrics(
            panelWidth: lockedPanelWidth,
            horizontalMargin: horizontalMarginPoints,
            cornerRadius: cornerRadiusPoints,
            isLandscapeContainer: isLandscape,
            visibleRows: rows,
            estimatedNaturalHeight: naturalHeight
        )
    }
}

// MARK: - Section 10.1 Native iOS 26 Liquid Glass + Specular UltraThinMaterial Fallback

public struct LiquidGlassPanelModifier: ViewModifier {
    public var cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = 28.0) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                .shadow(color: .black.opacity(0.32), radius: 22, x: 0, y: 10)
        } else {
            fallbackGlassBody(content: content)
        }
        #else
        fallbackGlassBody(content: content)
        #endif
    }

    @ViewBuilder
    private func fallbackGlassBody(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .background(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.11),
                        Color.white.opacity(0.03),
                        Color.black.opacity(0.18)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.42),
                            Color.white.opacity(0.14),
                            Color.white.opacity(0.06),
                            Color.white.opacity(0.22)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
            )
            .shadow(color: .black.opacity(0.38), radius: 22, x: 0, y: 10)
    }
}

public struct LiquidGlassPillModifier: ViewModifier {
    public var isProminentActive: Bool
    public var activeTint: Color

    public init(isProminentActive: Bool = false, activeTint: Color = .white) {
        self.isProminentActive = isProminentActive
        self.activeTint = activeTint
    }

    public func body(content: Content) -> some View {
        if isProminentActive {
            content
                .background(activeTint.opacity(0.26), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(activeTint.opacity(0.70), lineWidth: 1.0)
                )
        } else {
            #if os(iOS) && compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content
                    .glassEffect(.regular, in: .capsule)
            } else {
                fallbackCapsule(content: content)
            }
            #else
            fallbackCapsule(content: content)
            #endif
        }
    }

    @ViewBuilder
    private func fallbackCapsule(content: Content) -> some View {
        content
            .background(Color.white.opacity(0.10), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
            )
    }
}

extension View {
    public func studioLiquidGlassPanel(cornerRadius: CGFloat = 28.0) -> some View {
        modifier(LiquidGlassPanelModifier(cornerRadius: cornerRadius))
    }

    public func studioLiquidGlassPill(isActive: Bool = false, activeTint: Color = .white) -> some View {
        modifier(LiquidGlassPillModifier(isProminentActive: isActive, activeTint: activeTint))
    }
}

#if os(macOS)
import SwiftUI
import AppKit
import CoreVideo
import QuartzCore
import StudioCore
import StudioMedia

// MARK: - Zero-Copy IOSurface Monitor Bridge & Flipped CALayer Host (`MacMonitorRenderBridge`, `StudioIOSurfaceMonitorView`)

public final class MacMonitorRenderBridge: @unchecked Sendable {
    private let lock = NSLock()
    public weak var surfaceLayer: CALayer?
    public private(set) var cropRect: NormalizedCropRect = .fullFrame
    private var latestSurface: IOSurfaceRef?

    public init() {}

    public var hasActiveSurface: Bool {
        lock.withLock { latestSurface != nil }
    }

    @MainActor
    public func attach(layer: CALayer, cropRect: NormalizedCropRect) {
        let surface: IOSurfaceRef? = lock.withLock {
            self.surfaceLayer = layer
            self.cropRect = cropRect
            return self.latestSurface
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsGravity = .resizeAspect
        layer.contentsRect = CGRect(x: cropRect.x, y: cropRect.y, width: cropRect.width, height: cropRect.height)
        layer.contents = surface
        CATransaction.commit()
    }

    @MainActor
    public func updateCropRect(_ nextCrop: NormalizedCropRect) {
        let layer: CALayer? = lock.withLock {
            self.cropRect = nextCrop
            return self.surfaceLayer
        }
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsRect = CGRect(x: nextCrop.x, y: nextCrop.y, width: nextCrop.width, height: nextCrop.height)
        CATransaction.commit()
    }

    @MainActor
    public func enqueuePixelBuffer(_ pixelBuffer: CVPixelBuffer, cropRect: NormalizedCropRect) {
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard (fmt == kCVPixelFormatType_32BGRA || fmt == kCVPixelFormatType_32ARGB),
              let ioSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            clear()
            return
        }
        let layer: CALayer? = lock.withLock {
            self.cropRect = cropRect
            self.latestSurface = ioSurface
            return self.surfaceLayer
        }
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsGravity = .resizeAspect
        layer.contentsRect = CGRect(x: cropRect.x, y: cropRect.y, width: cropRect.width, height: cropRect.height)
        layer.contents = ioSurface
        CATransaction.commit()
    }

    @MainActor
    public func clear() {
        let layer: CALayer? = lock.withLock {
            self.latestSurface = nil
            return self.surfaceLayer
        }
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = nil
        layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        CATransaction.commit()
    }
}

public final class FlippedLayerHostNSView: NSView {
    public override var isFlipped: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.isGeometryFlipped = true
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = NSColor.clear.cgColor
        layer.isOpaque = false
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return layer
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    public override func layout() {
        super.layout()
        updateBackingScale()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = scale
        CATransaction.commit()
    }
}

public struct StudioIOSurfaceMonitorView: NSViewRepresentable {
    public let bridge: MacMonitorRenderBridge
    public let cropRect: NormalizedCropRect

    public init(bridge: MacMonitorRenderBridge, cropRect: NormalizedCropRect) {
        self.bridge = bridge
        self.cropRect = cropRect
    }

    public func makeNSView(context: Context) -> FlippedLayerHostNSView {
        let view = FlippedLayerHostNSView(frame: .zero)
        view.wantsLayer = true
        if let layer = view.layer {
            bridge.attach(layer: layer, cropRect: cropRect)
        }
        return view
    }

    public func updateNSView(_ nsView: FlippedLayerHostNSView, context: Context) {
        if let layer = nsView.layer {
            if bridge.surfaceLayer !== layer {
                bridge.attach(layer: layer, cropRect: cropRect)
            } else {
                bridge.updateCropRect(cropRect)
            }
        }
    }
}

public struct MacMonitorAndMinimapView: View {
    @Bindable var controller: MacStudioController

    @State private var marqueeStartNormalized: CGPoint?
    @State private var marqueeCurrentNormalized: CGPoint?
    @State private var minimapDragOffset: CGSize = .zero
    @State private var isDraggingMinimap: Bool = false
    @State private var minimapResizeStartWidth: Double?
    @State private var cropPanPreviousPoint: CGPoint?

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    private var targetAspectRatio: CGFloat {
        let dims = controller.captureParameters.outputDimensions
        guard dims.height > 0 else { return 16.0 / 9.0 }
        return CGFloat(dims.width) / CGFloat(dims.height)
    }

    public var body: some View {
        GeometryReader { outerGeo in
            let containerSize = outerGeo.size
            let fittedRect = Self.aspectFitRect(aspect: targetAspectRatio, in: containerSize, inset: 14)

            ZStack(alignment: .topLeading) {
                // Broadcast Dark Studio Backdrop
                LinearGradient(
                    colors: [Color(red: 0.06, green: 0.07, blue: 0.09), Color(red: 0.03, green: 0.035, blue: 0.045)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Video Canvas + Ghost Frame + Aspect-Locked Marquee Overlay
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black)

                    if controller.isRemoteIPhoneSelected
                        && controller.previewTelemetry.transportMode == .lanvidPrivate
                        && (controller.monitorRenderBridge.hasActiveSurface || controller.currentCroppedMonitorCGImage != nil) {
                        StudioIOSurfaceMonitorView(
                            bridge: controller.monitorRenderBridge,
                            cropRect: controller.cropRect
                        )
                        .frame(width: fittedRect.width, height: fittedRect.height)
                        .clipped()
                        .allowsHitTesting(false)
                    } else if let monitorImage = controller.currentCroppedMonitorCGImage {
                        Image(decorative: monitorImage, scale: 1.0, orientation: .up)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fittedRect.width, height: fittedRect.height)
                            .clipped()
                    } else {
                        placeholderSignalSlate(size: fittedRect.size)
                    }

                    // Semi-Transparent Ghost Frame («Призрак кадра») Reference Overlay
                    if let setup = controller.activeSetup,
                       setup.ghostOverlayEnabled,
                       let ghostCG = controller.activeGhostFrameCGImage {
                        Image(decorative: ghostCG, scale: 1.0, orientation: .up)
                            .resizable()
                            .interpolation(.high)
                            .opacity(setup.ghostOverlayOpacity)
                            .frame(width: fittedRect.width, height: fittedRect.height)
                            .allowsHitTesting(false)
                    }

                    // Interactive Mouse Drag Marquee + Double-Click Point Zoom + Scroll/Pinch Zoom NSView Overlay
                    MonitorMouseCanvasRepresentable(
                        onMarqueeProgress: { startPt, curPt in
                            marqueeStartNormalized = startPt
                            marqueeCurrentNormalized = curPt
                        },
                        onMarqueeCommit: { startPt, endPt in
                            marqueeStartNormalized = nil
                            marqueeCurrentNormalized = nil
                            controller.applyViewportMarqueeCrop(start: startPt, current: endPt)
                        },
                        onDoubleClickPoint: { normPt in
                            marqueeStartNormalized = nil
                            marqueeCurrentNormalized = nil
                            controller.doubleClickZoom(atViewportNormalizedPoint: normPt, factor: 2.0)
                        },
                        onZoomMultiplier: { multiplier, normPt in
                            controller.zoomUnifiedBy(multiplier: multiplier, atViewportNormalizedPoint: normPt)
                        }
                    )
                    .frame(width: fittedRect.width, height: fittedRect.height)

                    // Active Aspect-Locked Marquee Visual Feedback (clamped to +5x max crop)
                    if let mStart = marqueeStartNormalized,
                       let mCur = marqueeCurrentNormalized,
                       let rawPreview = NormalizedCropRect.fromAspectLockedMarquee(start: mStart, current: mCur) {
                        let minViewportSpan = max(
                            NormalizedCropRect.minNormalizedSpan,
                            (1.0 / (1.0 + UnifiedZoomState.maxAddedCropZoom)) / max(0.05, controller.cropRect.width)
                        )
                        let clampedSpan = max(minViewportSpan, rawPreview.width)
                        let center = rawPreview.center
                        let previewCrop = NormalizedCropRect(
                            x: Double(center.x) - clampedSpan * 0.5,
                            y: Double(center.y) - clampedSpan * 0.5,
                            width: clampedSpan,
                            height: clampedSpan
                        )
                        let rect = CGRect(
                            x: previewCrop.x * fittedRect.width,
                            y: previewCrop.y * fittedRect.height,
                            width: previewCrop.width * fittedRect.width,
                            height: previewCrop.height * fittedRect.height
                        )
                        ZStack {
                            Rectangle()
                                .fill(Color.cyan.opacity(0.18))
                            Rectangle()
                                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                                .foregroundStyle(Color.cyan)
                        }
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                    }

                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            controller.lifecycleState.canStop ? Color.red.opacity(0.85) : Color.white.opacity(0.14),
                            lineWidth: controller.lifecycleState.canStop ? 2.5 : 1.0
                        )
                        .allowsHitTesting(false)
                }
                .frame(width: fittedRect.width, height: fittedRect.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                .offset(x: fittedRect.minX, y: fittedRect.minY)

                // Top HUD Bar: Telemetry Pill (Left) + Crop Reset & Dedicated Full Screen Button (Right)
                HStack(alignment: .top, spacing: 10) {
                    telemetryHUDPill
                    Spacer(minLength: 8)
                    monitorTopRightControls
                }
                .padding(20)

                // Magnetic 4-Corner Snap Zone Targets (Visible while dragging Minimap)
                if isDraggingMinimap && controller.isMinimapVisible {
                    minimapCornerSnapZonesOverlay(in: containerSize)
                }

                // Full-Frame Minimap — Strictly visible ONLY when cropping is active (`cropRect.isCropped == true`)!
                if controller.isMinimapVisible {
                    minimapOverlayCard(in: containerSize)
                }
            }
        }
    }

    // MARK: - Telemetry HUD & Top-Right Monitor Controls

    private var telemetryHUDPill: some View {
        let tel = controller.previewTelemetry
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(transportBadgeColor(tel.transportMode))
                        .frame(width: 8, height: 8)
                    Text(tel.transportMode.localizedName(using: controller.l10n))
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(transportBadgeColor(tel.transportMode).opacity(0.18), in: Capsule())

                Text("\(tel.actualWidth)×\(tel.actualHeight)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))

                Text("·")
                    .foregroundStyle(.secondary)

                Text(String(format: "%.1f fps", tel.actualFPS))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))

                if controller.isRemoteIPhoneSelected {
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text("\(controller.tr(.previewNetworkBitrate)): \(tel.networkBitrate.formattedLabel(using: controller.l10n))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(tel.networkBitrate == .unavailableForLANVid ? .secondary : .primary)

                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(hudLatencySummary(for: tel))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .help(controller.tr(.previewLatencyLabel))
                }

                Text("·")
                    .foregroundStyle(.secondary)
                Text(controller.tr(.sdrRec709PipelineBadge))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.cyan)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())

            if controller.isRemoteIPhoneSelected && controller.remotePublicLANVidConfig.isEnabled {
                Label(
                    controller.tr(.publicLANVidBadgeLiveFormat, controller.remotePublicLANVidConfig.preset.displayLabel),
                    systemImage: "dot.radiowaves.left.and.right"
                )
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    private func hudLatencySummary(for tel: PreviewTelemetry) -> String {
        let modeText = controller.previewLatencyConfig.mode.localizedName(using: controller.l10n)
        let msValue: Int
        if tel.rttMilliseconds > 0 {
            msValue = Int(tel.rttMilliseconds.rounded())
        } else if controller.previewLatencyConfig.mode == .manual {
            msValue = controller.previewLatencyConfig.manualMilliseconds
        } else {
            msValue = 0
        }
        return "\(modeText) · \(controller.tr(.previewLatencyMsFormat, msValue))"
    }

    private var monitorTopRightControls: some View {
        HStack(spacing: 8) {
            if controller.cropRect.isCropped {
                Button {
                    controller.resetCrop()
                } label: {
                    Label(
                        "\(controller.tr(.cropResetButton)) (Esc)",
                        systemImage: "arrow.up.left.and.down.right.magnifyingglass"
                    )
                    .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan.opacity(0.85))
                .controlSize(.small)
            }

            // Dedicated Full Screen Button (Section 9.1)
            Button {
                toggleWindowFullScreen()
            } label: {
                Label(
                    controller.isMonitorFullScreen
                        ? controller.tr(.monitorExitFullScreen)
                        : controller.tr(.monitorEnterFullScreen),
                    systemImage: controller.isMonitorFullScreen
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                )
                .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
            .controlSize(.small)
        }
    }

    private func toggleWindowFullScreen() {
        controller.isMonitorFullScreen.toggle()
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            let isNativeFS = window.styleMask.contains(.fullScreen)
            if controller.isMonitorFullScreen != isNativeFS {
                window.toggleFullScreen(nil)
            }
        }
    }

    private func placeholderSignalSlate(size: CGSize) -> some View {
        VStack(spacing: 12) {
            Image(systemName: controller.isRemoteIPhoneSelected ? "iphone.radiowaves.left.and.right" : "video.fill")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.white.opacity(0.45))

            Text(controller.activeSourceDescriptor?.displayName ?? controller.tr(.appTitleMac))
                .font(.headline)
                .foregroundStyle(.white.opacity(0.85))

            Text(
                controller.isRemoteIPhoneSelected
                    ? controller.tr(.previewTransportLANVidPrivate)
                    : "\(controller.captureParameters.outputDimensions.width)×\(controller.captureParameters.outputDimensions.height) · \(controller.tr(.sdrRec709PipelineBadge))"
            )
            .font(.caption)
            .foregroundStyle(.white.opacity(0.5))
        }
        .frame(width: size.width, height: size.height)
    }

    private func transportBadgeColor(_ mode: PreviewTransportMode) -> Color {
        switch mode {
        case .lanvidPrivate: return .green
        case .jpegFallback: return .orange
        case .localCameraDirect: return .cyan
        }
    }

    // MARK: - Interactive Minimap Overlay, 4-Corner Magnetic Snapping & Edge Resize

    private func minimapCornerSnapZonesOverlay(in containerSize: CGSize) -> some View {
        let previewCorner = controller.minimapDragPreviewCorner ?? controller.minimapLayout.pinnedCorner
        let cardWidth = CGFloat(controller.minimapLayout.widthPoints)
        let cardHeight = max(84.0, cardWidth / max(0.55, targetAspectRatio)) + 30.0

        return ForEach(MinimapCorner.allCases, id: \.rawValue) { corner in
            let origin = Self.minimapOrigin(
                for: corner,
                cardSize: CGSize(width: cardWidth, height: cardHeight),
                in: containerSize
            )
            let isHighlighted = (corner == previewCorner)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isHighlighted ? Color.cyan : Color.white.opacity(0.25),
                    style: StrokeStyle(lineWidth: isHighlighted ? 2.5 : 1.2, dash: [6, 4])
                )
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isHighlighted ? Color.cyan.opacity(0.16) : Color.white.opacity(0.04))
                )
                .overlay {
                    Text(corner.localizedName(using: controller.l10n))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHighlighted ? Color.cyan : Color.white.opacity(0.55))
                }
                .frame(width: cardWidth, height: cardHeight)
                .offset(x: origin.x, y: origin.y)
                .allowsHitTesting(false)
        }
    }

    private func minimapOverlayCard(in containerSize: CGSize) -> some View {
        let thumbWidth = CGFloat(controller.minimapLayout.widthPoints)
        let thumbHeight = max(80.0, min(280.0, thumbWidth / max(0.56, targetAspectRatio)))
        let headerHeight: CGFloat = 28.0
        let cardSize = CGSize(width: thumbWidth, height: thumbHeight + headerHeight)
        let baseOrigin = Self.minimapOrigin(
            for: controller.minimapLayout.pinnedCorner,
            cardSize: cardSize,
            in: containerSize
        )
        let activeOrigin = CGPoint(
            x: min(max(12, baseOrigin.x + minimapDragOffset.width), max(12, containerSize.width - cardSize.width - 12)),
            y: min(max(56, baseOrigin.y + minimapDragOffset.height), max(56, containerSize.height - cardSize.height - 12))
        )

        let zState = controller.unifiedZoomState
        return VStack(spacing: 0) {
            // Draggable Minimap Header with +/- Zoom, Optical/Crop Mode & Reset Buttons
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Text(String(format: "%.1f×", zState.totalZoom))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(zState.isUsingCrop ? Color.orange : Color.green)

                    Text(zState.isUsingCrop ? controller.tr(.zoomCropTag) : controller.tr(.zoomOpticalTag))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(zState.isUsingCrop ? Color.orange : Color.green)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background((zState.isUsingCrop ? Color.orange : Color.green).opacity(0.18), in: Capsule())

                    Spacer(minLength: 4)

                    Button {
                        controller.zoomCropOut()
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .help(controller.tr(.cropZoomOutButton))

                    Button {
                        controller.zoomCropIn()
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .help(controller.tr(.cropZoomInButton))

                    Button {
                        controller.setUnifiedZoomFactor(controller.activeLens.clampZoom(1.0))
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(controller.tr(.cropResetButton))
                }

                // Optical vs Crop indicator bar inside the Zoom/Minimap window
                GeometryReader { barGeo in
                    let w = max(1.0, barGeo.size.width)
                    let splitX = w * zState.opticalSliderFraction
                    let fillW = w * zState.normalizedProgress
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(Color.green.opacity(0.28))
                                .frame(width: splitX)
                            Rectangle()
                                .fill(Color.orange.opacity(0.28))
                                .frame(width: max(0, w - splitX))
                        }
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(Color.green)
                                .frame(width: min(fillW, splitX))
                            Rectangle()
                                .fill(Color.orange)
                                .frame(width: max(0, fillW - splitX))
                        }
                        if zState.hasOpticalRange {
                            Rectangle()
                                .fill(Color.white.opacity(0.8))
                                .frame(width: 1.5, height: 5)
                                .offset(x: max(0, splitX - 0.75))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 3.5)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(height: headerHeight + 5)
            .background(Color.black.opacity(0.78))
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        isDraggingMinimap = true
                        minimapDragOffset = value.translation
                        let centerPoint = CGPoint(
                            x: baseOrigin.x + value.translation.width + cardSize.width * 0.5,
                            y: baseOrigin.y + value.translation.height + cardSize.height * 0.5
                        )
                        controller.minimapDragPreviewCorner = MinimapCorner.nearestCorner(
                            for: centerPoint,
                            in: containerSize
                        )
                    }
                    .onEnded { value in
                        let finalCenter = CGPoint(
                            x: baseOrigin.x + value.translation.width + cardSize.width * 0.5,
                            y: baseOrigin.y + value.translation.height + cardSize.height * 0.5
                        )
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            isDraggingMinimap = false
                            minimapDragOffset = .zero
                            controller.snapMinimap(forDropPoint: finalCenter, in: containerSize)
                        }
                    }
            )

            // Full-Frame Thumbnail + Semi-Transparent Draggable Crop Viewport Rectangle
            ZStack(alignment: .topLeading) {
                if let fullCG = controller.currentFullFrameCGImage {
                    Image(decorative: fullCG, scale: 1.0, orientation: .up)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: thumbWidth, height: thumbHeight)
                } else {
                    Rectangle()
                        .fill(Color(white: 0.14))
                        .frame(width: thumbWidth, height: thumbHeight)
                }

                // Dimmed surroundings outside active crop
                Color.black.opacity(0.45)
                    .frame(width: thumbWidth, height: thumbHeight)

                let vpRect = CGRect(
                    x: controller.cropRect.x * thumbWidth,
                    y: controller.cropRect.y * thumbHeight,
                    width: controller.cropRect.width * thumbWidth,
                    height: controller.cropRect.height * thumbHeight
                )

                // Bright translucent active crop viewport rectangle
                ZStack {
                    Rectangle()
                        .fill(Color.cyan.opacity(0.22))
                    Rectangle()
                        .strokeBorder(Color.cyan, lineWidth: 1.8)
                }
                .frame(width: max(12, vpRect.width), height: max(12, vpRect.height))
                .offset(x: vpRect.minX, y: vpRect.minY)
            }
            .frame(width: thumbWidth, height: thumbHeight)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if let prev = cropPanPreviousPoint {
                            let dx = Double((value.location.x - prev.x) / max(1, thumbWidth))
                            let dy = Double((value.location.y - prev.y) / max(1, thumbHeight))
                            controller.panCrop(deltaX: dx, deltaY: dy)
                        } else {
                            // Clicking outside current rect jumps center smoothly toward click if far
                            let normClick = CGPoint(
                                x: min(max(0, value.location.x / max(1, thumbWidth)), 1),
                                y: min(max(0, value.location.y / max(1, thumbHeight)), 1)
                            )
                            let curRect = controller.cropRect.cgRect
                            if !curRect.contains(normClick) {
                                controller.recenterCrop(at: normClick)
                            }
                        }
                        cropPanPreviousPoint = value.location
                    }
                    .onEnded { _ in
                        cropPanPreviousPoint = nil
                    }
            )
            .overlay(alignment: minimapResizeHandleAlignment) {
                // Edge / Corner Drag Resize Handle
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.black.opacity(0.65))
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .frame(width: 20, height: 20)
                .padding(4)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            if minimapResizeStartWidth == nil {
                                minimapResizeStartWidth = controller.minimapLayout.widthPoints
                            }
                            let startW = minimapResizeStartWidth ?? controller.minimapLayout.widthPoints
                            let sign: Double = (controller.minimapLayout.pinnedCorner == .topTrailing || controller.minimapLayout.pinnedCorner == .bottomTrailing)
                                ? -1.0
                                : 1.0
                            let proposed = startW + sign * Double(value.translation.width)
                            controller.resizeMinimap(toWidth: proposed)
                        }
                        .onEnded { _ in
                            minimapResizeStartWidth = nil
                        }
                )
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isDraggingMinimap ? Color.cyan : Color.white.opacity(0.28), lineWidth: isDraggingMinimap ? 2.0 : 1.0)
        )
        .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
        .offset(x: activeOrigin.x, y: activeOrigin.y)
    }

    private var minimapResizeHandleAlignment: Alignment {
        switch controller.minimapLayout.pinnedCorner {
        case .topLeading, .bottomLeading:
            return .bottomTrailing
        case .topTrailing, .bottomTrailing:
            return .bottomLeading
        }
    }

    private static func minimapOrigin(
        for corner: MinimapCorner,
        cardSize: CGSize,
        in containerSize: CGSize
    ) -> CGPoint {
        let padX: CGFloat = 22.0
        let topPadY: CGFloat = 68.0
        let bottomPadY: CGFloat = 22.0
        let rightX = max(padX, containerSize.width - cardSize.width - padX)
        let bottomY = max(topPadY, containerSize.height - cardSize.height - bottomPadY)

        switch corner {
        case .topLeading:
            return CGPoint(x: padX, y: topPadY)
        case .topTrailing:
            return CGPoint(x: rightX, y: topPadY)
        case .bottomLeading:
            return CGPoint(x: padX, y: bottomY)
        case .bottomTrailing:
            return CGPoint(x: rightX, y: bottomY)
        }
    }

    private static func aspectFitRect(aspect: CGFloat, in container: CGSize, inset: CGFloat) -> CGRect {
        let availW = max(60, container.width - inset * 2)
        let availH = max(60, container.height - inset * 2)
        let safeAspect = max(0.2, aspect)

        let fitW: CGFloat
        let fitH: CGFloat
        if (availW / availH) > safeAspect {
            fitH = availH
            fitW = availH * safeAspect
        } else {
            fitW = availW
            fitH = availW / safeAspect
        }
        return CGRect(
            x: (container.width - fitW) * 0.5,
            y: (container.height - fitH) * 0.5,
            width: fitW,
            height: fitH
        )
    }
}

// MARK: - AppKit Mouse Marquee + Instant Double-Click Point Zoom Overlay

private struct MonitorMouseCanvasRepresentable: NSViewRepresentable {
    var onMarqueeProgress: (CGPoint, CGPoint) -> Void
    var onMarqueeCommit: (CGPoint, CGPoint) -> Void
    var onDoubleClickPoint: (CGPoint) -> Void
    var onZoomMultiplier: (Double, CGPoint) -> Void

    func makeNSView(context: Context) -> MonitorMouseNSView {
        let view = MonitorMouseNSView()
        view.onMarqueeProgress = onMarqueeProgress
        view.onMarqueeCommit = onMarqueeCommit
        view.onDoubleClickPoint = onDoubleClickPoint
        view.onZoomMultiplier = onZoomMultiplier
        return view
    }

    func updateNSView(_ nsView: MonitorMouseNSView, context: Context) {
        nsView.onMarqueeProgress = onMarqueeProgress
        nsView.onMarqueeCommit = onMarqueeCommit
        nsView.onDoubleClickPoint = onDoubleClickPoint
        nsView.onZoomMultiplier = onZoomMultiplier
    }

    final class MonitorMouseNSView: NSView {
        var onMarqueeProgress: ((CGPoint, CGPoint) -> Void)?
        var onMarqueeCommit: ((CGPoint, CGPoint) -> Void)?
        var onDoubleClickPoint: ((CGPoint) -> Void)?
        var onZoomMultiplier: ((Double, CGPoint) -> Void)?

        private var dragStartNormalized: CGPoint?
        private var isDraggingMarquee = false

        override var isFlipped: Bool { true }

        private func normalizedPoint(for event: NSEvent) -> CGPoint {
            let local = convert(event.locationInWindow, from: nil)
            let w = max(1.0, bounds.width)
            let h = max(1.0, bounds.height)
            return CGPoint(
                x: min(max(0.0, local.x / w), 1.0),
                y: min(max(0.0, local.y / h), 1.0)
            )
        }

        override func mouseDown(with event: NSEvent) {
            let pt = normalizedPoint(for: event)
            if event.clickCount >= 2 {
                dragStartNormalized = nil
                isDraggingMarquee = false
                onDoubleClickPoint?(pt)
                return
            }
            dragStartNormalized = pt
            isDraggingMarquee = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = dragStartNormalized else { return }
            let cur = normalizedPoint(for: event)
            isDraggingMarquee = true
            onMarqueeProgress?(start, cur)
        }

        override func mouseUp(with event: NSEvent) {
            guard let start = dragStartNormalized else { return }
            let end = normalizedPoint(for: event)
            dragStartNormalized = nil
            if isDraggingMarquee {
                isDraggingMarquee = false
                onMarqueeCommit?(start, end)
            }
        }

        override func scrollWheel(with event: NSEvent) {
            let dy = event.scrollingDeltaY
            guard abs(dy) > 0.001 else {
                super.scrollWheel(with: event)
                return
            }
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.0035 : 0.035
            let clampedExponent = max(-0.18, min(0.18, dy * sensitivity))
            let multiplier = exp(clampedExponent)
            onZoomMultiplier?(multiplier, normalizedPoint(for: event))
        }

        override func magnify(with event: NSEvent) {
            let factor = max(0.5, 1.0 + event.magnification)
            onZoomMultiplier?(factor, normalizedPoint(for: event))
        }
    }
}
#endif

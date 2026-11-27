import SwiftUI
import AVFoundation
import CoreGraphics
import StudioCore

public enum CameraPreviewFramingMode: String, CaseIterable, Codable, Equatable, Sendable {
    case aspectFill
    case aspectFit
}

#if canImport(UIKit)
import UIKit

public final class CameraPreviewLayerUIView: UIView {
    public override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    public var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        // Guaranteed by `layerClass` override above
        layer as! AVCaptureVideoPreviewLayer
    }

    public var currentZoomProvider: (() -> Double)?
    public var onPinchZoomChanged: ((Double) -> Void)?
    public var onTapFocusPoint: ((CGPoint, CGPoint) -> Void)?

    private var pinchStartZoom: Double = 1.0
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private weak var observedDevice: AVCaptureDevice?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        videoPreviewLayer.videoGravity = .resizeAspectFill

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOrientationNotification),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        rotationObservation?.invalidate()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        videoPreviewLayer.frame = bounds
        syncRotationCoordinatorAndPreviewAngle()
    }

    public func bind(session: AVCaptureSession, framingMode: CameraPreviewFramingMode) {
        if videoPreviewLayer.session !== session {
            videoPreviewLayer.session = session
        }
        let targetGravity: AVLayerVideoGravity = (framingMode == .aspectFill) ? .resizeAspectFill : .resizeAspect
        if videoPreviewLayer.videoGravity != targetGravity {
            videoPreviewLayer.videoGravity = targetGravity
        }
        syncRotationCoordinatorAndPreviewAngle()
    }

    public func syncRotationCoordinatorAndPreviewAngle() {
        let activeDevice = (videoPreviewLayer.session?.inputs.compactMap { $0 as? AVCaptureDeviceInput }.first)?.device

        if let device = activeDevice {
            if observedDevice !== device || rotationCoordinator == nil {
                rotationObservation?.invalidate()
                observedDevice = device
                let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: videoPreviewLayer)
                rotationCoordinator = coordinator
                applyPreviewRotationAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
                rotationObservation = coordinator.observe(
                    \.videoRotationAngleForHorizonLevelPreview,
                    options: [.new]
                ) { [weak self] coord, _ in
                    let angle = coord.videoRotationAngleForHorizonLevelPreview
                    DispatchQueue.main.async {
                        self?.applyPreviewRotationAngle(angle)
                    }
                }
            } else if let coordinator = rotationCoordinator {
                applyPreviewRotationAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
            }
        } else {
            // Fallback angle when running on iOS Simulator without a hardware AVCaptureDeviceInput
            let fallbackAngle = fallbackRotationAngleFromWindowScene()
            applyPreviewRotationAngle(fallbackAngle)
        }
    }

    private func applyPreviewRotationAngle(_ angle: CGFloat) {
        guard let connection = videoPreviewLayer.connection else { return }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private func fallbackRotationAngleFromWindowScene() -> CGFloat {
        guard let scene = window?.windowScene else { return 90.0 }
        switch scene.effectiveGeometry.interfaceOrientation {
        case .portrait:
            return 90.0
        case .portraitUpsideDown:
            return 270.0
        case .landscapeRight:
            return 0.0
        case .landscapeLeft:
            return 180.0
        case .unknown:
            return 90.0
        @unknown default:
            return 90.0
        }
    }

    @objc private func handleOrientationNotification() {
        syncRotationCoordinatorAndPreviewAngle()
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchStartZoom = currentZoomProvider?() ?? 1.0
        case .changed:
            let proposed = pinchStartZoom * Double(recognizer.scale)
            onPinchZoomChanged?(proposed)
        default:
            break
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let viewPoint = recognizer.location(in: self)
        let devicePoint = videoPreviewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
        let normalizedViewPoint = CGPoint(
            x: bounds.width > 0 ? (viewPoint.x / bounds.width) : 0.5,
            y: bounds.height > 0 ? (viewPoint.y / bounds.height) : 0.5
        )
        onTapFocusPoint?(devicePoint, normalizedViewPoint)
    }
}

private struct UIKitCameraPreviewRepresentable: UIViewRepresentable {
    let captureSession: AVCaptureSession
    let framingMode: CameraPreviewFramingMode
    let activeLensID: String
    let currentZoomFactor: Double
    let onPinchZoomChanged: (Double) -> Void
    let onTapFocusPoint: (CGPoint, CGPoint) -> Void

    func makeUIView(context: Context) -> CameraPreviewLayerUIView {
        let view = CameraPreviewLayerUIView(frame: .zero)
        view.currentZoomProvider = { currentZoomFactor }
        view.onPinchZoomChanged = onPinchZoomChanged
        view.onTapFocusPoint = onTapFocusPoint
        view.bind(session: captureSession, framingMode: framingMode)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewLayerUIView, context: Context) {
        _ = activeLensID
        uiView.currentZoomProvider = { currentZoomFactor }
        uiView.onPinchZoomChanged = onPinchZoomChanged
        uiView.onTapFocusPoint = onTapFocusPoint
        uiView.bind(session: captureSession, framingMode: framingMode)
    }
}
#endif

public struct FullscreenCameraPreviewView: View {
    public let captureSession: AVCaptureSession
    public let framingMode: CameraPreviewFramingMode
    public let activeLensID: String
    public let currentZoomFactor: Double
    public let fallbackPreviewImage: CGImage?
    public let cropRect: NormalizedCropRect
    public let onPinchZoomChanged: (Double) -> Void
    public let onTapFocusPoint: (CGPoint, CGPoint) -> Void

    @State private var focusReticleNormalizedLocation: CGPoint?
    @State private var focusReticleHideTask: Task<Void, Never>?

    public init(
        captureSession: AVCaptureSession,
        framingMode: CameraPreviewFramingMode = .aspectFill,
        activeLensID: String,
        currentZoomFactor: Double,
        fallbackPreviewImage: CGImage? = nil,
        cropRect: NormalizedCropRect = .fullFrame,
        onPinchZoomChanged: @escaping (Double) -> Void = { _ in },
        onTapFocusPoint: @escaping (CGPoint, CGPoint) -> Void = { _, _ in }
    ) {
        self.captureSession = captureSession
        self.framingMode = framingMode
        self.activeLensID = activeLensID
        self.currentZoomFactor = currentZoomFactor
        self.fallbackPreviewImage = fallbackPreviewImage
        self.cropRect = cropRect
        self.onPinchZoomChanged = onPinchZoomChanged
        self.onTapFocusPoint = onTapFocusPoint
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                #if canImport(UIKit)
                UIKitCameraPreviewRepresentable(
                    captureSession: captureSession,
                    framingMode: framingMode,
                    activeLensID: activeLensID,
                    currentZoomFactor: currentZoomFactor,
                    onPinchZoomChanged: onPinchZoomChanged,
                    onTapFocusPoint: { devicePoint, normalizedViewPoint in
                        showFocusReticle(at: normalizedViewPoint)
                        onTapFocusPoint(devicePoint, normalizedViewPoint)
                    }
                )
                #endif

                // Simulator / headless SDR preview frame overlay when AVCaptureDeviceInput is absent
                if let cgImage = fallbackPreviewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: framingMode == .aspectFill ? .fill : .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .allowsHitTesting(false)
                }

                // Subtle remote Mac crop-guide frame when Mac operator has framed a cropped region
                if cropRect.isCropped {
                    let rectW = geo.size.width * cropRect.width
                    let rectH = geo.size.height * cropRect.height
                    let centerX = geo.size.width * (cropRect.x + cropRect.width * 0.5)
                    let centerY = geo.size.height * (cropRect.y + cropRect.height * 0.5)

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.yellow.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .frame(width: rectW, height: rectH)
                        .position(x: centerX, y: centerY)
                        .allowsHitTesting(false)
                }

                // Focus / Exposure tap reticle
                if let focusLoc = focusReticleNormalizedLocation {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.yellow, lineWidth: 1.8)
                        .frame(width: 68, height: 68)
                        .position(
                            x: focusLoc.x * geo.size.width,
                            y: focusLoc.y * geo.size.height
                        )
                        .transition(.scale(scale: 1.25).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
    }

    private func showFocusReticle(at normalizedPoint: CGPoint) {
        focusReticleHideTask?.cancel()
        withAnimation(.spring(response: 0.22, dampingFraction: 0.75)) {
            focusReticleNormalizedLocation = normalizedPoint
        }
        focusReticleHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                focusReticleNormalizedLocation = nil
            }
        }
    }
}

import SwiftUI
import StudioCore
import StudioLANVid
import StudioMedia
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public struct StudioIOSRootView: View {
    @Bindable public var controller: IOSCameraStudioController
    private let startHardwareOnAppear: Bool

    public init() {
        self.controller = IOSCameraStudioController(
            autoStartNetworkServices: false,
            autoStartHardwareCapture: false
        )
        self.startHardwareOnAppear = true
    }

    public init(
        controller: IOSCameraStudioController,
        startHardwareOnAppear: Bool = true
    ) {
        self.controller = controller
        self.startHardwareOnAppear = startHardwareOnAppear
    }

    public var body: some View {
        let l10n = controller.l10n

        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                // 1. Edge-to-Edge Fullscreen SDR Camera Preview
                FullscreenCameraPreviewView(
                    captureSession: controller.cameraManager.captureSession,
                    framingMode: controller.previewFramingMode,
                    activeLensID: controller.captureParameters.lensID,
                    currentZoomFactor: controller.unifiedZoomState.totalZoom,
                    fallbackPreviewImage: controller.latestLocalPreviewCGImage,
                    cropRect: controller.cropRect,
                    onPinchZoomChanged: { zoom in
                        controller.setUnifiedZoomFactor(zoom)
                    },
                    onTapFocusPoint: { devicePoint, _ in
                        controller.focusAndExpose(atDevicePoint: devicePoint)
                    }
                )

                // 2. Minimal Floating Top Zoom / Crop Pill (only shown when zoomed or cropped)
                VStack {
                    topFloatingBadges(l10n: l10n)
                        .padding(.top, max(10, geo.safeAreaInsets.top + 4))
                        .padding(.horizontal, 16)
                    Spacer()
                }

                // 3. Bottom Adaptive Liquid Glass Control Panel (constant width, dynamic content height)
                LiquidGlassBottomPanel(
                    controller: controller,
                    containerSize: geo.size
                )
                .padding(.bottom, geo.safeAreaInsets.bottom > 0 ? 4 : 12)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.dark)
        .onAppear {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
        .task {
            guard startHardwareOnAppear else { return }
            controller.startNetworkServices()
            await controller.requestPermissionsAndStartHardwareCapture()
        }
        .sheet(isPresented: $controller.isSettingsPresented) {
            IOSSettingsSheet(controller: controller)
        }
        .sheet(isPresented: $controller.isPairingModalPresented) {
            IOSPairingConfirmationSheet(controller: controller)
        }
        .alert(
            l10n.tr(.recordCancelConfirmTitle),
            isPresented: $controller.isShowingCancelTakeConfirmation
        ) {
            Button(l10n.tr(.recordCancelConfirmDestructive), role: .destructive) {
                controller.confirmCancelRecording()
            }
            Button(l10n.tr(.recordKeepRecordingButton), role: .cancel) {
                controller.dismissCancelConfirmation()
            }
        } message: {
            Text(l10n.tr(.recordCancelConfirmMessage))
        }
    }

    @ViewBuilder
    private func topFloatingBadges(l10n: LocalizationManager) -> some View {
        let zState = controller.unifiedZoomState
        let defaultZoom = controller.activePhysicalLens.clampZoom(1.0)
        let hasZoom = abs(zState.totalZoom - defaultZoom) > 0.03 || zState.isUsingCrop

        if hasZoom {
            Button {
                controller.setUnifiedZoomFactor(defaultZoom)
            } label: {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 11, weight: .bold))
                        Text(String(format: "%.1f×", zState.totalZoom))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                        Text(zState.isUsingCrop ? l10n.tr(.zoomCropTag) : l10n.tr(.zoomOpticalTag))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(zState.isUsingCrop ? .orange : .green)

                    GeometryReader { geo in
                        let w = max(1.0, geo.size.width)
                        let splitX = w * zState.opticalSliderFraction
                        let fillW = w * zState.normalizedProgress
                        ZStack(alignment: .leading) {
                            HStack(spacing: 0) {
                                Rectangle().fill(Color.green.opacity(0.30)).frame(width: splitX)
                                Rectangle().fill(Color.orange.opacity(0.30)).frame(width: max(0, w - splitX))
                            }
                            HStack(spacing: 0) {
                                Rectangle().fill(Color.green).frame(width: min(fillW, splitX))
                                Rectangle().fill(Color.orange).frame(width: max(0, fillW - splitX))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(width: 90, height: 3)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .studioLiquidGlassPill(isActive: true, activeTint: zState.isUsingCrop ? .orange : .green)
            }
            .buttonStyle(.plain)
        }
    }
}

import SwiftUI
import StudioCore

@MainActor
public struct LiquidGlassBottomPanel: View {
    @Bindable public var controller: IOSCameraStudioController
    public let containerSize: CGSize

    public init(controller: IOSCameraStudioController, containerSize: CGSize) {
        self.controller = controller
        self.containerSize = containerSize
    }

    private var layoutMetrics: LiquidGlassBottomPanelMetrics {
        LiquidGlassBottomPanelLayoutCalculator.computeMetrics(
            containerSize: containerSize,
            connectionStatus: controller.connectionStatus,
            hasPendingPairingPrompt: controller.pendingPairingRequest != nil,
            isPublicLANVidEnabled: controller.publicLANVidConfig.isEnabled,
            lifecycleState: controller.lifecycleState,
            hasActiveStatusBanner: controller.statusBanner != nil
        )
    }

    public var body: some View {
        let metrics = layoutMetrics
        let l10n = controller.l10n

        VStack(alignment: .leading, spacing: 10) {
            // 1. Header Row: Connection Status + Public LANVid Indicator + Language Globe + Settings Gear
            headerRow(l10n: l10n)

            // 2. Conditional Pending 6-Digit Pairing Banner
            if let prompt = controller.pendingPairingRequest {
                pendingPairingBanner(prompt: prompt, l10n: l10n)
            }

            // 3. Quick Capture Parameters Row (Physical Lenses + Resolution + FPS + Codec/Bitrate + Orientation)
            quickCaptureParametersRow(l10n: l10n)

            // 4. Conditional Connected Mac Summary Strip (expands height smoothly; width stays constant!)
            if case .connected(_, let macName) = controller.connectionStatus {
                connectedMacSummaryStrip(macName: macName, l10n: l10n)
            }

            Divider()
                .overlay(Color.white.opacity(0.16))

            // 5. Recording Transport Row (REC / Pause / Resume / Stop / Cancel + Live Monospaced Timer)
            recordingTransportRow(l10n: l10n)

            // 6. Conditional Status / Error / Take Saved Banner
            if let banner = controller.statusBanner {
                statusBannerRow(banner: banner, l10n: l10n)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        // STRICT SECTION 10.2 RULE: Constant horizontal width across disconnected/connected states,
        // while vertical height dynamically adapts to active rows!
        .frame(width: metrics.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .studioLiquidGlassPanel(cornerRadius: metrics.cornerRadius)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: metrics.visibleRows)
    }

    // MARK: - 1. Header Row

    @ViewBuilder
    private func headerRow(l10n: LocalizationManager) -> some View {
        HStack(spacing: 8) {
            connectionStatusBadge(l10n: l10n)

            Spacer(minLength: 4)

            publicLANVidIndicatorBadge(l10n: l10n)

            // Globe Language Selector (English default, Українська, Русский — independent iPhone persistence)
            Menu {
                Section(l10n.tr(.languageMenuTitle)) {
                    ForEach(StudioLanguage.allCases, id: \.self) { lang in
                        Button {
                            controller.selectLanguage(lang)
                        } label: {
                            HStack {
                                Text("\(lang.displayName) (\(lang.shortCodeLabel))")
                                if controller.selectedLanguage == lang {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.system(size: 14, weight: .semibold))
                    Text(controller.selectedLanguage.shortCodeLabel)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .studioLiquidGlassPill()
            }
            .accessibilityLabel(l10n.tr(.languageMenuTitle))

            // Dedicated Settings Button
            Button {
                controller.isSettingsPresented = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .studioLiquidGlassPill()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.tr(.settingsTitle))
        }
    }

    @ViewBuilder
    private func connectionStatusBadge(l10n: LocalizationManager) -> some View {
        switch controller.connectionStatus {
        case .disconnected:
            Button {
                controller.selectedSettingsSection = .deviceAndPairing
                controller.isSettingsPresented = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(l10n.tr(.connectionStateDisconnected))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .studioLiquidGlassPill()
            }
            .buttonStyle(.plain)

        case .connecting, .awaitingPIN:
            Button {
                if controller.pendingPairingRequest != nil {
                    controller.isPairingModalPresented = true
                } else {
                    controller.selectedSettingsSection = .deviceAndPairing
                    controller.isSettingsPresented = true
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                    Text(l10n.tr(.connectionStatePairing))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .studioLiquidGlassPill(isActive: true, activeTint: .orange)
            }
            .buttonStyle(.plain)

        case .connected(_, let macName):
            Menu {
                Button {
                    controller.selectedSettingsSection = .deviceAndPairing
                    controller.isSettingsPresented = true
                } label: {
                    Label(l10n.tr(.settingsTitle), systemImage: "iphone.radiowaves.left.and.right")
                }

                Button {
                    controller.selectedSettingsSection = .remoteMixer
                    controller.isSettingsPresented = true
                } label: {
                    Label(l10n.tr(.remoteMixerTitle), systemImage: "slider.vertical.3")
                }

                Divider()

                Button(role: .destructive) {
                    controller.disconnectFromMac()
                } label: {
                    Label(l10n.tr(.pairingDisconnectFromMacButton), systemImage: "wifi.slash")
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Image(systemName: controller.activeRouteCategory.isWired ? "cable.connector.horizontal" : "wifi")
                        .font(.system(size: 11, weight: .semibold))
                    Text(l10n.tr(.connectionConnectedToFormat, macName))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .studioLiquidGlassPill(isActive: true, activeTint: .green)
            }
        }
    }

    @ViewBuilder
    private func publicLANVidIndicatorBadge(l10n: LocalizationManager) -> some View {
        let pub = controller.publicLANVidConfig
        Button {
            controller.selectedSettingsSection = .lanvidStreaming
            controller.isSettingsPresented = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: pub.isEnabled ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 11, weight: .bold))
                if pub.isEnabled {
                    Text(l10n.tr(.publicLANVidBadgeLiveFormat, shortPresetBadge(pub.preset)))
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    if pub.activeClientCount > 0 {
                        Text("· \(pub.activeClientCount)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                } else {
                    Text(l10n.tr(.publicLANVidBadgeOff))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(pub.isEnabled ? Color.white : Color.white.opacity(0.65))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .studioLiquidGlassPill(isActive: pub.isEnabled, activeTint: .cyan)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2. Pending Pairing Banner

    @ViewBuilder
    private func pendingPairingBanner(prompt: PendingPairingPrompt, l10n: LocalizationManager) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "key.radiowaves.forward.fill")
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(l10n.tr(.pairingConfirmSheetTitle)) · \(prompt.requestingMacName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Text(l10n.tr(.pairingConfirmCodeMessageFormat, prompt.pinCode))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)
            }
            Spacer()
            Button(l10n.tr(.confirmButton)) {
                controller.isPairingModalPresented = true
            }
            .font(.caption.weight(.bold))
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 3. Quick Capture Parameters Row

    @ViewBuilder
    private func quickCaptureParametersRow(l10n: LocalizationManager) -> some View {
        let params = controller.captureParameters
        let isLockedByRec = !controller.lifecycleState.canStartRecording

        VStack(alignment: .leading, spacing: 8) {
            // Physical Lens Selector (`0.5×`, `1×`, `2×`/`3×`/`5×`, `Front`) + Optical Zoom Badge
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(controller.capabilityMatrix.lenses) { lens in
                        let isSelected = (lens.id == params.lensID)
                        Button {
                            controller.selectLens(lens.id)
                        } label: {
                            HStack(spacing: 3) {
                                Text(lens.kind.shortBadgeLabel)
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                if isSelected && params.cameraZoomFactor > 1.02 {
                                    Text(String(format: "%.1f×", params.cameraZoomFactor))
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .opacity(0.9)
                                }
                            }
                            .foregroundStyle(isSelected ? Color.yellow : Color.white.opacity(0.88))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .studioLiquidGlassPill(isActive: isSelected, activeTint: .yellow)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLockedByRec)
                    }

                    // Orientation Quick Toggle Pill (`Landscape` / `Portrait`)
                    Button {
                        let nextOrientation: CaptureOrientation = (params.orientation == .landscape) ? .portrait : .landscape
                        controller.selectOrientation(nextOrientation)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: params.orientation == .landscape ? "rectangle.ratio.16.to.9" : "rectangle.portrait")
                                .font(.system(size: 11, weight: .semibold))
                            Text(params.orientation.localizedName(using: l10n))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .studioLiquidGlassPill()
                    }
                    .buttonStyle(.plain)
                    .disabled(isLockedByRec)
                }
            }

            // Quick Resolution · FPS · Codec & Bitrate · SDR Badge Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // Resolution Menu
                    Menu {
                        ForEach(controller.availableResolutionsForActiveLens, id: \.self) { res in
                            Button {
                                controller.selectResolution(res)
                            } label: {
                                HStack {
                                    Text(res.localizedName(using: l10n))
                                    if res == params.resolution {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        quickParameterChip(text: shortResolutionLabel(params.resolution))
                    }
                    .disabled(isLockedByRec)

                    // FPS Menu
                    Menu {
                        ForEach(controller.availableFPSForActiveSelection, id: \.self) { fps in
                            Button {
                                controller.selectFPS(fps)
                            } label: {
                                HStack {
                                    Text(l10n.tr(.fpsFormat, fps))
                                    if fps == params.fps {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        quickParameterChip(text: l10n.tr(.fpsFormat, params.fps))
                    }
                    .disabled(isLockedByRec)

                    // Codec + Target Mbps Menu
                    Menu {
                        Section(l10n.tr(.captureVideoCodec)) {
                            ForEach(controller.availableCodecsForActiveLens, id: \.self) { codec in
                                Button {
                                    controller.selectCodec(codec)
                                } label: {
                                    HStack {
                                        Text(codec.localizedName(using: l10n))
                                        if codec == params.codec {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                        Section(l10n.tr(.captureTargetBitrate)) {
                            ForEach(controller.availableBitratesMbpsForActiveSelection, id: \.self) { mbps in
                                Button {
                                    controller.selectTargetBitrateMbps(mbps)
                                } label: {
                                    HStack {
                                        Text(l10n.tr(.bitrateMbpsFormat, mbps))
                                        if mbps == params.targetBitrateMbps {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        quickParameterChip(
                            text: "\(shortCodecLabel(params.codec)) · \(l10n.tr(.bitrateMbpsFormat, params.targetBitrateMbps))"
                        )
                    }
                    .disabled(isLockedByRec)

                    // SDR Rec.709 Pipeline Badge
                    Text(l10n.tr(.sdrRec709PipelineBadge))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private func quickParameterChip(text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .bold))
                .opacity(0.7)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .studioLiquidGlassPill()
    }

    // MARK: - 4. Connected Mac Summary Strip

    @ViewBuilder
    private func connectedMacSummaryStrip(macName: String, l10n: LocalizationManager) -> some View {
        let _ = macName
        HStack(spacing: 8) {
            Image(systemName: controller.pairedLANVidActive ? "bolt.horizontal.fill" : "photo.tv")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(controller.pairedLANVidActive ? .green : .orange)

            Text(
                controller.pairedLANVidActive
                    ? "\(l10n.tr(.previewTransportLANVidPrivate)) · \(controller.previewMatchesRecordingQuality ? "\(controller.captureParameters.resolution.localizedName(using: l10n)) · \(l10n.tr(.fpsFormat, controller.captureParameters.fps))" : controller.pairedPreviewPreset.localizedName(using: l10n))"
                    : l10n.tr(.previewTransportJPEGFallback)
            )
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.88))
            .lineLimit(1)

            Spacer(minLength: 4)

            // Save Destination Quick Switcher Pill (`Mac Folder` vs `iPhone Photos`)
            Menu {
                ForEach(SaveDestination.allCases, id: \.self) { dest in
                    Button {
                        controller.setSaveDestination(dest)
                    } label: {
                        HStack {
                            Text(dest.localizedName(using: l10n))
                            if controller.saveOptions.destination == dest {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: controller.saveOptions.destination == .macFolder ? "folder.fill" : "photo.on.rectangle.angled")
                        .font(.system(size: 10, weight: .semibold))
                    Text(controller.saveOptions.destination.localizedName(using: l10n))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .studioLiquidGlassPill()
            }

            // Quick Remote Mixer Shortcut
            Button {
                controller.selectedSettingsSection = .remoteMixer
                controller.isSettingsPresented = true
            } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .studioLiquidGlassPill()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.tr(.remoteMixerTitle))
        }
    }

    // MARK: - 5. Recording Transport Row

    @ViewBuilder
    private func recordingTransportRow(l10n: LocalizationManager) -> some View {
        let state = controller.lifecycleState

        HStack(spacing: 12) {
            // Left: Live Monospaced Timecode & Lifecycle Status
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(recordingDotColor(for: state))
                        .frame(width: 8, height: 8)
                    Text(IOSCameraStudioController.formatElapsedTime(controller.recordingElapsedSeconds))
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }

                Text(lifecycleStatusText(for: state, l10n: l10n))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            // Right: Context-Aware Transport Controls
            switch state {
            case .idle:
                Button {
                    controller.startRecording()
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 11, height: 11)
                        Text(l10n.tr(.recordStartButton))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Color.red, in: Capsule())
                    .shadow(color: Color.red.opacity(0.45), radius: 10, x: 0, y: 4)
                }
                .buttonStyle(.plain)
                .disabled(!controller.diskSpaceStatus.canContinueRecording)

            case .preparing, .recording, .paused, .cancellingConfirmation:
                HStack(spacing: 8) {
                    // Pause / Resume Button
                    if state.canPause {
                        Button {
                            controller.pauseRecording()
                        } label: {
                            Label(l10n.tr(.recordPauseButton), systemImage: "pause.fill")
                                .labelStyle(.iconOnly)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .studioLiquidGlassPill(isActive: true, activeTint: .yellow)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.tr(.recordPauseButton))
                    } else if state.canResume {
                        Button {
                            controller.resumeRecording()
                        } label: {
                            Label(l10n.tr(.recordResumeButton), systemImage: "play.fill")
                                .labelStyle(.iconOnly)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 40, height: 40)
                                .background(Color.yellow, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.tr(.recordResumeButton))
                    }

                    // Stop Button
                    if state.canStop {
                        Button {
                            Task {
                                await controller.stopRecording()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 12, weight: .bold))
                                Text(l10n.tr(.recordStopButton))
                                    .font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .background(Color.red, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    // Cancel Take Button (always opens confirmation alert first!)
                    if state.canCancel {
                        Button {
                            controller.requestCancelRecording()
                        } label: {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 38, height: 40)
                                .studioLiquidGlassPill()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.tr(.recordCancelButton))
                    }
                }

            case .finalizingTransfer(_, let progress), .processingAudioAndMuxing(_, let progress):
                HStack(spacing: 8) {
                    ProgressView(value: min(1.0, max(0.05, progress)))
                        .progressViewStyle(.linear)
                        .frame(width: 84)
                        .tint(.cyan)
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
            }
        }
    }

    // MARK: - 6. Status / Error / Take Banner Row

    @ViewBuilder
    private func statusBannerRow(banner: IOSStatusBannerMessage, l10n: LocalizationManager) -> some View {
        HStack(spacing: 8) {
            Image(systemName: bannerIcon(banner.severity))
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(bannerTint(banner.severity))

            Text(banner.message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)

            Spacer(minLength: 4)

            if let retryID = banner.retryIncompleteTakeID {
                Button(l10n.tr(.retryButton)) {
                    Task {
                        await controller.retryIncompleteTake(id: retryID)
                    }
                }
                .font(.system(size: 11, weight: .bold))
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.mini)
            }

            Button {
                controller.statusBanner = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.tr(.dismissButton))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(bannerTint(banner.severity).opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Formatting Helpers

    private func shortPresetBadge(_ preset: PreviewPreset) -> String {
        switch preset {
        case .p480Light: return "480p"
        case .p720Smooth: return "720p"
        case .p1080Detailed: return "1080p"
        case .p1440_2K: return "2K"
        case .p2160_4K: return "4K"
        }
    }

    private func shortResolutionLabel(_ res: CaptureResolution) -> String {
        switch res {
        case .r480p: return "480p"
        case .r720p: return "720p"
        case .r1080p: return "1080p"
        case .r1440p: return "1440p"
        case .r2160p: return "4K"
        }
    }

    private func shortCodecLabel(_ codec: VideoCodecOption) -> String {
        switch codec {
        case .h264: return "H.264"
        case .h264Compatible: return "H.264 Compat"
        case .hevc: return "HEVC"
        }
    }

    private func recordingDotColor(for state: RecordingLifecycleState) -> Color {
        switch state {
        case .idle:
            return .white.opacity(0.45)
        case .preparing:
            return .orange
        case .recording:
            return .red
        case .paused, .cancellingConfirmation:
            return .yellow
        case .finalizingTransfer, .processingAudioAndMuxing:
            return .cyan
        }
    }

    private func lifecycleStatusText(for state: RecordingLifecycleState, l10n: LocalizationManager) -> String {
        switch state {
        case .idle:
            let destLabel = controller.isConnected
                ? controller.saveOptions.destination.localizedName(using: l10n)
                : l10n.tr(.saveDestinationIPhonePhotos)
            return "\(l10n.tr(.lifecycleIdle)) · \(destLabel)"
        case .preparing:
            return l10n.tr(.lifecyclePreparing)
        case .recording:
            return l10n.tr(.lifecycleRecording)
        case .paused:
            return l10n.tr(.lifecyclePaused)
        case .cancellingConfirmation:
            return l10n.tr(.recordCancelConfirmTitle)
        case .finalizingTransfer:
            return l10n.tr(.lifecycleFinalizingTransfer)
        case .processingAudioAndMuxing:
            return l10n.tr(.lifecycleProcessingAudioAndMuxing)
        }
    }

    private func bannerIcon(_ severity: IOSStatusBannerMessage.Severity) -> String {
        switch severity {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func bannerTint(_ severity: IOSStatusBannerMessage.Severity) -> Color {
        switch severity {
        case .info: return .cyan
        case .success: return .green
        case .warning: return .yellow
        case .error: return .red
        }
    }
}

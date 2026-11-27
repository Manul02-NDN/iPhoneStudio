#if os(macOS)
import SwiftUI
import StudioCore
import StudioMedia

// MARK: - Right Collapsible Inspector (`MacInspectorView`: `Camera | Mixer` Switcher)

public struct MacInspectorView: View {
    @Bindable var controller: MacStudioController

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top `Camera / Mixer` Segmented Switcher (Section 9.2)
            Picker("", selection: $controller.selectedInspectorTab) {
                Text(controller.tr(.inspectorTabCamera)).tag(InspectorTabSelection.camera)
                Text(controller.tr(.inspectorTabMixer)).tag(InspectorTabSelection.mixer)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            switch controller.selectedInspectorTab {
            case .camera:
                MacCameraInspectorPanelsView(controller: controller)
            case .mixer:
                MacMixerInspectorView(controller: controller)
            }
        }
        .frame(width: 368)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

// MARK: - Camera Tab: 4 Grouped Panels (Capture, Preview, Zoom, Save — Section 9.3 & 9.4)

private struct MacCameraInspectorPanelsView: View {
    @Bindable var controller: MacStudioController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                capturePanelCard
                previewPanelCard
                zoomPanelCard
                savePanelCard
            }
            .padding(12)
        }
    }

    // 1. Capture (Съёмка) Panel
    private var capturePanelCard: some View {
        StudioInspectorCard(
            title: controller.tr(.panelCaptureTitle),
            icon: "camera.aperture",
            badgeText: controller.tr(.sdrRec709PipelineBadge)
        ) {
            VStack(alignment: .leading, spacing: 10) {
                // Physical Lens
                InspectorLabeledRow(label: controller.tr(.capturePhysicalLens)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.captureParameters.lensID },
                            set: { controller.setPhysicalLens($0) }
                        )
                    ) {
                        ForEach(controller.availableLenses) { lens in
                            Text(lens.localizedName(using: controller.l10n)).tag(lens.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                // Orientation (Landscape / Portrait)
                InspectorLabeledRow(label: controller.tr(.captureOrientation)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.captureParameters.orientation },
                            set: { controller.setCaptureOrientation($0) }
                        )
                    ) {
                        ForEach(CaptureOrientation.allCases, id: \.rawValue) { ori in
                            Text(ori.localizedName(using: controller.l10n)).tag(ori)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                Toggle(
                    controller.tr(.captureAutoRotateToggle),
                    isOn: Binding(
                        get: { controller.captureParameters.autoRotateOrientation },
                        set: { controller.setAutoRotateOrientation($0) }
                    )
                )
                .font(.caption)
                .disabled(!controller.canModifyCaptureConfiguration || !controller.isRemoteIPhoneSelected)

                // Resolution (Human-readable localized names)
                InspectorLabeledRow(label: controller.tr(.captureResolution)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.captureParameters.resolution },
                            set: { controller.setCaptureResolution($0) }
                        )
                    ) {
                        ForEach(controller.availableResolutions, id: \.rawValue) { res in
                            Text(res.localizedName(using: controller.l10n)).tag(res)
                        }
                    }
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                // Frame Rate (Dynamic per lens & resolution)
                InspectorLabeledRow(label: controller.tr(.captureFrameRate)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.captureParameters.fps },
                            set: { controller.setCaptureFPS($0) }
                        )
                    ) {
                        ForEach(controller.availableFPSList, id: \.self) { fps in
                            Text(controller.tr(.fpsFormat, fps)).tag(fps)
                        }
                    }
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                // Video Codec (`H.264`, `H.264 Compatibility`, `HEVC`)
                InspectorLabeledRow(label: controller.tr(.captureVideoCodec)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.captureParameters.codec },
                            set: { controller.setCaptureCodec($0) }
                        )
                    ) {
                        ForEach(controller.availableCodecs, id: \.rawValue) { codec in
                            Text(codec.localizedName(using: controller.l10n)).tag(codec)
                        }
                    }
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                // Numeric Target Bitrate (Mbps)
                InspectorLabeledRow(label: controller.tr(.captureTargetBitrate)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.captureParameters.targetBitrateMbps },
                            set: { controller.setTargetBitrateMbps($0) }
                        )
                    ) {
                        ForEach(controller.availableBitratesMbps, id: \.self) { mbps in
                            Text(controller.tr(.bitrateMbpsFormat, mbps)).tag(mbps)
                        }
                    }
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration)
                }
            }
        }
    }

    // 2. Preview & LANVid (Предпросмотр) Panel
    private var previewPanelCard: some View {
        let tel = controller.previewTelemetry
        return StudioInspectorCard(
            title: controller.tr(.panelPreviewTitle),
            icon: "dot.radiowaves.left.and.right",
            badgeText: tel.transportMode.localizedName(using: controller.l10n)
        ) {
            VStack(alignment: .leading, spacing: 10) {
                InspectorLabeledRow(label: controller.tr(.previewPresetLabel)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.previewPreset.clamped(to: controller.captureParameters.resolution) },
                            set: { controller.setPreviewPreset($0) }
                        )
                    ) {
                        ForEach(controller.allowedPreviewPresets, id: \.rawValue) { preset in
                            Text(preset.localizedName(using: controller.l10n)).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .disabled(controller.previewMatchesRecordingQuality)
                }

                Toggle(
                    controller.tr(.previewMatchRecordingQualityToggle),
                    isOn: Binding(
                        get: { controller.previewMatchesRecordingQuality },
                        set: { controller.setPreviewMatchesRecordingQuality($0) }
                    )
                )
                .font(.caption)

                Divider()

                InspectorLabeledRow(label: controller.tr(.previewLatencyLabel)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.previewLatencyConfig.mode },
                            set: { controller.setPreviewLatencyMode($0) }
                        )
                    ) {
                        ForEach(PreviewLatencyMode.allCases, id: \.rawValue) { mode in
                            Text(mode.localizedName(using: controller.l10n)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                if controller.previewLatencyConfig.mode == .manual {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(controller.previewLatencyConfig.manualMilliseconds) },
                                set: { controller.setPreviewManualLatencyMs(Int($0.rounded())) }
                            ),
                            in: Double(PreviewLatencyConfig.minManualMilliseconds)...Double(PreviewLatencyConfig.maxManualMilliseconds),
                            step: 1.0
                        )
                        .controlSize(.small)

                        Text(controller.tr(.previewLatencyMsFormat, controller.previewLatencyConfig.manualMilliseconds))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .frame(width: 56, alignment: .trailing)
                    }

                    if let latencyWarning = controller.manualLatencyWarningMessage {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                            Text(latencyWarning)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(7)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    }
                } else {
                    HStack {
                        Spacer()
                        Text("\(controller.tr(.previewLatencyModeAuto)) · \(controller.tr(.previewLatencyMsFormat, Int(max(0.0, tel.rttMilliseconds).rounded())))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                    GridRow {
                        Text(controller.tr(.previewActualResolution))
                            .foregroundStyle(.secondary)
                        Text("\(tel.actualWidth)×\(tel.actualHeight)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    GridRow {
                        Text(controller.tr(.previewActualFPS))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f fps", tel.actualFPS))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    GridRow {
                        Text(controller.tr(.previewNetworkBitrate))
                            .foregroundStyle(.secondary)
                        // Live LANVid / JPEG network bitrate (measured Mbps when streaming, Unavailable before stream)
                        Text(
                            controller.isRemoteIPhoneSelected
                                ? tel.networkBitrate.formattedLabel(using: controller.l10n)
                                : "—"
                        )
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    GridRow {
                        Text(controller.tr(.previewDroppedStaleFrames))
                            .foregroundStyle(.secondary)
                        Text("\(tel.droppedStaleFrames)")
                            .font(.system(size: 11, design: .monospaced))
                    }
                }
                .font(.caption)
            }
        }
    }

    // 3. Zoom & Composition (Зум) Panel
    private var zoomPanelCard: some View {
        let zState = controller.unifiedZoomState
        return StudioInspectorCard(
            title: controller.tr(.panelZoomTitle),
            icon: "plus.magnifyingglass",
            badgeText: String(format: "%.1f×", zState.totalZoom)
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(controller.tr(.cameraOpticalZoomLabel))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text(
                            zState.isUsingCrop
                                ? String(format: "%@ %.1f× + %@ +%.1f×", controller.tr(.zoomOpticalTag), zState.opticalZoom, controller.tr(.zoomCropTag), zState.addedCropZoom)
                                : String(format: "%@ %.1f×", controller.tr(.zoomOpticalTag), zState.opticalZoom)
                        )
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(zState.isUsingCrop ? Color.orange : Color.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((zState.isUsingCrop ? Color.orange : Color.green).opacity(0.16), in: Capsule())

                        Spacer()
                        Button("1.0×") {
                            controller.setUnifiedZoomFactor(controller.activeLens.clampZoom(1.0))
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }

                    Slider(
                        value: Binding(
                            get: { zState.totalZoom },
                            set: { controller.setUnifiedZoomFactor($0) }
                        ),
                        in: zState.opticalMin...zState.totalMax
                    )
                    .tint(zState.isUsingCrop ? .orange : .green)

                    // Optical vs Crop Zone Indicator Bar
                    GeometryReader { geo in
                        let w = max(1.0, geo.size.width)
                        let splitX = w * zState.opticalSliderFraction
                        let fillW = w * zState.normalizedProgress
                        ZStack(alignment: .leading) {
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(Color.green.opacity(0.24))
                                    .frame(width: splitX)
                                Rectangle()
                                    .fill(Color.orange.opacity(0.24))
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
                                    .fill(Color.white.opacity(0.85))
                                    .frame(width: 2, height: 7)
                                    .offset(x: max(0, splitX - 1))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 5)

                    HStack {
                        if zState.hasOpticalRange {
                            Text("\(controller.tr(.zoomOpticalTag)): \(String(format: "%.1f–%.1f×", zState.opticalMin, zState.opticalMax))")
                                .foregroundStyle(.green)
                        }
                        Spacer()
                        Text("\(controller.tr(.zoomCropTag)): +\(String(format: "%.0f×", UnifiedZoomState.maxAddedCropZoom)) max")
                            .foregroundStyle(.orange)
                    }
                    .font(.system(size: 9.5, weight: .medium))
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            controller.cropRect.isCropped
                                ? controller.tr(.cropStatusActive)
                                : controller.tr(.cropStatusFullFrame)
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(controller.cropRect.isCropped ? .orange : .secondary)

                        Text(controller.tr(.zoomScrollHint))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        controller.zoomCropOut()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .controlSize(.small)
                    .disabled(zState.totalZoom <= zState.opticalMin + 0.01)

                    Button {
                        controller.zoomCropIn()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .controlSize(.small)
                    .disabled(zState.totalZoom >= zState.totalMax - 0.01)

                    Button(controller.tr(.cropResetButton)) {
                        controller.resetCrop()
                    }
                    .controlSize(.small)
                    .disabled(!controller.cropRect.isCropped)
                }
            }
        }
    }

    // 4. Save (Сохранение) Panel
    private var savePanelCard: some View {
        StudioInspectorCard(
            title: controller.tr(.panelSaveTitle),
            icon: "externaldrive.fill.badge.checkmark",
            badgeText: nil
        ) {
            VStack(alignment: .leading, spacing: 10) {
                InspectorLabeledRow(label: controller.tr(.saveDestinationLabel)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { controller.saveOptions.destination },
                            set: { controller.setSaveDestination($0) }
                        )
                    ) {
                        Text(controller.tr(.saveDestinationMacFolder)).tag(SaveDestination.macFolder)
                        if controller.isRemoteIPhoneSelected {
                            Text(controller.tr(.saveDestinationIPhonePhotos)).tag(SaveDestination.iPhonePhotos)
                        }
                    }
                    .labelsHidden()
                    .disabled(!controller.canModifyCaptureConfiguration || !controller.isRemoteIPhoneSelected)
                }

                InspectorLabeledRow(label: controller.tr(.saveCustomFileNameLabel)) {
                    TextField(
                        controller.tr(.saveCustomFileNamePlaceholder),
                        text: Binding(
                            get: { controller.saveOptions.customFileNamePrefix },
                            set: { controller.setCustomFileNamePrefix($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                Divider()

                Toggle(
                    controller.tr(.saveCompactH264AACToggle),
                    isOn: Binding(
                        get: { controller.saveOptions.compactH264AACMode },
                        set: { controller.setCompactH264AACMode($0) }
                    )
                )
                .font(.caption)
                .disabled(!controller.canModifyCaptureConfiguration)

                Toggle(
                    controller.tr(.saveSeparateSourceStemsToggle),
                    isOn: Binding(
                        get: { controller.saveOptions.saveSeparateSourceStems48k24bit },
                        set: { controller.setSaveSeparateSourceStems($0) }
                    )
                )
                .font(.caption)
                .disabled(!controller.canModifyCaptureConfiguration)

                if controller.saveOptions.destination == .macFolder || !controller.isRemoteIPhoneSelected {
                    Toggle(
                        controller.tr(.saveKeepFullFrameWhenCroppedToggle),
                        isOn: Binding(
                            get: { controller.saveOptions.keepFullFrameWhenCropped },
                            set: { controller.setKeepFullFrameWhenCropped($0) }
                        )
                    )
                    .font(.caption)
                    .disabled(!controller.canModifyCaptureConfiguration)
                }
            }
        }
    }
}

// MARK: - Mixer Tab: Source Cards (`+` / `×`, Mono vs Stereo Meters, Red Mute / Yellow Solo, Keep Speech, Expandable Balance & Delay) + Pinned Bottom `Stereo Out`

private struct MacMixerInspectorView: View {
    @Bindable var controller: MacStudioController

    var body: some View {
        VStack(spacing: 0) {
            // Mixer Header: `+` Add Source + Live Monitoring & Output Device
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(controller.tr(.mixerPanelTitle))
                        .font(.subheadline.bold())
                    Spacer()
                    Menu {
                        let devices = controller.mixerState.availableInputDevices
                        if !devices.isEmpty {
                            ForEach(devices) { dev in
                                let title = dev.isIPhoneMicrophone ? controller.tr(.mixerIPhoneMicrophoneName) : dev.name
                                let channelCount = max(dev.monoInputs.count, dev.stereoInputs.isEmpty ? 0 : dev.stereoInputs.count + 1)
                                Button {
                                    _ = controller.addAudioSource(deviceID: dev.id)
                                } label: {
                                    Label("\(title) (\(channelCount) ch)", systemImage: dev.isIPhoneMicrophone ? "iphone" : "mic.fill")
                                }
                            }
                            Divider()
                        }
                        Button {
                            controller.refreshDevices()
                        } label: {
                            Label(controller.tr(.mixerRefreshDevicesButton), systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Label(controller.tr(.mixerAddSourceButton), systemImage: "plus")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.black.opacity(0.14))

            Divider()

            // Scrollable Audio Source Strip Cards
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(controller.mixerState.sources) { source in
                        MixerSourceCardView(controller: controller, source: source)
                    }
                }
                .padding(12)
            }

            Divider()

            // Pinned Bottom Master `Stereo Out` Section (Section 9.6)
            pinnedMasterStereoOutPanel
        }
    }

    private var pinnedMasterStereoOutPanel: some View {
        let mFrame = controller.latestMeterFrame
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(controller.tr(.mixerMasterStereoOutTitle), systemImage: "speaker.wave.3.fill")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text(String(format: "%.0f%%", controller.mixerState.masterVolume * 100.0))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            // Master Stereo L / R Level Meters
            VStack(spacing: 3) {
                StudioAudioMeterBarView(label: "L", peak: mFrame.masterLeftPeak, rms: mFrame.masterLeftRMS)
                StudioAudioMeterBarView(label: "R", peak: mFrame.masterRightPeak, rms: mFrame.masterRightRMS)
            }

            Slider(
                value: Binding(
                    get: { controller.mixerState.masterVolume },
                    set: { controller.setMasterVolume($0) }
                ),
                in: 0.0...1.5
            )
            .controlSize(.small)

            HStack(spacing: 8) {
                Picker(
                    controller.tr(.mixerMasterSampleRateLabel),
                    selection: Binding(
                        get: { controller.mixerState.masterSampleRate },
                        set: { controller.setMasterSampleRate($0) }
                    )
                ) {
                    ForEach(MasterSampleRate.allCases, id: \.rawValue) { sr in
                        Text(sr.localizedName(using: controller.l10n)).tag(sr)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 105)
                .disabled(!controller.canModifyCaptureConfiguration)

                Picker(
                    controller.tr(.mixerMasterOutputFormatLabel),
                    selection: Binding(
                        get: { controller.mixerState.masterAudioFormat },
                        set: { controller.setMasterAudioFormat($0) }
                    )
                ) {
                    ForEach(MasterAudioFormat.allCases, id: \.rawValue) { fmt in
                        Text(fmt.localizedName(using: controller.l10n)).tag(fmt)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .disabled(!controller.canModifyCaptureConfiguration)
            }

            Divider()

            // Live Audio Monitoring & Output Device Selector inside Stereo Out
            HStack(spacing: 8) {
                Toggle(
                    controller.tr(.mixerLiveMonitoringToggle),
                    isOn: Binding(
                        get: { controller.mixerState.monitoringEnabled },
                        set: { controller.setLiveMonitoring(enabled: $0) }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)

                Spacer(minLength: 4)

                if !controller.mixerState.availableOutputDevices.isEmpty {
                    Picker(
                        "",
                        selection: Binding(
                            get: {
                                controller.mixerState.monitoringOutputDeviceID
                                    ?? controller.mixerState.availableOutputDevices.first?.id
                                    ?? ""
                            },
                            set: { devID in
                                controller.setLiveMonitoring(
                                    enabled: controller.mixerState.monitoringEnabled,
                                    outputDeviceID: devID
                                )
                            }
                        )
                    ) {
                        ForEach(controller.mixerState.availableOutputDevices) { outDev in
                            Text(outDev.name).tag(outDev.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 165)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Individual Audio Source Strip Card (`MixerSourceCardView`, Section 6 & Section 9.5–9.6)

private struct MixerSourceCardView: View {
    @Bindable var controller: MacStudioController
    let source: MixerSourceChannel

    private var activeDeviceDescriptor: AudioDeviceDescriptor? {
        controller.mixerState.availableInputDevices.first(where: { $0.id == source.deviceID })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Card Header: Device Name + `×` Remove Button
            HStack(spacing: 6) {
                Image(systemName: source.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id ? "iphone" : "mic.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.cyan)
                Text(source.deviceName)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                Spacer()
                Button {
                    controller.removeAudioSource(id: source.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(controller.tr(.mixerRemoveSourceTooltip))
            }

            // Device Picker + Separate Mono / Overlapping Stereo Input Picker
            HStack(spacing: 6) {
                Picker(
                    "",
                    selection: Binding(
                        get: { source.deviceID },
                        set: { controller.selectSourceDevice(sourceID: source.id, deviceID: $0) }
                    )
                ) {
                    ForEach(controller.mixerState.availableInputDevices) { dev in
                        let title = dev.isIPhoneMicrophone ? controller.tr(.mixerIPhoneMicrophoneName) : dev.name
                        Text(title).tag(dev.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)

                Menu {
                    if let dev = activeDeviceDescriptor {
                        if !dev.monoInputs.isEmpty {
                            Section(controller.tr(.mixerMonoInputsGroup)) {
                                ForEach(dev.monoInputs, id: \.self) { monoSel in
                                    Button {
                                        controller.selectSourceInputChannel(sourceID: source.id, selection: monoSel)
                                    } label: {
                                        HStack {
                                            Text(monoSel.displayTitle)
                                            if source.inputSelection == monoSel {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        if !dev.stereoInputs.isEmpty {
                            Section(controller.tr(.mixerStereoPairsGroup)) {
                                ForEach(dev.stereoInputs, id: \.self) { stereoSel in
                                    Button {
                                        controller.selectSourceInputChannel(sourceID: source.id, selection: stereoSel)
                                    } label: {
                                        HStack {
                                            Text(stereoSel.displayTitle)
                                            if source.inputSelection == stereoSel {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(source.inputSelection.displayTitle)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .frame(maxWidth: 145)
            }

            // Level Meter: 1 Meter for Mono vs Separate Left & Right Meters for Stereo (Section 6.5)
            sourceLevelMeterView

            // Volume Slider + Red Mute + Yellow Solo
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { source.volume },
                        set: { controller.setSourceVolume(sourceID: source.id, volume: $0) }
                    ),
                    in: MixerSourceChannel.minVolume...MixerSourceChannel.maxVolume
                )
                .controlSize(.small)

                // Red Mute Button
                Button {
                    controller.toggleSourceMute(sourceID: source.id)
                } label: {
                    Text("M")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(width: 24, height: 22)
                        .background(
                            source.isMuted ? Color.red : Color.red.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .foregroundStyle(source.isMuted ? Color.white : Color.red)
                }
                .buttonStyle(.plain)
                .help(controller.tr(.mixerMuteButton))

                // Yellow Solo Button
                Button {
                    controller.toggleSourceSolo(sourceID: source.id)
                } label: {
                    Text("S")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(width: 24, height: 22)
                        .background(
                            source.isSoloed ? Color.yellow : Color.yellow.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .foregroundStyle(source.isSoloed ? Color.black : Color.yellow)
                }
                .buttonStyle(.plain)
                .help(controller.tr(.mixerSoloButton))
            }

            // «Оставить речь» (`Keep Speech`) Toggle + Disclosure Button for Pan/Balance & Delay
            HStack {
                Toggle(
                    controller.tr(.mixerKeepSpeechToggle),
                    isOn: Binding(
                        get: { source.keepSpeechEnabled },
                        set: { controller.setSourceKeepSpeech(sourceID: source.id, enabled: $0) }
                    )
                )
                .font(.caption)
                .controlSize(.mini)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        controller.toggleSourceExpandedInInspector(sourceID: source.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(
                            "\(source.inputSelection.isStereo ? controller.tr(.mixerBalanceLabel) : controller.tr(.mixerPanLabel)) / \(controller.tr(.mixerDelayMsLabel))"
                        )
                        Image(systemName: source.isExpandedInInspector ? "chevron.up" : "chevron.down")
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // Expandable Section Inside Card: Pan / Balance + Center Reset & −150..+150 ms Delay (Section 9.6)
            if source.isExpandedInInspector {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    // Pan (Mono) / Balance (Stereo) + Return to Center
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(source.inputSelection.isStereo ? controller.tr(.mixerBalanceLabel) : controller.tr(.mixerPanLabel))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(formatPanReadout(source.panOrBalance))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Button(controller.tr(.mixerCenterResetButton)) {
                                controller.resetSourcePanToCenter(sourceID: source.id)
                            }
                            .buttonStyle(.link)
                            .font(.caption2)
                            .disabled(abs(source.panOrBalance) < 1e-4)
                        }
                        Slider(
                            value: Binding(
                                get: { source.panOrBalance },
                                set: { controller.setSourcePanOrBalance(sourceID: source.id, value: $0) }
                            ),
                            in: -1.0...1.0
                        )
                        .controlSize(.mini)
                    }

                    // Delay Compensation: −150 ms ... +150 ms in 1 ms steps
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(controller.tr(.mixerDelayMsLabel))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%+d ms", source.delayMilliseconds))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(source.delayMilliseconds == 0 ? Color.secondary : Color.cyan)
                            Stepper(
                                "",
                                value: Binding(
                                    get: { source.delayMilliseconds },
                                    set: { controller.setSourceDelayMilliseconds(sourceID: source.id, delayMs: $0) }
                                ),
                                in: MixerSourceChannel.minDelayMs...MixerSourceChannel.maxDelayMs,
                                step: 1
                            )
                            .labelsHidden()
                            .controlSize(.mini)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(source.delayMilliseconds) },
                                set: { controller.setSourceDelayMilliseconds(sourceID: source.id, delayMs: Int($0.rounded())) }
                            ),
                            in: Double(MixerSourceChannel.minDelayMs)...Double(MixerSourceChannel.maxDelayMs),
                            step: 1.0
                        )
                        .controlSize(.mini)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    source.isMuted
                        ? Color.red.opacity(0.65)
                        : (source.isSoloed ? Color.yellow.opacity(0.75) : Color.white.opacity(0.10)),
                    lineWidth: 1.2
                )
        )
    }

    @ViewBuilder
    private var sourceLevelMeterView: some View {
        let reading = controller.latestMeterFrame.sourceMeters[source.id]
        if source.inputSelection.isStereo {
            let (lP, lR, rP, rR): (Float, Float, Float, Float) = {
                if case let .stereo(lp, lr, rp, rr) = reading {
                    return (lp, lr, rp, rr)
                }
                return (0, 0, 0, 0)
            }()
            VStack(spacing: 3) {
                StudioAudioMeterBarView(label: "L", peak: lP, rms: lR)
                StudioAudioMeterBarView(label: "R", peak: rP, rms: rR)
            }
        } else {
            let (p, r): (Float, Float) = {
                if case let .mono(pk, rm) = reading {
                    return (pk, rm)
                }
                return (0, 0)
            }()
            StudioAudioMeterBarView(label: "M", peak: p, rms: r)
        }
    }

    private func formatPanReadout(_ p: Double) -> String {
        if abs(p) < 0.02 { return "C" }
        if p < 0 { return String(format: "L%.0f", abs(p) * 100.0) }
        return String(format: "R%.0f", p * 100.0)
    }
}

// MARK: - Reusable Studio Level Meter & Card Primitives

public struct StudioAudioMeterBarView: View {
    let label: String
    let peak: Float
    let rms: Float

    public init(label: String, peak: Float, rms: Float) {
        self.label = label
        self.peak = peak
        self.rms = rms
    }

    private func normalizedLevel(_ linear: Float) -> CGFloat {
        guard linear > 0.0001 else { return 0.0 }
        let db = 20.0 * log10(Double(min(linear, 1.2)))
        let mapped = (db + 54.0) / 54.0
        return CGFloat(min(1.0, max(0.0, mapped)))
    }

    public var body: some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 11, alignment: .leading)

            GeometryReader { geo in
                let rmsWidth = geo.size.width * normalizedLevel(rms)
                let peakX = geo.size.width * normalizedLevel(peak)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.black.opacity(0.45))

                    LinearGradient(
                        colors: [.green, .yellow, .red],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: rmsWidth)
                    .clipShape(Capsule())

                    if peak > 0.001 {
                        Rectangle()
                            .fill(peak >= 0.98 ? Color.red : Color.white)
                            .frame(width: 2)
                            .offset(x: min(max(0, peakX - 1), max(0, geo.size.width - 2)))
                    }
                }
            }
            .frame(height: 7)
        }
    }
}

private struct StudioInspectorCard<Content: View>: View {
    let title: String
    let icon: String
    let badgeText: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.cyan.opacity(0.14), in: Capsule())
                }
            }

            content
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct InspectorLabeledRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 108, alignment: .leading)
            Spacer(minLength: 4)
            control
        }
    }
}
#endif

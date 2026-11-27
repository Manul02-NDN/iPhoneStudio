import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import StudioCore
import StudioLANVid
import StudioMedia

// MARK: - Streamed Movie File Transferable for `PhotosPicker` (Section 8.5)

struct PickedPhotosVideoTransferable: Transferable, Sendable {
    let fileURL: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("StudioPickedPhotosVideos", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dst = dir.appendingPathComponent("PhotosImport_\(UUID().uuidString.prefix(8)).\(ext)")
            if FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedPhotosVideoTransferable(fileURL: dst)
        }
    }
}

// MARK: - Dedicated iPhone Settings & Remote Mixer Sheet (`IOSSettingsSheet`, Section 10.4 & 10.5)

@MainActor
public struct IOSSettingsSheet: View {
    @Bindable public var controller: IOSCameraStudioController
    @Environment(\.dismiss) private var dismiss

    @State private var displayNameDraft: String = ""
    @State private var fileNamePrefixDraft: String = ""
    @State private var targetEndpointDraft: String = ""
    @State private var isScanningLANVidReceivers: Bool = false
    @State private var selectedPhotosItem: PhotosPickerItem?
    @State private var pendingDeleteIncompleteTakeID: UUID?
    @State private var isShowingUnpairConfirm: Bool = false

    public init(controller: IOSCameraStudioController) {
        self.controller = controller
    }

    public var body: some View {
        let l10n = controller.l10n

        NavigationStack {
            VStack(spacing: 0) {
                // Quick Section Jump Bar across all 5 Settings domains
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(IOSSettingsSection.allCases) { section in
                            let isSelected = (controller.selectedSettingsSection == section)
                            Button {
                                withAnimation(.snappy(duration: 0.22)) {
                                    controller.selectedSettingsSection = section
                                }
                            } label: {
                                Label(section.localizedTitle(using: l10n), systemImage: section.systemImage)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                Divider()

                Form {
                    switch controller.selectedSettingsSection {
                    case .camera:
                        cameraSettingsContent(l10n: l10n)
                    case .lanvidStreaming:
                        lanvidStreamingSettingsContent(l10n: l10n)
                    case .saveAndTransfer:
                        saveAndTransferSettingsContent(l10n: l10n)
                    case .remoteMixer:
                        IOSRemoteMixerSectionView(controller: controller)
                    case .deviceAndPairing:
                        deviceAndPairingSettingsContent(l10n: l10n)
                    }
                }
            }
            .navigationTitle(l10n.tr(.settingsTitle))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.tr(.doneButton)) {
                        controller.isSettingsPresented = false
                        dismiss()
                    }
                }
            }
            .onAppear {
                displayNameDraft = controller.displayName
                fileNamePrefixDraft = controller.saveOptions.customFileNamePrefix
                let pub = controller.publicLANVidConfig
                targetEndpointDraft = pub.targetHost.isEmpty ? "" : "\(pub.targetHost):\(pub.targetPort)"
            }
            .onChange(of: selectedPhotosItem) { _, newItem in
                guard let newItem else { return }
                handlePickedPhotosVideo(newItem)
            }
            .alert(
                l10n.tr(.incompleteTakeDeleteConfirmTitle),
                isPresented: Binding(
                    get: { pendingDeleteIncompleteTakeID != nil },
                    set: { if !$0 { pendingDeleteIncompleteTakeID = nil } }
                )
            ) {
                Button(l10n.tr(.deleteButton), role: .destructive) {
                    if let id = pendingDeleteIncompleteTakeID {
                        controller.deleteIncompleteTake(id: id)
                    }
                    pendingDeleteIncompleteTakeID = nil
                }
                Button(l10n.tr(.cancelButton), role: .cancel) {
                    pendingDeleteIncompleteTakeID = nil
                }
            } message: {
                Text(l10n.tr(.incompleteTakeDeleteConfirmMessage))
            }
            .alert(
                l10n.tr(.pairingResetUnpairButton),
                isPresented: $isShowingUnpairConfirm
            ) {
                Button(l10n.tr(.pairingResetUnpairButton), role: .destructive) {
                    controller.resetTrustedPairing()
                }
                Button(l10n.tr(.cancelButton), role: .cancel) {}
            } message: {
                Text(l10n.tr(.connectionStateDisconnected))
            }
        }
    }

    // MARK: - Section 1: Camera Parameters (Section 2 & 4.1)

    @ViewBuilder
    private func cameraSettingsContent(l10n: LocalizationManager) -> some View {
        let params = controller.captureParameters
        let activeLens = controller.activePhysicalLens
        let isLocked = !controller.lifecycleState.canStartRecording

        Section(l10n.tr(.panelCaptureTitle)) {
            Picker(
                l10n.tr(.capturePhysicalLens),
                selection: Binding(
                    get: { params.lensID },
                    set: { controller.selectLens($0) }
                )
            ) {
                ForEach(controller.capabilityMatrix.lenses) { lens in
                    Text(lens.localizedName(using: l10n)).tag(lens.id)
                }
            }
            .disabled(isLocked)

            Picker(
                l10n.tr(.captureOrientation),
                selection: Binding(
                    get: { params.orientation },
                    set: { controller.selectOrientation($0) }
                )
            ) {
                ForEach(CaptureOrientation.allCases, id: \.self) { orient in
                    Text(orient.localizedName(using: l10n)).tag(orient)
                }
            }
            .disabled(isLocked)

            Toggle(
                l10n.tr(.captureAutoRotateToggle),
                isOn: Binding(
                    get: { params.autoRotateOrientation },
                    set: { controller.setAutoRotateOrientation($0) }
                )
            )
            .disabled(isLocked)

            Picker(
                l10n.tr(.captureResolution),
                selection: Binding(
                    get: { params.resolution },
                    set: { controller.selectResolution($0) }
                )
            ) {
                ForEach(controller.availableResolutionsForActiveLens, id: \.self) { res in
                    Text(res.localizedName(using: l10n)).tag(res)
                }
            }
            .disabled(isLocked)

            Picker(
                l10n.tr(.captureFrameRate),
                selection: Binding(
                    get: { params.fps },
                    set: { controller.selectFPS($0) }
                )
            ) {
                ForEach(controller.availableFPSForActiveSelection, id: \.self) { fps in
                    Text(l10n.tr(.fpsFormat, fps)).tag(fps)
                }
            }
            .disabled(isLocked)

            Picker(
                l10n.tr(.captureVideoCodec),
                selection: Binding(
                    get: { params.codec },
                    set: { controller.selectCodec($0) }
                )
            ) {
                ForEach(controller.availableCodecsForActiveLens, id: \.self) { codec in
                    Text(codec.localizedName(using: l10n)).tag(codec)
                }
            }
            .disabled(isLocked)

            Picker(
                l10n.tr(.captureTargetBitrate),
                selection: Binding(
                    get: { params.targetBitrateMbps },
                    set: { controller.selectTargetBitrateMbps($0) }
                )
            ) {
                ForEach(controller.availableBitratesMbpsForActiveSelection, id: \.self) { mbps in
                    Text(l10n.tr(.bitrateMbpsFormat, mbps)).tag(mbps)
                }
            }
            .disabled(isLocked)

            HStack {
                Text(l10n.tr(.sdrRec709PipelineBadge))
                Spacer()
                Label(l10n.tr(.enabledLabel), systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
            }
        }

        Section(l10n.tr(.panelZoomTitle)) {
            let zState = controller.unifiedZoomState
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(l10n.tr(.cameraOpticalZoomLabel))
                    Spacer()
                    Text(
                        zState.isUsingCrop
                            ? String(format: "%@ %.1f× + %@ +%.1f×", l10n.tr(.zoomOpticalTag), zState.opticalZoom, l10n.tr(.zoomCropTag), zState.addedCropZoom)
                            : String(format: "%@ %.1f×", l10n.tr(.zoomOpticalTag), zState.opticalZoom)
                    )
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(zState.isUsingCrop ? .orange : .green)

                    Button("1.0×") {
                        controller.setUnifiedZoomFactor(activeLens.clampZoom(1.0))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(abs(zState.totalZoom - activeLens.clampZoom(1.0)) < 0.01)
                }

                Slider(
                    value: Binding(
                        get: { zState.totalZoom },
                        set: { controller.setUnifiedZoomFactor($0) }
                    ),
                    in: zState.opticalMin...zState.totalMax
                )
                .tint(zState.isUsingCrop ? .orange : .green)

                GeometryReader { geo in
                    let w = max(1.0, geo.size.width)
                    let splitX = w * zState.opticalSliderFraction
                    let fillW = w * zState.normalizedProgress
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            Rectangle().fill(Color.green.opacity(0.24)).frame(width: splitX)
                            Rectangle().fill(Color.orange.opacity(0.24)).frame(width: max(0, w - splitX))
                        }
                        HStack(spacing: 0) {
                            Rectangle().fill(Color.green).frame(width: min(fillW, splitX))
                            Rectangle().fill(Color.orange).frame(width: max(0, fillW - splitX))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 5)
            }

            Picker(
                l10n.tr(.panelPreviewTitle),
                selection: $controller.previewFramingMode
            ) {
                Text("Fill").tag(CameraPreviewFramingMode.aspectFill)
                Text("Fit").tag(CameraPreviewFramingMode.aspectFit)
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Section 2: Paired Private LANVid & Standalone Public LANVid Broadcast (Section 3)

    @ViewBuilder
    private func lanvidStreamingSettingsContent(l10n: LocalizationManager) -> some View {
        let pub = controller.publicLANVidConfig

        Section(l10n.tr(.panelPreviewTitle)) {
            HStack {
                Text(l10n.tr(.previewTransportLANVidPrivate))
                Spacer()
                Text(controller.pairedLANVidActive ? l10n.tr(.enabledLabel) : l10n.tr(.connectionStateDisconnected))
                    .foregroundStyle(controller.pairedLANVidActive ? .green : .secondary)
            }

            Toggle(
                l10n.tr(.previewMatchRecordingQualityToggle),
                isOn: Binding(
                    get: { controller.previewMatchesRecordingQuality },
                    set: { controller.setPreviewMatchesRecordingQuality($0) }
                )
            )

            HStack {
                Text(l10n.tr(.previewLatencyLabel))
                Spacer()
                Text(
                    controller.previewLatencyConfig.mode == .auto
                        ? l10n.tr(.previewLatencyModeAuto)
                        : "\(l10n.tr(.previewLatencyModeManual)) · \(l10n.tr(.previewLatencyMsFormat, controller.previewLatencyConfig.manualMilliseconds))"
                )
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            if controller.isConnected {
                HStack {
                    Text(l10n.tr(.previewPresetLabel))
                    Spacer()
                    Text(
                        controller.previewMatchesRecordingQuality
                            ? "\(controller.captureParameters.resolution.localizedName(using: l10n)) · \(l10n.tr(.fpsFormat, controller.captureParameters.fps))"
                            : controller.pairedPreviewPreset.localizedName(using: l10n)
                    )
                    .foregroundStyle(.secondary)
                }

                HStack {
                    Text(l10n.tr(.previewNetworkBitrate))
                    Spacer()
                    Text(controller.pairedLANVidTelemetry.networkBitrate.formattedLabel(using: l10n))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(controller.pairedLANVidTelemetry.networkBitrate == .unavailableForLANVid ? .secondary : .primary)
                }
            }
        }

        Section(l10n.tr(.publicLANVidBroadcastTitle)) {
            Toggle(
                l10n.tr(.publicLANVidBroadcastToggle),
                isOn: Binding(
                    get: { pub.isEnabled },
                    set: { controller.setPublicLANVidEnabled($0) }
                )
            )

            Picker(
                l10n.tr(.publicLANVidBroadcastQuality),
                selection: Binding(
                    get: { pub.preset },
                    set: { controller.setPublicLANVidPreset($0) }
                )
            ) {
                ForEach(PreviewPreset.allCases, id: \.self) { preset in
                    Text(preset.localizedName(using: l10n)).tag(preset)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.tr(.publicLANVidTargetReceiver))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Auto-discover or 192.168.x.x:5000", text: $targetEndpointDraft)
                        .font(.system(.subheadline, design: .monospaced))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit {
                            commitPublicLANVidTarget()
                        }
                    Button(l10n.tr(.saveButton)) {
                        commitPublicLANVidTarget()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Button {
                Task {
                    isScanningLANVidReceivers = true
                    defer { isScanningLANVidReceivers = false }
                    _ = await controller.scanPublicLANVidReceivers()
                }
            } label: {
                HStack {
                    Label(l10n.tr(.publicLANVidScanButton), systemImage: "dot.radiowaves.left.and.right")
                    Spacer()
                    if isScanningLANVidReceivers {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isScanningLANVidReceivers)

            if !pub.discoveredReceivers.isEmpty {
                ForEach(pub.discoveredReceivers) { rx in
                    let isSelectedTarget = (pub.targetHost == rx.ip && pub.targetPort == rx.port)
                    Button {
                        targetEndpointDraft = "\(rx.ip):\(rx.port)"
                        controller.setPublicLANVidTarget(host: rx.ip, port: rx.port)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelectedTarget ? "checkmark.circle.fill" : "tv.and.mediabox")
                                .foregroundStyle(isSelectedTarget ? .green : .secondary)
                            let cleanName = rx.name.isEmpty ? "LANVid Receiver" : rx.name
                            Text("\(cleanName) · \(rx.ip):\(rx.port) · \(rx.rttMs) ms")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Label(
                    l10n.tr(.publicLANVidActiveClientsFormat, pub.activeClientCount),
                    systemImage: "person.wave.2.fill"
                )
                .foregroundStyle(pub.isEnabled ? .primary : .secondary)
                Spacer()
            }

            let urlsToDisplay = pub.advertisedURLs.isEmpty
                ? LANVidPublicBroadcaster.discoverAdvertisedLANVidURLs(
                    targetHost: pub.targetHost,
                    targetPort: pub.targetPort,
                    discoveredReceivers: pub.discoveredReceivers
                )
                : pub.advertisedURLs

            ForEach(urlsToDisplay, id: \.self) { urlString in
                HStack(spacing: 10) {
                    Text(urlString)
                        .font(.system(.subheadline, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        _ = controller.copyPublicLANVidURLToPasteboard(urlString)
                    } label: {
                        Label(
                            controller.lastCopiedLANVidURL == urlString ? "✓" : l10n.tr(.publicLANVidCopyURLButton),
                            systemImage: controller.lastCopiedLANVidURL == urlString ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func commitPublicLANVidTarget() {
        let trimmed = targetEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            controller.setPublicLANVidTarget(host: "", port: controller.publicLANVidConfig.targetPort)
            return
        }
        if let colonIdx = trimmed.lastIndex(of: ":") {
            let hostPart = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portPart = String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsedPort = UInt16(portPart), parsedPort > 0, !hostPart.isEmpty {
                controller.setPublicLANVidTarget(host: hostPart, port: parsedPort)
                targetEndpointDraft = "\(hostPart):\(parsedPort)"
                return
            }
        }
        let fallbackPort = controller.publicLANVidConfig.targetPort
        controller.setPublicLANVidTarget(host: trimmed, port: fallbackPort)
        targetEndpointDraft = "\(trimmed):\(fallbackPort)"
    }

    // MARK: - Section 3: Save Destination, Disk Space, Photos-to-Mac Editor & Incomplete Takes (Section 5 & 8.5)

    @ViewBuilder
    private func saveAndTransferSettingsContent(l10n: LocalizationManager) -> some View {
        Section(l10n.tr(.panelSaveTitle)) {
            Picker(
                l10n.tr(.saveDestinationLabel),
                selection: Binding(
                    get: { controller.saveOptions.destination },
                    set: { controller.setSaveDestination($0) }
                )
            ) {
                ForEach(SaveDestination.allCases, id: \.self) { dest in
                    Text(dest.localizedName(using: l10n)).tag(dest)
                }
            }

            HStack {
                Text(l10n.tr(.saveCustomFileNameLabel))
                Spacer()
                TextField(l10n.tr(.saveCustomFileNamePlaceholder), text: $fileNamePrefixDraft)
                    .multilineTextAlignment(.trailing)
                    .onSubmit {
                        controller.setCustomFileNamePrefix(fileNamePrefixDraft)
                    }
            }

            Toggle(
                l10n.tr(.saveCompactH264AACToggle),
                isOn: Binding(
                    get: { controller.saveOptions.compactH264AACMode },
                    set: { controller.setCompactH264AACMode($0) }
                )
            )

            HStack {
                Label(
                    DiskSpaceMonitor.formatByteCount(controller.diskSpaceStatus.availableBytes),
                    systemImage: controller.diskSpaceStatus.canContinueRecording ? "internaldrive.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(controller.diskSpaceStatus.canContinueRecording ? Color.primary : Color.red)
                Spacer()
            }
        }

        // Send Video from iPhone «Фото» to Mac Editor (Section 8.5)
        let isTransferringVideo = controller.isTransferringPhotosVideoToMac
        let isMacConnected = controller.isConnected
        Section {
            PhotosPicker(
                selection: $selectedPhotosItem,
                matching: .videos,
                photoLibrary: .shared()
            ) {
                HStack {
                    Label(l10n.tr(.sendPhotosVideoToMacEditorButton), systemImage: "film.stack")
                    Spacer()
                    if isTransferringVideo {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up.right.circle.fill")
                            .foregroundStyle(isMacConnected ? Color.accentColor : Color.secondary)
                    }
                }
            }
            .disabled(!isMacConnected || isTransferringVideo)

            if let transferMsg = controller.photosVideoTransferMessage {
                Text(transferMsg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        // Incomplete Takes Journal (Retry / Defer / Delete — Section 5.12)
        Section(l10n.tr(.incompleteTakesJournalTitle)) {
            if controller.incompleteTakes.isEmpty {
                Text("—")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.incompleteTakes) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(item.takeName)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(item.status.localizedName(using: l10n))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if item.expectedBytes > 0 {
                            ProgressView(value: item.progressFraction)
                                .progressViewStyle(.linear)
                        }

                        HStack(spacing: 10) {
                            Button(l10n.tr(.incompleteTakeRetryButton)) {
                                Task {
                                    await controller.retryIncompleteTake(id: item.id)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!controller.isConnected)

                            Button(l10n.tr(.incompleteTakeDeferButton)) {
                                controller.deferIncompleteTake(id: item.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Spacer()

                            Button(role: .destructive) {
                                pendingDeleteIncompleteTakeID = item.id
                            } label: {
                                Label(l10n.tr(.incompleteTakeDeleteButton), systemImage: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func handlePickedPhotosVideo(_ item: PhotosPickerItem) {
        Task { @MainActor in
            defer { selectedPhotosItem = nil }
            do {
                guard let movie = try await item.loadTransferable(type: PickedPhotosVideoTransferable.self) else {
                    return
                }
                _ = try await controller.sendImportedVideoFileToMacEditor(fileURL: movie.fileURL)
                try? FileManager.default.removeItem(at: movie.fileURL)
            } catch {
                controller.statusBanner = IOSStatusBannerMessage(
                    severity: .error,
                    message: error.localizedDescription
                )
            }
        }
    }

    // MARK: - Section 5: Device Display Name, 6-Digit Pairing, Reconnect, Disconnect & Reset Pairing (Section 1 & 10.5)

    @ViewBuilder
    private func deviceAndPairingSettingsContent(l10n: LocalizationManager) -> some View {
        Section(l10n.tr(.deviceDisplayNameLabel)) {
            HStack {
                TextField(l10n.tr(.deviceDisplayNamePlaceholder), text: $displayNameDraft)
                    .onSubmit {
                        controller.updateDisplayName(displayNameDraft)
                    }
                Button(l10n.tr(.saveButton)) {
                    controller.updateDisplayName(displayNameDraft)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(displayNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        if let prompt = controller.pendingPairingRequest {
            Section(l10n.tr(.pairingConfirmSheetTitle)) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(prompt.requestingMacName)
                        .font(.headline)
                    Text(l10n.tr(.pairingConfirmCodeMessageFormat, prompt.pinCode))
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundStyle(.cyan)
                    HStack(spacing: 12) {
                        Button(l10n.tr(.confirmButton)) {
                            controller.acceptPendingPairingPrompt()
                        }
                        .buttonStyle(.borderedProminent)

                        Button(l10n.tr(.cancelButton), role: .destructive) {
                            controller.rejectPendingPairingPrompt()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)
            }
        }

        Section(l10n.tr(.toolbarVideoSource)) {
            HStack {
                Text(
                    controller.isConnected
                        ? l10n.tr(.connectionConnectedToFormat, controller.connectedMacDisplayName ?? "Mac")
                        : l10n.tr(.connectionStateDisconnected)
                )
                Spacer()
                if controller.isConnected {
                    Text(
                        controller.activeRouteCategory.isWired
                            ? l10n.tr(.connectionRouteWired)
                            : l10n.tr(.connectionRouteWiFi)
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                }
            }

            if !controller.trustedMacRecords.isEmpty {
                ForEach(controller.trustedMacRecords, id: \.peerDeviceID) { record in
                    HStack {
                        Label(record.peerDisplayName, systemImage: "laptopcomputer")
                        Spacer()
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                    }
                }
            }

            Button {
                Task {
                    await controller.manualReconnectToTrustedMac()
                }
            } label: {
                Label(l10n.tr(.pairingManualReconnectButton), systemImage: "arrow.clockwise.circle")
            }
            .disabled(controller.isConnected)

            if controller.isConnected {
                Button(role: .destructive) {
                    controller.disconnectFromMac()
                } label: {
                    Label(l10n.tr(.pairingDisconnectFromMacButton), systemImage: "wifi.slash")
                }
            }

            Button(role: .destructive) {
                isShowingUnpairConfirm = true
            } label: {
                Label(l10n.tr(.pairingResetUnpairButton), systemImage: "trash.slash")
            }
            .disabled(controller.trustedMacRecords.isEmpty && !controller.isConnected)
        }

        Section(l10n.tr(.languageMenuTitle)) {
            Picker(
                l10n.tr(.languageMenuTitle),
                selection: Binding(
                    get: { controller.selectedLanguage },
                    set: { controller.selectLanguage($0) }
                )
            ) {
                ForEach(StudioLanguage.allCases, id: \.self) { lang in
                    Text("\(lang.displayName) (\(lang.shortCodeLabel))").tag(lang)
                }
            }
        }
    }
}

#if os(macOS)
import SwiftUI
import AppKit
import StudioCore
import StudioMedia

// MARK: - Top Studio Toolbar (`MacTopToolbarView`)

public struct MacTopToolbarView: View {
    @Bindable var controller: MacStudioController
    @State private var isShowingGhostOpacityPopover: Bool = false

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 10) {
            // App Title Badge
            HStack(spacing: 7) {
                Image(systemName: "video.badge.waveform.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.cyan)
                Text(controller.tr(.appTitleMac))
                    .font(.system(size: 13, weight: .bold))
            }
            .padding(.trailing, 6)

            Divider()
                .frame(height: 18)

            // 1. Language Picker (`EN` default, `UK`, `RU` saved independently on Mac)
            Menu {
                ForEach(StudioLanguage.allCases, id: \.rawValue) { lang in
                    Button {
                        controller.setLanguage(lang)
                    } label: {
                        HStack {
                            Text(lang.displayName)
                            if controller.currentLanguage == lang {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label(controller.currentLanguage.shortCodeLabel, systemImage: "globe")
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .help(controller.tr(.toolbarLanguage))

            // 2. Named Setups Menu + Active Setup's Ghost Frame («Призрак кадра») Submenu (Section 9.10)
            setupsToolbarMenu

            // 3. Takes Button & Popover (Recent Takes + Incomplete Journal + Import)
            Button {
                controller.refreshIncompleteTakes()
                controller.isShowingTakesPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "film.stack")
                    Text(controller.tr(.toolbarTakes))
                    if !controller.incompleteTakes.isEmpty {
                        Text("\(controller.incompleteTakes.count)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange, in: Capsule())
                    }
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .popover(isPresented: $controller.isShowingTakesPopover, arrowEdge: .bottom) {
                MacTakesPopoverView(controller: controller)
            }

            // 4. Metronome Button & Popover (9 Sounds, 1–999 BPM Enter-only, 1–8 Beats)
            Button {
                controller.isShowingMetronomePopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(controller.metronomeConfig.isRunning ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Image(systemName: "metronome.fill")
                    Text("\(controller.tr(.toolbarMetronome)) · \(controller.metronomeConfig.activeBPM)")
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .tint(controller.metronomeConfig.isRunning ? .green : nil)
            .popover(isPresented: $controller.isShowingMetronomePopover, arrowEdge: .bottom) {
                MacMetronomePopoverView(controller: controller)
            }

            Spacer(minLength: 12)

            // 5. Video Source / Camera Device Selector (Bonjour/Wired iPhones + Mac Cameras)
            videoSourceToolbarMenu

            Divider()
                .frame(height: 18)

            // 6. Collapsible Right Inspector Toggle
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    controller.isInspectorVisible.toggle()
                }
            } label: {
                Label(
                    controller.isInspectorVisible
                        ? controller.tr(.toolbarHideInspector)
                        : controller.tr(.toolbarShowInspector),
                    systemImage: "sidebar.trailing"
                )
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(controller.isInspectorVisible ? .cyan : nil)
            .help(
                controller.isInspectorVisible
                    ? controller.tr(.toolbarHideInspector)
                    : controller.tr(.toolbarShowInspector)
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Setups Menu with Nested Active Setup Ghost Frame Submenu

    private var setupsToolbarMenu: some View {
        Menu {
            if !controller.setups.isEmpty {
                Section(controller.tr(.setupsMenuTitle)) {
                    ForEach(controller.setups) { setup in
                        if setup.id == controller.activeSetupID {
                            // Active Setup Submenu containing Ghost Frame («Призрак кадра») per Section 9.10!
                            Menu {
                                Button {
                                    controller.activateSetup(id: setup.id)
                                } label: {
                                    Label(setup.name, systemImage: "checkmark")
                                }
                                .disabled(!controller.canModifyCaptureConfiguration)

                                Button(controller.tr(.setupUpdateCurrentButton)) {
                                    controller.updateActiveSetup()
                                }

                                Button("\(controller.tr(.setupNamePlaceholder))…") {
                                    controller.renamingSetupID = setup.id
                                    controller.newSetupNameDraft = setup.name
                                    controller.isShowingSaveSetupSheet = true
                                }

                                Divider()

                                // Nested Ghost Frame («Призрак кадра») Submenu inside Active Setup!
                                Menu(controller.tr(.ghostFrameSubmenuTitle)) {
                                    Button {
                                        _ = controller.captureReferenceFrameForActiveSetup()
                                    } label: {
                                        Label(controller.tr(.ghostFrameCaptureReferenceButton), systemImage: "camera.viewfinder")
                                    }
                                    .disabled(controller.currentFullFrameCGImage == nil)

                                    Toggle(
                                        controller.tr(.ghostFrameShowOverlayToggle),
                                        isOn: Binding(
                                            get: { setup.ghostOverlayEnabled },
                                            set: { controller.setGhostOverlayEnabled($0) }
                                        )
                                    )
                                    .disabled(setup.referenceGhostImagePath == nil)

                                    Menu(controller.tr(.ghostFrameOpacityLabel)) {
                                        ForEach([0.20, 0.35, 0.50, 0.65, 0.80], id: \.self) { level in
                                            Button {
                                                controller.setGhostOverlayOpacity(level)
                                            } label: {
                                                HStack {
                                                    Text("\(Int((level * 100).rounded()))%")
                                                    if abs(setup.ghostOverlayOpacity - level) < 0.05 {
                                                        Image(systemName: "checkmark")
                                                    }
                                                }
                                            }
                                        }
                                        Divider()
                                        Button("\(controller.tr(.ghostFrameOpacityLabel))…") {
                                            isShowingGhostOpacityPopover = true
                                        }
                                    }
                                    .disabled(setup.referenceGhostImagePath == nil)

                                    Divider()

                                    Button(role: .destructive) {
                                        controller.clearActiveSetupGhostFrame()
                                    } label: {
                                        Label(controller.tr(.ghostFrameClearReferenceButton), systemImage: "trash")
                                    }
                                    .disabled(setup.referenceGhostImagePath == nil)
                                }

                                Divider()

                                Button(role: .destructive) {
                                    controller.requestDeleteSetup(setup)
                                } label: {
                                    Label(controller.tr(.setupDeleteButton), systemImage: "trash")
                                }
                            } label: {
                                Label(setup.name, systemImage: "checkmark.circle.fill")
                            }
                        } else {
                            Button {
                                controller.activateSetup(id: setup.id)
                            } label: {
                                Text(setup.name)
                            }
                            .disabled(!controller.canModifyCaptureConfiguration)
                        }
                    }
                }
                Divider()
            }

            Button {
                controller.renamingSetupID = nil
                controller.newSetupNameDraft = "Setup \(controller.setups.count + 1)"
                controller.isShowingSaveSetupSheet = true
            } label: {
                Label(controller.tr(.setupCreateNewButton), systemImage: "plus.square.on.square")
            }

            if controller.activeSetup != nil {
                Button {
                    controller.updateActiveSetup()
                } label: {
                    Label(controller.tr(.setupUpdateCurrentButton), systemImage: "arrow.triangle.2.circlepath")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.2.square.on.square")
                Text(controller.activeSetup?.name ?? controller.tr(.toolbarSetups))
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderedButton)
        .fixedSize()
        .popover(isPresented: $isShowingGhostOpacityPopover, arrowEdge: .bottom) {
            if let active = controller.activeSetup {
                VStack(alignment: .leading, spacing: 10) {
                    Text(controller.tr(.ghostFrameOpacityLabel))
                        .font(.headline)
                    HStack {
                        Slider(
                            value: Binding(
                                get: { active.ghostOverlayOpacity },
                                set: { controller.setGhostOverlayOpacity($0) }
                            ),
                            in: StudioSetup.minGhostOpacity...StudioSetup.maxGhostOpacity
                        )
                        Text("\(Int((active.ghostOverlayOpacity * 100).rounded()))%")
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                .padding(14)
                .frame(width: 260)
            }
        }
    }

    // MARK: - Video Source / Device Picker Menu

    private var videoSourceToolbarMenu: some View {
        HStack(spacing: 6) {
            Menu {
                let sources = controller.availableVideoSources
                let iphones = sources.filter { $0.kind == .remoteIPhone }
                let macCams = sources.filter { $0.kind != .remoteIPhone }

                Section(controller.tr(.sourceRemoteIPhone)) {
                    if iphones.isEmpty {
                        Text(controller.tr(.connectionStateDiscovering))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(iphones) { src in
                            Button {
                                controller.selectVideoSource(src.id)
                            } label: {
                                HStack {
                                    let routeLabel = src.isWiredConnection
                                        ? controller.tr(.connectionRouteWired)
                                        : controller.tr(.connectionRouteWiFi)
                                    let statusBadge = src.isConnected
                                        ? controller.tr(.connectionStateConnected)
                                        : (src.isPairedTrusted ? "★" : "PIN")
                                    Text("\(src.displayName) (\(routeLabel) · \(statusBadge))")
                                    if controller.selectedSourceID == src.id && controller.isRemoteIPhoneSelected {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .disabled(!controller.canModifyCaptureConfiguration)
                        }
                    }
                }

                Section(controller.tr(.lensMacCamera)) {
                    ForEach(macCams) { src in
                        Button {
                            controller.selectVideoSource(src.id)
                        } label: {
                            HStack {
                                Text(src.displayName)
                                if controller.selectedSourceID == src.id && !controller.isRemoteIPhoneSelected {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .disabled(!controller.canModifyCaptureConfiguration)
                    }
                }

                Divider()

                if case .connected(let peerID, _) = controller.peerConnectionStatus {
                    Button {
                        controller.disconnectPeer()
                    } label: {
                        Label(controller.tr(.pairingDisconnectFromMacButton), systemImage: "wifi.slash")
                    }
                    .disabled(!controller.canModifyCaptureConfiguration)

                    Button(role: .destructive) {
                        controller.unpairPeer(deviceID: peerID)
                    } label: {
                        Label(controller.tr(.pairingResetUnpairButton), systemImage: "link.badge.plus")
                    }
                    .disabled(!controller.canModifyCaptureConfiguration)
                } else if !controller.trustStore.allTrustedPeers.isEmpty {
                    Button {
                        Task { await controller.manualReconnect() }
                    } label: {
                        Label(controller.tr(.pairingManualReconnectButton), systemImage: "arrow.clockwise")
                    }
                    .disabled(!controller.canModifyCaptureConfiguration)

                    Button(role: .destructive) {
                        controller.unpairPeer(deviceID: nil)
                    } label: {
                        Label(controller.tr(.pairingResetUnpairButton), systemImage: "trash")
                    }
                    .disabled(!controller.canModifyCaptureConfiguration)
                }

                Button {
                    controller.refreshDevices()
                } label: {
                    Label(controller.tr(.retryButton), systemImage: "arrow.triangle.2.circlepath")
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(sourceConnectionIndicatorColor)
                        .frame(width: 8, height: 8)
                    Image(systemName: controller.isRemoteIPhoneSelected ? "iphone" : "web.camera")
                    Text(controller.activeSourceDescriptor?.displayName ?? controller.tr(.toolbarVideoSource))
                        .lineLimit(1)
                }
                .font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .disabled(!controller.canModifyCaptureConfiguration)
        }
    }

    private var sourceConnectionIndicatorColor: Color {
        if controller.isRemoteIPhoneSelected {
            if case .connected = controller.peerConnectionStatus { return .green }
            if case .connecting = controller.peerConnectionStatus { return .orange }
            return .red
        }
        return controller.localMacCameraSources.isEmpty ? .orange : .cyan
    }
}

// MARK: - Metronome Popover (`MacMetronomePopoverView`, Section 7)

public struct MacMetronomePopoverView: View {
    @Bindable var controller: MacStudioController

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header + Live ON/OFF Toggle (works mid-take, recording intervals!)
            HStack {
                Label(controller.tr(.metronomeTitle), systemImage: "metronome.fill")
                    .font(.headline)
                Spacer()
                Toggle(
                    controller.metronomeConfig.isRunning
                        ? controller.tr(.metronomeToggleOn)
                        : controller.tr(.metronomeToggleOff),
                    isOn: Binding(
                        get: { controller.metronomeConfig.isRunning },
                        set: { controller.setMetronomeRunning($0) }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
            }

            // Prominent Active Tempo Display (distinct from pending manual text input!)
            HStack {
                Text(controller.tr(.metronomeActiveTempoFormat, controller.metronomeConfig.activeBPM))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)
                Spacer()
                Text(
                    controller.metronomeConfig.isRunning
                        ? controller.tr(.enabledLabel)
                        : controller.tr(.disabledLabel)
                )
                .font(.caption.bold())
                .foregroundStyle(controller.metronomeConfig.isRunning ? .green : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

            // Manual BPM Input (1–999) — Applies ONLY on Enter/Return!
            VStack(alignment: .leading, spacing: 4) {
                Text(controller.tr(.metronomeTempoInputLabel))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("120", text: $controller.metronomeBPMDraftText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .frame(width: 96)
                        .onSubmit {
                            controller.commitMetronomeBPMOnEnter()
                        }

                    Text(controller.tr(.metronomePressEnterHint))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Beats Per Bar (1–8)
            HStack {
                Text(controller.tr(.metronomeBeatsPerBarLabel))
                    .font(.subheadline)
                Spacer()
                Picker(
                    controller.tr(.metronomeBeatsPerBarLabel),
                    selection: Binding(
                        get: { controller.metronomeConfig.beatsPerBar },
                        set: { controller.setMetronomeBeatsPerBar($0) }
                    )
                ) {
                    ForEach(1...8, id: \.self) { beatCount in
                        Text("\(beatCount)").tag(beatCount)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }

            // Beat Accent Combination Buttons (1..N) + Reset All Accents
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(controller.tr(.metronomeAccentsLabel))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(controller.tr(.metronomeResetAllAccentsButton)) {
                        controller.resetAllMetronomeAccents()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                HStack(spacing: 6) {
                    ForEach(0..<controller.metronomeConfig.beatsPerBar, id: \.self) { idx in
                        let isAccented = idx < controller.metronomeConfig.accentedBeats.count
                            && controller.metronomeConfig.accentedBeats[idx]
                        Button {
                            controller.toggleMetronomeBeatAccent(indexZeroBased: idx)
                        } label: {
                            Text("\(idx + 1)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    isAccented ? Color.orange : Color.secondary.opacity(0.16),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                                .foregroundStyle(isAccented ? Color.black : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // 9 Studio Metronome Sounds Picker
            HStack {
                Text(controller.tr(.metronomeSoundLabel))
                    .font(.subheadline)
                Spacer()
                Picker(
                    controller.tr(.metronomeSoundLabel),
                    selection: Binding(
                        get: { controller.metronomeConfig.sound },
                        set: { controller.setMetronomeSound($0) }
                    )
                ) {
                    ForEach(MetronomeSound.allCases, id: \.rawValue) { snd in
                        Text(snd.localizedName(using: controller.l10n)).tag(snd)
                    }
                }
                .labelsHidden()
                .frame(width: 175)
            }

            // Click Volume
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(controller.tr(.metronomeVolumeLabel))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((controller.metronomeConfig.volume * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { controller.metronomeConfig.volume },
                        set: { controller.setMetronomeVolume($0) }
                    ),
                    in: 0.0...1.0
                )
            }

            // Record Click in Master Mix Toggle
            Toggle(
                controller.tr(.metronomeRecordInMasterMixToggle),
                isOn: Binding(
                    get: { controller.metronomeConfig.recordInMasterMix },
                    set: { controller.setMetronomeRecordInMasterMix($0) }
                )
            )
            .font(.subheadline)
        }
        .padding(16)
        .frame(width: 340)
    }
}

// MARK: - Takes Popover (`MacTakesPopoverView`: Recent Takes + Incomplete Takes Journal + Import)

public struct MacTakesPopoverView: View {
    @Bindable var controller: MacStudioController

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(controller.tr(.toolbarTakes), systemImage: "film.stack")
                    .font(.headline)
                Spacer()
                Button {
                    controller.promptImportVideoForEditor()
                } label: {
                    Label(controller.tr(.importVideoFromIPhonePhotosButton), systemImage: "square.and.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Incomplete Takes Journal Section (Retry / Defer / Delete)
                    if !controller.incompleteTakes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(controller.tr(.incompleteTakesJournalTitle))
                                .font(.subheadline.bold())
                                .foregroundStyle(.orange)

                            ForEach(controller.incompleteTakes) { entry in
                                incompleteTakeRow(entry)
                            }
                        }
                        Divider()
                    }

                    // Recent Completed Takes Section
                    VStack(alignment: .leading, spacing: 8) {
                        Text(controller.tr(.recentTakesTitle))
                            .font(.subheadline.bold())

                        if controller.recentTakes.isEmpty {
                            Text("—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(controller.recentTakes) { take in
                                completedTakeRow(take)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 420)
        }
        .padding(16)
        .frame(width: 480)
    }

    private func incompleteTakeRow(_ entry: IncompleteTakeEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.takeName)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(entry.status.localizedName(using: controller.l10n))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
            }

            if entry.expectedBytes > 0 {
                ProgressView(value: entry.progressFraction)
                    .tint(.orange)
                Text("\(DiskSpaceMonitor.formatByteCount(entry.transferredBytes)) / \(DiskSpaceMonitor.formatByteCount(entry.expectedBytes))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(controller.tr(.incompleteTakeRetryButton)) {
                    Task { await controller.retryIncompleteTake(id: entry.id) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)

                Button(controller.tr(.incompleteTakeDeferButton)) {
                    controller.deferIncompleteTake(id: entry.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(role: .destructive) {
                    controller.requestDeleteIncompleteTake(entry)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(controller.tr(.incompleteTakeDeleteButton))
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func completedTakeRow(_ take: CompletedTakeRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(take.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(StudioNLEViewModel.formatTimecode(take.durationSeconds))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Text(
                "\(take.resolutionWidth)×\(take.resolutionHeight) · \(Int(take.fps.rounded())) fps · \(take.videoCodec.localizedName(using: controller.l10n)) · \(controller.tr(.latestTakeMeasuredBitrateFormat, take.measuredVideoAverageBitrateMbps))"
            )
            .font(.system(size: 10))
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button(controller.tr(.takeOpenFileButton)) {
                    controller.openTakeFile(take)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(controller.tr(.takeShowInFinderButton)) {
                    controller.revealTakeInFinder(take)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(controller.tr(.takeOpenInEditorButton)) {
                    Task { await controller.openTakeInEditor(take) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .controlSize(.small)

                Spacer()

                Button(role: .destructive) {
                    controller.requestMoveTakeToTrash(take)
                } label: {
                    Label(controller.tr(.takeMoveToTrashButton), systemImage: "trash")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(controller.tr(.takeMoveToTrashButton))
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - 6-Digit PIN Pairing Sheet & Save Setup Sheet

public struct MacPINPairingSheetView: View {
    @Bindable var controller: MacStudioController

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.tr(.pairingEnterSixDigitCode))
                        .font(.headline)
                    if let peer = controller.pendingPairingPeer {
                        Text(peer.displayName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text(controller.tr(.pairingCodeOnIPhonePrompt))
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("000000", text: $controller.pinInputText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                .onSubmit {
                    Task { await controller.submitPairingPIN() }
                }

            if let err = controller.pairingErrorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button(controller.tr(.cancelButton)) {
                    controller.isShowingPINPairingSheet = false
                    controller.pendingPairingPeer = nil
                }
                Spacer()
                Button(controller.tr(.pairingSubmitCodeButton)) {
                    Task { await controller.submitPairingPIN() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.isPairingInFlight || controller.pinInputText.trimmingCharacters(in: .whitespaces).count != 6)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

public struct MacSaveSetupSheetView: View {
    @Bindable var controller: MacStudioController

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(controller.renamingSetupID == nil ? controller.tr(.setupCreateNewButton) : controller.tr(.setupsMenuTitle))
                .font(.headline)

            TextField(controller.tr(.setupNamePlaceholder), text: $controller.newSetupNameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitSaveOrRename() }

            HStack {
                Button(controller.tr(.cancelButton)) {
                    controller.isShowingSaveSetupSheet = false
                    controller.renamingSetupID = nil
                }
                Spacer()
                Button(controller.tr(.saveButton)) {
                    commitSaveOrRename()
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.newSetupNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func commitSaveOrRename() {
        if let renameID = controller.renamingSetupID {
            controller.renameSetup(id: renameID, newName: controller.newSetupNameDraft)
        } else {
            _ = controller.createNewSetup(name: controller.newSetupNameDraft)
        }
        controller.renamingSetupID = nil
        controller.isShowingSaveSetupSheet = false
    }
}
#endif

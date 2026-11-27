#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import AVKit
import UniformTypeIdentifiers
import StudioCore
import StudioMedia

// MARK: - Built-in Multi-Track Mac NLE Editor (`StudioNLEEditorView`, Section 8)

public struct StudioNLEEditorView: View {
    @Bindable var viewModel: StudioNLEViewModel
    let l10n: LocalizationManager
    let defaultExportDirectoryURL: URL
    var onClose: () -> Void

    public init(
        viewModel: StudioNLEViewModel,
        l10n: LocalizationManager = .shared,
        defaultExportDirectoryURL: URL,
        onClose: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.l10n = l10n
        self.defaultExportDirectoryURL = defaultExportDirectoryURL
        self.onClose = onClose
    }

    private func tr(_ key: L10nKey, _ args: CVarArg...) -> String {
        l10n.translate(key, in: l10n.language, arguments: args)
    }

    public var body: some View {
        VStack(spacing: 0) {
            editorHeaderBar
            Divider()

            // Video Preview Monitor
            ZStack(alignment: .bottom) {
                Color.black

                NLEAVPlayerLayerRepresentable(
                    player: viewModel.isPreviewingOriginalSource
                        ? viewModel.originalSourcePlayer
                        : viewModel.livePlayer.videoPlayer
                )
                .padding(.vertical, 8)

                if let err = viewModel.errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.caption)
                        Spacer()
                    }
                    .padding(8)
                    .background(.ultraThinMaterial)
                }
            }
            .frame(minHeight: 280, maxHeight: .infinity)

            Divider()

            // Playhead Transport, In/Out, Trim Start/End, Cut Middle & Undo Cut Bar
            transportAndSpliceToolbar

            Divider()

            // Interactive Timeline Ruler + Video Track + Individual Saved Audio Stems + AU Effect Chains
            timelineAndTracksSection
                .frame(height: 300)
        }
        .frame(minWidth: 1020, minHeight: 700)
        .background(Color(nsColor: .windowBackgroundColor))
        .onKeyPress(.space) {
            viewModel.togglePlayPause()
            return .handled
        }
        .sheet(item: $viewModel.activeEffectEditor) { session in
            AudioUnitEffectParametersSheetView(
                viewModel: viewModel,
                session: session,
                l10n: l10n
            )
        }
    }

    // MARK: - Top Header Bar

    private var editorHeaderBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "scissors.badge.ellipsis")
                    .font(.title3)
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr(.nleEditorWindowTitle))
                        .font(.system(size: 13, weight: .bold))
                    Text(URL(fileURLWithPath: viewModel.project.sourceVideoPath).lastPathComponent)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            // A/B Toggle: Preview Edited Version vs View Original Source (Section 8.10)
            Picker("", selection: $viewModel.isPreviewingOriginalSource) {
                Text("Edited (\(StudioNLEViewModel.formatTimecode(viewModel.project.totalEditedDurationSeconds)))")
                    .tag(false)
                Text("Original (\(StudioNLEViewModel.formatTimecode(viewModel.project.originalDurationSeconds)))")
                    .tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)

            // Revert Edits to Original
            Button {
                Task { await viewModel.revertToOriginal() }
            } label: {
                Label(tr(.nleRevertToOriginalButton), systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!viewModel.hasEditsFromOriginal)

            Divider()
                .frame(height: 20)

            // Export Codec & Audio Settings Menu + Export MOV Button
            Menu {
                Section(tr(.captureVideoCodec)) {
                    ForEach(VideoCodecOption.allCases, id: \.rawValue) { codec in
                        Button {
                            viewModel.exportVideoCodec = codec
                        } label: {
                            HStack {
                                Text(codec.localizedName(using: l10n))
                                if viewModel.exportVideoCodec == codec {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Section(tr(.mixerMasterOutputFormatLabel)) {
                    ForEach(MasterAudioFormat.allCases, id: \.rawValue) { fmt in
                        Button {
                            viewModel.exportAudioFormat = fmt
                        } label: {
                            HStack {
                                Text(fmt.localizedName(using: l10n))
                                if viewModel.exportAudioFormat == fmt {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Section(tr(.mixerMasterSampleRateLabel)) {
                    ForEach(MasterSampleRate.allCases, id: \.rawValue) { sr in
                        Button {
                            viewModel.exportSampleRate = sr
                        } label: {
                            HStack {
                                Text(sr.localizedName(using: l10n))
                                if viewModel.exportSampleRate == sr {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .controlSize(.small)

            Button {
                promptExportMOVSavePanel()
            } label: {
                if viewModel.isExporting {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(tr(.nleExportMOVButton))
                    }
                } else {
                    Label(tr(.nleExportMOVButton), systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .bold))
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .controlSize(.small)
            .disabled(viewModel.isExporting)

            Button(tr(.closeButton)) {
                viewModel.shutdown()
                onClose()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Transport & Ripple Splice Controls Bar

    private var transportAndSpliceToolbar: some View {
        HStack(spacing: 10) {
            // Play / Pause
            Button {
                viewModel.togglePlayPause()
            } label: {
                Label(
                    viewModel.isPlaying ? tr(.nlePauseButton) : tr(.nlePlayButton),
                    systemImage: viewModel.isPlaying ? "pause.fill" : "play.fill"
                )
                .font(.system(size: 12, weight: .bold))
                .frame(minWidth: 74)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.space, modifiers: [])

            // Timecode Readout
            Text("\(StudioNLEViewModel.formatTimecode(viewModel.playheadSeconds)) / \(StudioNLEViewModel.formatTimecode(viewModel.activeTimelineDurationSeconds))")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))

            Divider()
                .frame(height: 20)

            // In / Out Point Buttons
            Button {
                viewModel.setInPointAtPlayhead()
            } label: {
                HStack(spacing: 4) {
                    Text(tr(.nleSetInPointButton))
                    if let inp = viewModel.project.inPointSeconds {
                        Text("(\(StudioNLEViewModel.formatTimecode(inp)))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(viewModel.isPreviewingOriginalSource)

            Button {
                viewModel.setOutPointAtPlayhead()
            } label: {
                HStack(spacing: 4) {
                    Text(tr(.nleSetOutPointButton))
                    if let outp = viewModel.project.outPointSeconds {
                        Text("(\(StudioNLEViewModel.formatTimecode(outp)))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(viewModel.isPreviewingOriginalSource)

            Divider()
                .frame(height: 20)

            // Trim Start, Trim End, Cut Middle & Splice, Undo Cut
            Button {
                Task { _ = await viewModel.trimStart() }
            } label: {
                Label(tr(.nleTrimStartButton), systemImage: "arrow.left.to.line")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!viewModel.canTrimStart)

            Button {
                Task { _ = await viewModel.trimEnd() }
            } label: {
                Label(tr(.nleTrimEndButton), systemImage: "arrow.right.to.line")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!viewModel.canTrimEnd)

            Button {
                Task { _ = await viewModel.cutMiddle() }
            } label: {
                Label(tr(.nleCutMiddleRippleButton), systemImage: "scissors")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(!viewModel.canCutMiddle)

            Button {
                Task { _ = await viewModel.undoCut() }
            } label: {
                Label(tr(.nleUndoCutButton), systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!viewModel.project.canUndoCut || viewModel.isPreviewingOriginalSource)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Multi-Track Timeline Ruler, Video Lane & Stem Audio Lanes with AU Chains

    private let trackHeaderColumnWidth: CGFloat = 290

    private var timelineAndTracksSection: some View {
        VStack(spacing: 0) {
            // Scrubbing Time Ruler Row
            HStack(spacing: 0) {
                HStack {
                    Text(tr(.nleAudioTracksSectionTitle))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(width: trackHeaderColumnWidth, height: 30)
                .background(Color.black.opacity(0.18))

                Divider()

                timelineScrubberRuler
                    .frame(height: 30)
            }

            Divider()

            ScrollView {
                VStack(spacing: 0) {
                    // 1. Video Track Lane
                    videoTrackLaneRow
                    Divider()

                    // 2. Individual Audio Track Lanes (Embedded Audio or Saved 48kHz/24-bit Stems)
                    ForEach(viewModel.project.audioTracks) { track in
                        audioTrackLaneRow(track)
                        Divider()
                    }
                }
            }
        }
    }

    private var timelineScrubberRuler: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let dur = max(0.01, viewModel.activeTimelineDurationSeconds)
            let playheadX = CGFloat(min(1.0, max(0.0, viewModel.playheadSeconds / dur))) * w

            ZStack(alignment: .leading) {
                Color(white: 0.11)

                // Selected In..Out Range Band
                if !viewModel.isPreviewingOriginalSource {
                    let inSec = viewModel.project.inPointSeconds ?? 0.0
                    let outSec = viewModel.project.outPointSeconds ?? dur
                    if viewModel.project.inPointSeconds != nil || viewModel.project.outPointSeconds != nil {
                        let startX = CGFloat(inSec / dur) * w
                        let endX = CGFloat(outSec / dur) * w
                        Rectangle()
                            .fill(Color.orange.opacity(0.22))
                            .frame(width: max(2, endX - startX))
                            .offset(x: startX)
                    }
                }

                // Tick marks
                HStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { idx in
                        let t = dur * (Double(idx) / 10.0)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(StudioNLEViewModel.formatTimecode(t))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.55))
                            Rectangle()
                                .fill(Color.white.opacity(0.25))
                                .frame(width: 1, height: 8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 4)

                // Playhead Needle
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 2)
                    .offset(x: min(max(0, playheadX - 1), max(0, w - 2)))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = Double(min(max(0.0, value.location.x / w), 1.0))
                        viewModel.seek(toSeconds: frac * dur)
                    }
            )
        }
    }

    private var videoTrackLaneRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "film")
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr(.nleVideoTrackTitle))
                        .font(.system(size: 12, weight: .bold))
                    if let m = viewModel.sourceMetrics {
                        Text("\(m.width)×\(m.height) · \(Int(m.fps.rounded())) fps")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(width: trackHeaderColumnWidth, height: 50)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            segmentedTimelineClipStrip(tint: .cyan)
                .frame(height: 50)
        }
    }

    private func audioTrackLaneRow(_ track: NLEAudioTrackModel) -> some View {
        HStack(spacing: 0) {
            // Left Track Controls: Title, Red Mute, Volume, Pan
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: track.isEmbeddedVideoAudio ? "waveform.circle" : "waveform.path.ecg")
                        .foregroundStyle(.green)
                    Text(track.title)
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    Spacer()

                    // Mute Button (Red)
                    Button {
                        viewModel.toggleTrackMute(trackID: track.id)
                    } label: {
                        Text("M")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .frame(width: 22, height: 19)
                            .background(
                                track.isMuted ? Color.red : Color.red.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                            .foregroundStyle(track.isMuted ? Color.white : Color.red)
                    }
                    .buttonStyle(.plain)
                    .help(tr(.mixerMuteButton))
                }

                HStack(spacing: 6) {
                    Text(tr(.mixerVolumeLabel))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(track.volume) },
                            set: { viewModel.setTrackVolume(trackID: track.id, volume: Float($0)) }
                        ),
                        in: 0.0...1.5
                    )
                    .controlSize(.mini)

                    Text(tr(.mixerPanLabel))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(track.pan) },
                            set: { viewModel.setTrackPan(trackID: track.id, pan: Float($0)) }
                        ),
                        in: -1.0...1.0
                    )
                    .controlSize(.mini)
                    .frame(width: 68)

                    Button("C") {
                        viewModel.resetTrackPanToCenter(trackID: track.id)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 9, weight: .bold))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(width: trackHeaderColumnWidth)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Right Track Timeline + Installed Audio Units Effect Chain Strip
            VStack(spacing: 0) {
                segmentedTimelineClipStrip(tint: track.isMuted ? .gray : .green)
                    .frame(height: 34)

                // Audio Unit Effect Chain Row (`+ Add Effect`, Parameters, Bypass, `×` Remove)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Menu {
                            if !viewModel.installedVST3Plugins.isEmpty {
                                Menu("VST3 (\(viewModel.installedVST3Plugins.count))") {
                                    ForEach(viewModel.installedVST3Plugins) { vstInfo in
                                        Button("\(vstInfo.vendor): \(vstInfo.name)") {
                                            Task {
                                                _ = await viewModel.addVST3Effect(toTrackID: track.id, pluginInfo: vstInfo)
                                            }
                                        }
                                    }
                                }
                            }
                            if !viewModel.installedAudioUnits.isEmpty {
                                Menu("Audio Units (\(viewModel.installedAudioUnits.count))") {
                                    ForEach(viewModel.installedAudioUnits) { unitInfo in
                                        Button("\(unitInfo.manufacturerName): \(unitInfo.name)") {
                                            Task {
                                                _ = await viewModel.addAudioUnitEffect(toTrackID: track.id, unitInfo: unitInfo)
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label(tr(.nleAddAudioUnitEffectButton), systemImage: "plus.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.mini)

                        if track.effectChain.isEmpty {
                            Text(tr(.nleNoEffectsPlaceholder))
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(track.effectChain) { fx in
                                audioUnitChip(trackID: track.id, effect: fx)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
                .background(Color.black.opacity(0.22))
            }
        }
    }

    private func audioUnitChip(trackID: UUID, effect: AudioUnitEffectInstanceDescriptor) -> some View {
        HStack(spacing: 5) {
            Button {
                viewModel.toggleEffectBypass(trackID: trackID, effectID: effect.id)
            } label: {
                Circle()
                    .fill(effect.isBypassed ? Color.gray : Color.cyan)
                    .frame(width: 7, height: 7)
            }
            .buttonStyle(.plain)

            Text(effect.name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(effect.isBypassed ? .secondary : .primary)
                .lineLimit(1)

            Button(tr(.nleConfigureEffectParametersButton)) {
                Task {
                    await viewModel.openEffectParametersEditor(trackID: trackID, effectID: effect.id)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button {
                Task {
                    await viewModel.removeAudioUnitEffect(fromTrackID: trackID, effectID: effect.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(tr(.nleRemoveEffectButton))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.35), lineWidth: 1))
    }

    private func segmentedTimelineClipStrip(tint: Color) -> some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height
            let totalDur = max(0.01, viewModel.activeTimelineDurationSeconds)
            let playheadX = CGFloat(min(1.0, max(0.0, viewModel.playheadSeconds / totalDur))) * w

            ZStack(alignment: .leading) {
                Color(white: 0.08)

                if viewModel.isPreviewingOriginalSource {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(tint.opacity(0.32))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.75), lineWidth: 1))
                        .padding(3)
                } else {
                    HStack(spacing: 2) {
                        ForEach(viewModel.project.keptSegments) { seg in
                            let segFraction = CGFloat(seg.durationSeconds / totalDur)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(tint.opacity(0.30))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(tint.opacity(0.80), lineWidth: 1)
                                )
                                .overlay(alignment: .leading) {
                                    Text("\(StudioNLEViewModel.formatTimecode(seg.startSeconds))–\(StudioNLEViewModel.formatTimecode(seg.endSeconds))")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.75))
                                        .padding(.leading, 5)
                                        .lineLimit(1)
                                }
                                .frame(width: max(8, w * segFraction - 2), height: max(12, h - 6))
                        }
                    }
                    .padding(.horizontal, 1)
                }

                // Synchronized Playhead Line
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 2, height: h)
                    .offset(x: min(max(0, playheadX - 1), max(0, w - 2)))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = Double(min(max(0.0, value.location.x / w), 1.0))
                        viewModel.seek(toSeconds: frac * totalDur)
                    }
            )
        }
    }

    private func promptExportMOVSavePanel() {
        let panel = NSSavePanel()
        panel.title = tr(.nleExportMOVButton)
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.canCreateDirectories = true
        panel.directoryURL = defaultExportDirectoryURL
        let srcBase = URL(fileURLWithPath: viewModel.project.sourceVideoPath).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(srcBase)_Edited.mov"

        if panel.runModal() == .OK, let destURL = panel.url {
            Task {
                _ = try? await viewModel.exportEditedMOV(to: destURL)
            }
        }
    }
}

// MARK: - Audio Unit (`AUv2` / `AUv3`) Native Cocoa View + `AUParameterTree` Sliders Sheet

private struct AudioUnitEffectParametersSheetView: View {
    @Bindable var viewModel: StudioNLEViewModel
    let session: StudioNLEViewModel.ActiveEffectEditorSession
    let l10n: LocalizationManager

    private func tr(_ key: L10nKey, _ args: CVarArg...) -> String {
        l10n.translate(key, in: l10n.language, arguments: args)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(session.effectName, systemImage: "slider.vertical.3")
                    .font(.headline)
                Spacer()
                Toggle(
                    "Bypass",
                    isOn: Binding(
                        get: { viewModel.activeEffectEditor?.isBypassed ?? session.isBypassed },
                        set: { _ in viewModel.toggleEffectBypass(trackID: session.trackID, effectID: session.effectID) }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)

                Button(tr(.doneButton)) {
                    viewModel.closeEffectParametersEditor()
                }
                .buttonStyle(.borderedProminent)
            }

            Divider()

            if let vst3View = session.vst3EditorView {
                let pref = session.vst3PreferredSize ?? NSSize(width: 720, height: 480)
                HostedVST3NSViewRepresentable(nsView: vst3View)
                    .frame(
                        minWidth: max(400, pref.width),
                        idealWidth: max(400, pref.width),
                        minHeight: max(260, pref.height),
                        idealHeight: max(260, pref.height)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 1. Native Plugin Cocoa View Controller when provided by the AudioUnit (`AUAudioUnit.requestViewController`)
                        if let customVC = session.customViewController {
                            HostedAUViewControllerRepresentable(viewController: customVC)
                                .frame(minHeight: 280)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Divider()
                        }

                        // 2. Interactive `AUParameterTree` Parameter Controls (guaranteed 100% parameter editability!)
                        let params = viewModel.activeEffectEditor?.parameters ?? session.parameters
                        if params.isEmpty {
                            Text("—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(params) { param in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(param.displayName)
                                            .font(.system(size: 12, weight: .medium))
                                        Spacer()
                                        Text(
                                            String(
                                                format: "%.2f%@",
                                                param.currentValue,
                                                param.unitName.map { " \($0)" } ?? ""
                                            )
                                        )
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.cyan)
                                    }

                                    if param.maxValue > param.minValue {
                                        Slider(
                                            value: Binding(
                                                get: { Double(param.currentValue) },
                                                set: { newVal in
                                                    viewModel.updateEffectParameter(
                                                        trackID: session.trackID,
                                                        effectID: session.effectID,
                                                        address: param.address,
                                                        value: Float(newVal)
                                                    )
                                                }
                                            ),
                                            in: Double(param.minValue)...Double(param.maxValue)
                                        )
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .frame(minHeight: 280, maxHeight: 480)
            }
        }
        .padding(18)
        .frame(
            minWidth: max(560, (session.vst3PreferredSize?.width ?? 560) + 36),
            idealWidth: max(620, (session.vst3PreferredSize?.width ?? 620) + 36)
        )
    }
}

// MARK: - AppKit Bridges (`AVPlayerView` & `AUViewController` Host)

private struct NLEAVPlayerLayerRepresentable: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

private struct HostedAUViewControllerRepresentable: NSViewControllerRepresentable {
    let viewController: NSViewController

    func makeNSViewController(context: Context) -> NSViewController {
        viewController
    }

    func updateNSViewController(_ nsViewController: NSViewController, context: Context) {}
}

private struct HostedVST3NSViewRepresentable: NSViewRepresentable {
    let nsView: NSView

    func makeNSView(context: Context) -> NSView {
        nsView
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif

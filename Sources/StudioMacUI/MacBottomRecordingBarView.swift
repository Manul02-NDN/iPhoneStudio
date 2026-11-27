#if os(macOS)
import SwiftUI
import StudioCore

public struct MacBottomDeckView: View {
    @Bindable var controller: MacStudioController

    public init(controller: MacStudioController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 1. Dismissible Status / Error Banner with Retry & Close Buttons (Section 9.12)
            if let banner = controller.activeBanner {
                statusBannerStrip(banner)
                Divider()
            }

            // 2. Latest Take Card — Appearing directly ABOVE the Bottom Recording Bar (Section 8.3 & Section 9.8)
            if let take = controller.latestTake {
                latestTakeCardStrip(take)
                Divider()
            }

            // 3. Bottom Recording Bar (Section 9.7 & Section 9.8)
            bottomRecordingTransportBar
        }
    }

    // MARK: - Status / Error Banner

    private func statusBannerStrip(_ banner: StudioStatusBanner) -> some View {
        let accent: Color = {
            switch banner.severity {
            case .info: return .cyan
            case .warning: return .orange
            case .error: return .red
            }
        }()
        let iconName: String = {
            switch banner.severity {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }()

        return HStack(spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(accent)

            Text(banner.message)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)

            Spacer()

            if banner.canRetry {
                Button(controller.tr(.retryButton)) {
                    controller.retryActiveBannerAction()
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.small)
            }

            Button(controller.tr(.closeButton)) {
                controller.dismissActiveBanner()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(accent.opacity(0.12))
    }

    // MARK: - Latest Take Card (Directly Above Recording Bar)

    private func latestTakeCardStrip(_ take: CompletedTakeRecord) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title3)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(controller.tr(.latestTakeCardTitle))
                        .font(.system(size: 10, weight: .bold))
                        .textCase(.uppercase)
                        .foregroundStyle(.green)

                    Text(take.displayName)
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(.secondary)

                    Text(StudioNLEViewModel.formatTimecode(take.durationSeconds))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Text("\(take.resolutionWidth)×\(take.resolutionHeight) · \(Int(take.fps.rounded())) fps · \(take.videoCodec.localizedName(using: controller.l10n)) · \(take.sampleRate.localizedName(using: controller.l10n)) \(take.audioFormat.localizedName(using: controller.l10n))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Text("·")
                        .foregroundStyle(.secondary)

                    // Actual Measured Average Video Bitrate (Section 8.3)
                    Text(controller.tr(.latestTakeMeasuredBitrateFormat, take.measuredVideoAverageBitrateMbps))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.cyan)
                }
            }

            Spacer(minLength: 10)

            HStack(spacing: 8) {
                Button {
                    controller.openTakeFile(take)
                } label: {
                    Label(controller.tr(.takeOpenFileButton), systemImage: "play.rectangle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    controller.revealTakeInFinder(take)
                } label: {
                    Label(controller.tr(.takeShowInFinderButton), systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Task { await controller.openTakeInEditor(take) }
                } label: {
                    Label(controller.tr(.takeOpenInEditorButton), systemImage: "scissors")
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .controlSize(.small)

                Button {
                    controller.dismissLatestTakeCard()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(controller.tr(.closeButton))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Bottom Recording Bar (`REC` ⌘R, `Pause`, `Stop` ⌘., `Cancel`, Timer, Summary, Explicit `Save Folder` Label + Folder Button)

    private var bottomRecordingTransportBar: some View {
        HStack(spacing: 12) {
            // Transport Controls
            HStack(spacing: 8) {
                // REC Button (⌘R)
                Button {
                    Task { await controller.startRecording() }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 9, height: 9)
                        Text(controller.tr(.recordStartButton))
                            .font(.system(size: 12, weight: .heavy))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!controller.lifecycleState.canStartRecording)
                .keyboardShortcut("r", modifiers: [.command])

                // Pause / Resume Button
                Button {
                    controller.togglePauseResumeRecording()
                } label: {
                    Label(
                        controller.lifecycleState.canResume
                            ? controller.tr(.recordResumeButton)
                            : controller.tr(.recordPauseButton),
                        systemImage: controller.lifecycleState.canResume ? "play.fill" : "pause.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(!controller.lifecycleState.canPause && !controller.lifecycleState.canResume)

                // Stop Button (⌘.)
                Button {
                    Task { await controller.stopRecording() }
                } label: {
                    Label(controller.tr(.recordStopButton), systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(!controller.lifecycleState.canStop)
                .keyboardShortcut(".", modifiers: [.command])

                // Cancel Button (opens confirmation dialog during prep/recording!)
                Button(role: .destructive) {
                    controller.requestCancelRecording()
                } label: {
                    Text(controller.tr(.recordCancelButton))
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(!controller.lifecycleState.canCancel)
            }

            Divider()
                .frame(height: 24)

            // Live Timer & Lifecycle Badge
            HStack(spacing: 8) {
                Text(controller.formattedRecordingTimer)
                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                    .foregroundStyle(timerTextColor)

                Text(lifecycleLocalizedStatus)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(timerTextColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(timerTextColor)
            }

            Spacer(minLength: 8)

            // Active Format Summary
            Text(controller.recordingFormatSummaryString)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Divider()
                .frame(height: 24)

            // Explicit `Save Folder` Label + Folder Name Button (Section 9.8)
            HStack(spacing: 6) {
                Text(controller.tr(.saveFolderLabel))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Button {
                    controller.promptChooseSaveFolder()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.cyan)
                        Text(controller.saveOptions.macSaveFolderDisplayName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!controller.canModifyCaptureConfiguration)
                .help(controller.saveOptions.macSaveFolderPath)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var timerTextColor: Color {
        switch controller.lifecycleState {
        case .recording: return .red
        case .paused: return .orange
        case .preparing, .finalizingTransfer, .processingAudioAndMuxing: return .cyan
        case .idle, .cancellingConfirmation: return .primary
        }
    }

    private var lifecycleLocalizedStatus: String {
        switch controller.lifecycleState {
        case .idle:
            return controller.tr(.lifecycleIdle)
        case .preparing:
            return controller.tr(.lifecyclePreparing)
        case .recording:
            return controller.tr(.lifecycleRecording)
        case .paused:
            return controller.tr(.lifecyclePaused)
        case .finalizingTransfer(_, let progress):
            return "\(controller.tr(.lifecycleFinalizingTransfer)) \(Int((progress * 100).rounded()))%"
        case .processingAudioAndMuxing:
            return controller.tr(.lifecycleProcessingAudioAndMuxing)
        case .cancellingConfirmation:
            return controller.tr(.recordCancelButton)
        }
    }
}
#endif

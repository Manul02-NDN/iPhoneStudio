import SwiftUI
import StudioCore

@MainActor
public struct IOSRemoteMixerSectionView: View {
    @Bindable public var controller: IOSCameraStudioController

    public init(controller: IOSCameraStudioController) {
        self.controller = controller
    }

    public var body: some View {
        let l10n = controller.l10n
        let mixer = controller.mixerState
        let meters = controller.latestMixerMeters

        Section {
            // Master Stereo Out Strip
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(l10n.tr(.mixerMasterStereoOutTitle), systemImage: "hifispeaker.2.fill")
                        .font(.headline)
                    Spacer()
                    Text(String(format: "%d%%", Int((mixer.masterVolume * 100.0).rounded())))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                // Separate L and R Master Stereo Meters
                VStack(spacing: 4) {
                    IOSAudioMeterBar(label: "L", peak: meters.masterLeftPeak, rms: meters.masterLeftRMS)
                    IOSAudioMeterBar(label: "R", peak: meters.masterRightPeak, rms: meters.masterRightRMS)
                }

                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.1.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { mixer.masterVolume },
                            set: { controller.setRemoteMixerMasterVolume($0) }
                        ),
                        in: 0.0...1.5
                    )
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker(
                    l10n.tr(.mixerMasterSampleRateLabel),
                    selection: Binding(
                        get: { mixer.masterSampleRate },
                        set: { controller.setRemoteMixerMasterSampleRate($0) }
                    )
                ) {
                    ForEach(MasterSampleRate.allCases, id: \.self) { rate in
                        Text(rate.localizedName(using: l10n)).tag(rate)
                    }
                }

                Picker(
                    l10n.tr(.mixerMasterOutputFormatLabel),
                    selection: Binding(
                        get: { mixer.masterAudioFormat },
                        set: { controller.setRemoteMixerMasterAudioFormat($0) }
                    )
                ) {
                    ForEach(MasterAudioFormat.allCases, id: \.self) { fmt in
                        Text(fmt.localizedName(using: l10n)).tag(fmt)
                    }
                }
            }
            .padding(.vertical, 4)

            // Add Audio Source Menu (choose explicit device & channel count)
            let devices = mixer.availableInputDevices.isEmpty
                ? [AudioDeviceDescriptor.defaultIPhoneMicrophone]
                : mixer.availableInputDevices
            Menu {
                ForEach(devices) { dev in
                    let devName = dev.isIPhoneMicrophone
                        ? l10n.tr(.mixerIPhoneMicrophoneName)
                        : dev.name
                    let channelCount = max(
                        dev.monoInputs.count,
                        dev.stereoInputs.isEmpty ? 1 : dev.stereoInputs.count + 1
                    )
                    Button {
                        controller.addRemoteMixerSource(preferredDeviceID: dev.id)
                    } label: {
                        Label(
                            "\(devName) · \(channelCount) ch",
                            systemImage: dev.isIPhoneMicrophone ? "iphone" : "mic.fill"
                        )
                    }
                }
                Divider()
                Button {
                    controller.refreshRemoteMixerAudioDevices()
                } label: {
                    Label(l10n.tr(.mixerRefreshDevicesButton), systemImage: "arrow.clockwise")
                }
            } label: {
                Label(l10n.tr(.mixerAddSourceButton), systemImage: "plus.circle.fill")
                    .fontWeight(.medium)
            }
        } header: {
            Text(l10n.tr(.remoteMixerTitle))
        }

        // Individual Source Channel Cards
        ForEach(mixer.sources) { source in
            Section {
                IOSRemoteMixerSourceCard(
                    source: source,
                    availableDevices: mixer.availableInputDevices.isEmpty
                        ? [.defaultIPhoneMicrophone]
                        : mixer.availableInputDevices,
                    meterReading: meters.sourceMeters[source.id],
                    l10n: l10n,
                    onSelectDevice: { devID in
                        controller.selectRemoteMixerSourceDevice(sourceID: source.id, deviceID: devID)
                    },
                    onSelectInput: { input in
                        controller.selectRemoteMixerSourceInput(sourceID: source.id, input: input)
                    },
                    onVolumeChanged: { vol in
                        controller.setRemoteMixerSourceVolume(sourceID: source.id, volume: vol)
                    },
                    onPanChanged: { pan in
                        controller.setRemoteMixerSourcePanOrBalance(sourceID: source.id, value: pan)
                    },
                    onResetPanCenter: {
                        controller.resetRemoteMixerSourcePanToCenter(sourceID: source.id)
                    },
                    onDelayChanged: { ms in
                        controller.setRemoteMixerSourceDelayMs(sourceID: source.id, delayMs: ms)
                    },
                    onToggleMute: {
                        controller.toggleRemoteMixerSourceMute(sourceID: source.id)
                    },
                    onToggleSolo: {
                        controller.toggleRemoteMixerSourceSolo(sourceID: source.id)
                    },
                    onToggleKeepSpeech: {
                        controller.toggleRemoteMixerSourceKeepSpeech(sourceID: source.id)
                    },
                    onRemoveSource: {
                        controller.removeRemoteMixerSource(sourceID: source.id)
                    }
                )
            }
        }
    }
}

private struct IOSRemoteMixerSourceCard: View {
    let source: MixerSourceChannel
    let availableDevices: [AudioDeviceDescriptor]
    let meterReading: ChannelMeterReading?
    let l10n: LocalizationManager
    let onSelectDevice: (String) -> Void
    let onSelectInput: (AudioInputChannelSelection) -> Void
    let onVolumeChanged: (Double) -> Void
    let onPanChanged: (Double) -> Void
    let onResetPanCenter: () -> Void
    let onDelayChanged: (Int) -> Void
    let onToggleMute: () -> Void
    let onToggleSolo: () -> Void
    let onToggleKeepSpeech: () -> Void
    let onRemoveSource: () -> Void

    private var activeDeviceDescriptor: AudioDeviceDescriptor {
        availableDevices.first(where: { $0.id == source.deviceID })
            ?? AudioDeviceDescriptor.makeWithChannelCount(
                id: source.deviceID,
                name: source.deviceName,
                isIPhoneMicrophone: source.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id,
                channelCount: source.inputSelection.isStereo ? 2 : 1
            )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Card Header: Device Name + Remove (`×`) Button
            HStack {
                Label(
                    source.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id
                        ? l10n.tr(.mixerIPhoneMicrophoneName)
                        : source.deviceName,
                    systemImage: source.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id ? "iphone" : "mic.fill"
                )
                .font(.subheadline.weight(.semibold))

                Spacer()

                Button(role: .destructive, action: onRemoveSource) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.tr(.mixerRemoveSourceTooltip))
            }

            // Device Picker
            Picker(
                l10n.tr(.mixerDeviceLabel),
                selection: Binding(
                    get: { source.deviceID },
                    set: { onSelectDevice($0) }
                )
            ) {
                ForEach(availableDevices) { dev in
                    Text(dev.isIPhoneMicrophone ? l10n.tr(.mixerIPhoneMicrophoneName) : dev.name)
                        .tag(dev.id)
                }
            }

            // Separate Mono Inputs & Overlapping Stereo Pairs (`1–2`, `2–3`, `3–4`...) Menu
            HStack {
                Text(l10n.tr(.mixerInputChannelLabel))
                    .font(.subheadline)
                Spacer()
                Menu {
                    if !activeDeviceDescriptor.monoInputs.isEmpty {
                        Section(l10n.tr(.mixerMonoInputsGroup)) {
                            ForEach(activeDeviceDescriptor.monoInputs, id: \.self) { monoItem in
                                Button {
                                    onSelectInput(monoItem)
                                } label: {
                                    HStack {
                                        Text(monoItem.displayTitle)
                                        if source.inputSelection == monoItem {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !activeDeviceDescriptor.stereoInputs.isEmpty {
                        Section(l10n.tr(.mixerStereoPairsGroup)) {
                            ForEach(activeDeviceDescriptor.stereoInputs, id: \.self) { stereoItem in
                                Button {
                                    onSelectInput(stereoItem)
                                } label: {
                                    HStack {
                                        Text(stereoItem.displayTitle)
                                        if source.inputSelection == stereoItem {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(source.inputSelection.displayTitle)
                            .font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                }
            }

            // Level Meter: 1 bar for Mono, separate L & R bars for Stereo (Section 6.5)
            if source.inputSelection.isStereo {
                let (lp, lr, rp, rr): (Float, Float, Float, Float) = {
                    if case .stereo(let lPeak, let lRMS, let rPeak, let rRMS) = meterReading {
                        return (lPeak, lRMS, rPeak, rRMS)
                    }
                    return (0, 0, 0, 0)
                }()
                VStack(spacing: 4) {
                    IOSAudioMeterBar(label: "L", peak: lp, rms: lr)
                    IOSAudioMeterBar(label: "R", peak: rp, rms: rr)
                }
            } else {
                let (pk, rmsVal): (Float, Float) = {
                    switch meterReading {
                    case .mono(let p, let r):
                        return (p, r)
                    case .stereo(let lp, let lr, let rp, let rr):
                        return (max(lp, rp), (lr + rr) * 0.5)
                    case .none:
                        return (0, 0)
                    }
                }()
                IOSAudioMeterBar(label: "M", peak: pk, rms: rmsVal)
            }

            // Volume Slider + Red Mute + Yellow Solo (Section 6.6 & 6.8)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(l10n.tr(.mixerVolumeLabel))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%d%%", Int((source.volume * 100.0).rounded())))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { source.volume },
                            set: { onVolumeChanged($0) }
                        ),
                        in: MixerSourceChannel.minVolume...MixerSourceChannel.maxVolume
                    )

                    // Red Mute Button
                    Button(action: onToggleMute) {
                        Text("M")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(source.isMuted ? Color.white : Color.primary)
                            .frame(width: 34, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(source.isMuted ? Color.red : Color.secondary.opacity(0.18))
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.tr(.mixerMuteButton))

                    // Yellow Solo Button
                    Button(action: onToggleSolo) {
                        Text("S")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(source.isSoloed ? Color.black : Color.primary)
                            .frame(width: 34, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(source.isSoloed ? Color.yellow : Color.secondary.opacity(0.18))
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.tr(.mixerSoloButton))
                }
            }

            // Pan (Mono) / Balance (Stereo) + Return to Center (Section 6.6)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(source.inputSelection.isStereo ? l10n.tr(.mixerBalanceLabel) : l10n.tr(.mixerPanLabel))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formatPanValue(source.panOrBalance))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(l10n.tr(.mixerCenterResetButton), action: onResetPanCenter)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(abs(source.panOrBalance) < 0.005)
                }

                Slider(
                    value: Binding(
                        get: { source.panOrBalance },
                        set: { onPanChanged($0) }
                    ),
                    in: -1.0...1.0
                )
            }

            // Keep Speech («Оставить речь») Toggle (Section 6.9 & 6.12)
            Toggle(
                isOn: Binding(
                    get: { source.keepSpeechEnabled },
                    set: { _ in onToggleKeepSpeech() }
                )
            ) {
                Label(l10n.tr(.mixerKeepSpeechToggle), systemImage: "waveform.badge.mic")
                    .font(.subheadline)
            }

            // Delay Compensation Stepper (-150 .. +150 ms, 1 ms step)
            Stepper(
                value: Binding(
                    get: { source.delayMilliseconds },
                    set: { onDelayChanged($0) }
                ),
                in: MixerSourceChannel.minDelayMs...MixerSourceChannel.maxDelayMs,
                step: 1
            ) {
                HStack {
                    Text(l10n.tr(.mixerDelayMsLabel))
                        .font(.subheadline)
                    Spacer()
                    Text("\(source.delayMilliseconds > 0 ? "+" : "")\(source.delayMilliseconds) ms")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func formatPanValue(_ val: Double) -> String {
        if abs(val) < 0.01 { return "C" }
        let pct = Int((abs(val) * 100.0).rounded())
        return val < 0 ? "L\(pct)" : "R\(pct)"
    }
}

public struct IOSAudioMeterBar: View {
    public let label: String
    public let peak: Float
    public let rms: Float

    public init(label: String, peak: Float, rms: Float) {
        self.label = label
        self.peak = peak
        self.rms = rms
    }

    public var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .leading)

            GeometryReader { geo in
                let width = max(1.0, geo.size.width)
                let rmsNorm = CGFloat(Self.normalizedMeterLevel(rms))
                let peakNorm = CGFloat(Self.normalizedMeterLevel(peak))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18))

                    LinearGradient(
                        colors: [.green, .yellow, .red],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: width)
                    .mask(alignment: .leading) {
                        Capsule()
                            .frame(width: max(2.0, width * rmsNorm))
                    }

                    if peakNorm > 0.02 {
                        Rectangle()
                            .fill(peakNorm > 0.92 ? Color.red : Color.white.opacity(0.85))
                            .frame(width: 2.0, height: geo.size.height)
                            .offset(x: min(width - 2.0, width * peakNorm))
                    }
                }
            }
            .frame(height: 7)
        }
    }

    private static func normalizedMeterLevel(_ linear: Float) -> Float {
        guard linear > 0.0001 else { return 0.0 }
        let db = 20.0 * log10(min(1.5, linear))
        // Map [-60 dB .. 0 dB] -> [0.0 .. 1.0]
        return min(1.0, max(0.0, (db + 60.0) / 60.0))
    }
}

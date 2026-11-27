import Foundation
import Observation

public enum L10nKey: String, CaseIterable, Codable, Hashable, Sendable {
    // App & General
    case appTitleMac
    case appTitleIOS
    case languageMenuTitle
    case settingsTitle
    case closeButton
    case cancelButton
    case confirmButton
    case saveButton
    case deleteButton
    case retryButton
    case dismissButton
    case doneButton
    case enabledLabel
    case disabledLabel

    // Top Toolbar & Inspector Switcher (Mac)
    case toolbarLanguage
    case toolbarSetups
    case toolbarTakes
    case toolbarMetronome
    case toolbarVideoSource
    case toolbarShowInspector
    case toolbarHideInspector
    case monitorEnterFullScreen
    case monitorExitFullScreen
    case inspectorTabCamera
    case inspectorTabMixer

    // Video Sources & Connection
    case sourceRemoteIPhone
    case sourceMacBuiltInFaceTime
    case sourceMacExternalCamera
    case connectionStateDisconnected
    case connectionStateDiscovering
    case connectionStatePairing
    case connectionStateConnected
    case connectionConnectedToFormat
    case connectionRouteWiFi
    case connectionRouteWired
    case deviceDisplayNameLabel
    case deviceDisplayNamePlaceholder
    case pairingEnterSixDigitCode
    case pairingCodeOnIPhonePrompt
    case pairingConfirmSheetTitle
    case pairingConfirmCodeMessageFormat
    case pairingSubmitCodeButton
    case pairingTrustedMacLabel
    case pairingManualReconnectButton
    case pairingDisconnectFromMacButton
    case pairingResetUnpairButton
    case pairingRejectedError

    // Camera Lenses
    case lensUltraWide0_5x
    case lensWide1x
    case lensTelephoto2x
    case lensTelephoto3x
    case lensTelephoto5x
    case lensFront
    case lensMacCamera
    case lensCustomFormat

    // Capture Panel & Parameters
    case panelCaptureTitle
    case capturePhysicalLens
    case captureOrientation
    case orientationLandscape
    case orientationPortrait
    case captureResolution
    case resolution480p
    case resolution720p
    case resolution1080p
    case resolution1440p
    case resolution2160p
    case captureFrameRate
    case fpsFormat
    case captureVideoCodec
    case codecH264
    case codecH264Compatible
    case codecHEVC
    case captureTargetBitrate
    case bitrateMbpsFormat
    case sdrRec709PipelineBadge
    case captureAutoRotateToggle

    // Preview & LANVid Panel
    case panelPreviewTitle
    case previewPresetLabel
    case previewMatchRecordingQualityToggle
    case previewLatencyLabel
    case previewLatencyModeAuto
    case previewLatencyModeManual
    case previewLatencyMsFormat
    case previewManualLatencyWarningFormat
    case mixerRefreshDevicesButton
    case previewPreset480Light
    case previewPreset720Smooth
    case previewPreset1080Detailed
    case previewPreset1440_2K
    case previewPreset2160_4K
    case previewAdaptiveDowngradeNoticeFormat
    case previewTransportLANVidPrivate
    case previewTransportJPEGFallback
    case previewTransportLocalDirect
    case previewActualResolution
    case previewActualFPS
    case previewNetworkBitrate
    case previewBitrateUnavailable
    case previewMeasuredBitrateMbpsFormat
    case previewDroppedStaleFrames
    case publicLANVidBroadcastTitle
    case publicLANVidBroadcastToggle
    case publicLANVidBroadcastQuality
    case publicLANVidTargetReceiver
    case publicLANVidScanButton
    case publicLANVidActiveClientsFormat
    case publicLANVidCopyURLButton
    case publicLANVidBadgeLiveFormat
    case publicLANVidBadgeOff

    // Zoom, Crop & Minimap Panel
    case panelZoomTitle
    case cameraOpticalZoomLabel
    case zoomOpticalTag
    case zoomCropTag
    case zoomScrollHint
    case cropStatusFullFrame
    case cropStatusActive
    case cropResetButton
    case cropZoomInButton
    case cropZoomOutButton
    case minimapTitle
    case minimapSnapCornerTopLeading
    case minimapSnapCornerTopTrailing
    case minimapSnapCornerBottomLeading
    case minimapSnapCornerBottomTrailing

    // Save & Recording Panel
    case panelSaveTitle
    case saveDestinationLabel
    case saveDestinationMacFolder
    case saveDestinationIPhonePhotos
    case saveCustomFileNameLabel
    case saveCustomFileNamePlaceholder
    case saveFolderLabel
    case saveChooseFolderButton
    case saveCompactH264AACToggle
    case saveSeparateSourceStemsToggle
    case saveKeepFullFrameWhenCroppedToggle

    // Recording Transport & Lifecycle
    case recordStartButton
    case recordPauseButton
    case recordResumeButton
    case recordStopButton
    case recordCancelButton
    case recordCancelConfirmTitle
    case recordCancelConfirmMessage
    case recordCancelConfirmDestructive
    case recordKeepRecordingButton
    case lifecycleIdle
    case lifecyclePreparing
    case lifecycleRecording
    case lifecyclePaused
    case lifecycleFinalizingTransfer
    case lifecycleProcessingAudioAndMuxing

    // Audio Mixer & Remote Mixer
    case mixerPanelTitle
    case remoteMixerTitle
    case mixerAddSourceButton
    case mixerRemoveSourceTooltip
    case mixerDeviceLabel
    case mixerInputChannelLabel
    case mixerMonoInputsGroup
    case mixerStereoPairsGroup
    case mixerIPhoneMicrophoneName
    case mixerVolumeLabel
    case mixerPanLabel
    case mixerBalanceLabel
    case mixerCenterResetButton
    case mixerDelayMsLabel
    case mixerMuteButton
    case mixerSoloButton
    case mixerKeepSpeechToggle
    case mixerLiveMonitoringToggle
    case mixerMonitoringOutputDeviceLabel
    case mixerMasterStereoOutTitle
    case mixerMasterSampleRateLabel
    case sampleRate44_1kHz
    case sampleRate48kHz
    case mixerMasterOutputFormatLabel
    case audioFormatAAC160k
    case audioFormatPCM16
    case audioFormatPCM24

    // Metronome & 9 Sounds
    case metronomeTitle
    case metronomeToggleOn
    case metronomeToggleOff
    case metronomeTempoInputLabel
    case metronomePressEnterHint
    case metronomeActiveTempoFormat
    case metronomeBeatsPerBarLabel
    case metronomeAccentsLabel
    case metronomeResetAllAccentsButton
    case metronomeSoundLabel
    case metronomeVolumeLabel
    case metronomeRecordInMasterMixToggle
    case metronomeSoundWood
    case metronomeSoundDigital
    case metronomeSoundSoft
    case metronomeSoundSharp
    case metronomeSoundThin
    case metronomeSoundWide
    case metronomeSoundKick
    case metronomeSoundSnare
    case metronomeSoundHiHat

    // Setups & Ghost Frame
    case setupsMenuTitle
    case setupCreateNewButton
    case setupUpdateCurrentButton
    case setupDeleteButton
    case setupNamePlaceholder
    case ghostFrameSubmenuTitle
    case ghostFrameCaptureReferenceButton
    case ghostFrameShowOverlayToggle
    case ghostFrameOpacityLabel
    case ghostFrameClearReferenceButton

    // Takes, Incomplete Takes Journal & Disk Space
    case latestTakeCardTitle
    case latestTakeMeasuredBitrateFormat
    case takeOpenFileButton
    case takeShowInFinderButton
    case takeOpenInEditorButton
    case recentTakesTitle
    case takeMoveToTrashButton
    case takeMoveToTrashConfirmTitle
    case takeMoveToTrashConfirmMessage
    case incompleteTakesJournalTitle
    case incompleteTakeStatusInterrupted
    case incompleteTakeStatusRetrying
    case incompleteTakeStatusDeferred
    case incompleteTakeStatusFailedFormat
    case incompleteTakeRetryButton
    case incompleteTakeDeferButton
    case incompleteTakeDeleteButton
    case incompleteTakeDeleteConfirmTitle
    case incompleteTakeDeleteConfirmMessage
    case importVideoFromIPhonePhotosButton
    case sendPhotosVideoToMacEditorButton
    case diskSpaceLowWarningFormat
    case diskSpaceCriticalErrorFormat

    // Built-in NLE Editor & Audio Units
    case nleEditorWindowTitle
    case nlePlayButton
    case nlePauseButton
    case nleSetInPointButton
    case nleSetOutPointButton
    case nleTrimStartButton
    case nleTrimEndButton
    case nleCutMiddleRippleButton
    case nleUndoCutButton
    case nleRevertToOriginalButton
    case nleExportMOVButton
    case nleVideoTrackTitle
    case nleAudioTracksSectionTitle
    case nleAddAudioUnitEffectButton
    case nleRemoveEffectButton
    case nleConfigureEffectParametersButton
    case nleNoEffectsPlaceholder

    // Status & Error Banners
    case statusReconnectingToPeer
    case statusTransferResumingFormat
    case errorTransferIntegrityFailed
    case errorNetworkDisconnected
    case errorCameraUnavailable
}

@Observable
public final class LocalizationManager: @unchecked Sendable {
    public static let userDefaultsKey = "studio.selectedLanguage"
    public static let shared = LocalizationManager()

    private let lock = NSLock()
    private let userDefaults: UserDefaults
    private var storedLanguage: StudioLanguage

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        if let raw = userDefaults.string(forKey: Self.userDefaultsKey),
           let parsed = StudioLanguage(rawValue: raw) {
            self.storedLanguage = parsed
        } else {
            self.storedLanguage = .en
            userDefaults.set(StudioLanguage.en.rawValue, forKey: Self.userDefaultsKey)
        }
    }

    public var language: StudioLanguage {
        get {
            access(keyPath: \.language)
            lock.lock()
            defer { lock.unlock() }
            return storedLanguage
        }
        set {
            withMutation(keyPath: \.language) {
                lock.lock()
                storedLanguage = newValue
                userDefaults.set(newValue.rawValue, forKey: Self.userDefaultsKey)
                lock.unlock()
            }
        }
    }

    public func tr(_ key: L10nKey, _ args: CVarArg...) -> String {
        let activeLanguage = language
        return translate(key, in: activeLanguage, arguments: args)
    }

    public func translate(_ key: L10nKey, in targetLanguage: StudioLanguage, arguments: [CVarArg] = []) -> String {
        let template = Self.lookupTemplate(for: key, in: targetLanguage)
        guard !arguments.isEmpty else {
            return template
        }
        let locale = Locale(identifier: targetLanguage.localeIdentifier)
        return String(format: template, locale: locale, arguments: arguments)
    }

    public static func lookupTemplate(for key: L10nKey, in language: StudioLanguage) -> String {
        let catalog: [L10nKey: String]
        switch language {
        case .en:
            catalog = englishCatalog
        case .uk:
            catalog = ukrainianCatalog
        case .ru:
            catalog = russianCatalog
        }
        return catalog[key] ?? englishCatalog[key] ?? key.rawValue
    }

    // MARK: - Complete English Catalog (Default)

    public static let englishCatalog: [L10nKey: String] = [
        .appTitleMac: "iPhone Studio",
        .appTitleIOS: "iPhone Studio Camera",
        .languageMenuTitle: "Language",
        .settingsTitle: "Settings",
        .closeButton: "Close",
        .cancelButton: "Cancel",
        .confirmButton: "Confirm",
        .saveButton: "Save",
        .deleteButton: "Delete",
        .retryButton: "Retry",
        .dismissButton: "Dismiss",
        .doneButton: "Done",
        .enabledLabel: "On",
        .disabledLabel: "Off",

        .toolbarLanguage: "Language",
        .toolbarSetups: "Setups",
        .toolbarTakes: "Takes",
        .toolbarMetronome: "Metronome",
        .toolbarVideoSource: "Camera Device",
        .toolbarShowInspector: "Show Inspector",
        .toolbarHideInspector: "Hide Inspector",
        .monitorEnterFullScreen: "Full Screen",
        .monitorExitFullScreen: "Exit Full Screen",
        .inspectorTabCamera: "Camera",
        .inspectorTabMixer: "Mixer",

        .sourceRemoteIPhone: "iPhone Camera",
        .sourceMacBuiltInFaceTime: "FaceTime HD Camera",
        .sourceMacExternalCamera: "External Mac Camera",
        .connectionStateDisconnected: "Disconnected",
        .connectionStateDiscovering: "Searching on Local Network…",
        .connectionStatePairing: "Pairing…",
        .connectionStateConnected: "Connected",
        .connectionConnectedToFormat: "Connected to %@",
        .connectionRouteWiFi: "Wi-Fi",
        .connectionRouteWired: "Wired Network",
        .deviceDisplayNameLabel: "iPhone Display Name",
        .deviceDisplayNamePlaceholder: "Studio iPhone",
        .pairingEnterSixDigitCode: "Enter 6-Digit Pairing Code",
        .pairingCodeOnIPhonePrompt: "Enter the 6-digit code shown on iPhone Studio Camera.",
        .pairingConfirmSheetTitle: "Pair with Mac",
        .pairingConfirmCodeMessageFormat: "Verification Code: %@",
        .pairingSubmitCodeButton: "Pair Device",
        .pairingTrustedMacLabel: "Trusted Mac Paired",
        .pairingManualReconnectButton: "Reconnect",
        .pairingDisconnectFromMacButton: "Disconnect from Mac",
        .pairingResetUnpairButton: "Reset Pairing",
        .pairingRejectedError: "Pairing failed: invalid verification code or untrusted peer.",

        .lensUltraWide0_5x: "Ultra Wide 0.5×",
        .lensWide1x: "Main Wide 1×",
        .lensTelephoto2x: "Telephoto 2×",
        .lensTelephoto3x: "Telephoto 3×",
        .lensTelephoto5x: "Telephoto 5×",
        .lensFront: "Front Camera",
        .lensMacCamera: "Mac Camera",
        .lensCustomFormat: "Lens %@",

        .panelCaptureTitle: "Capture",
        .capturePhysicalLens: "Lens",
        .captureOrientation: "Orientation",
        .orientationLandscape: "Landscape",
        .orientationPortrait: "Portrait",
        .captureResolution: "Resolution",
        .resolution480p: "480p",
        .resolution720p: "720p HD",
        .resolution1080p: "Full HD (1080p)",
        .resolution1440p: "2K / 1440p",
        .resolution2160p: "4K (2160p)",
        .captureFrameRate: "Frame Rate",
        .fpsFormat: "%d fps",
        .captureVideoCodec: "Video Codec",
        .codecH264: "H.264",
        .codecH264Compatible: "H.264 Compatibility Mode",
        .codecHEVC: "HEVC (H.265)",
        .captureTargetBitrate: "Target Bitrate",
        .bitrateMbpsFormat: "%d Mbps",
        .sdrRec709PipelineBadge: "SDR Rec.709",
        .captureAutoRotateToggle: "Auto-Rotate with iPhone",

        .panelPreviewTitle: "Preview",
        .previewPresetLabel: "Preview Quality",
        .previewMatchRecordingQualityToggle: "Match Recording Quality (Res, Bitrate & FPS)",
        .previewLatencyLabel: "Latency Buffer",
        .previewLatencyModeAuto: "Auto",
        .previewLatencyModeManual: "Manual",
        .previewLatencyMsFormat: "%d ms",
        .previewManualLatencyWarningFormat: "Buffer (%d ms) is too low for stable %d fps — raise to ~%d ms or switch to Auto",
        .mixerRefreshDevicesButton: "Refresh Audio Devices",
        .previewPreset480Light: "480p Light",
        .previewPreset720Smooth: "720p Smooth",
        .previewPreset1080Detailed: "1080p Detailed",
        .previewPreset1440_2K: "1440p 2K",
        .previewPreset2160_4K: "2160p 4K",
        .previewAdaptiveDowngradeNoticeFormat: "Auto-stepped down to %@ due to network bandwidth",
        .previewTransportLANVidPrivate: "LANVid Private",
        .previewTransportJPEGFallback: "JPEG Fallback",
        .previewTransportLocalDirect: "Local Camera",
        .previewActualResolution: "Actual Resolution",
        .previewActualFPS: "Actual FPS",
        .previewNetworkBitrate: "Network Bitrate",
        .previewBitrateUnavailable: "Unavailable",
        .previewMeasuredBitrateMbpsFormat: "%.2f Mbps",
        .previewDroppedStaleFrames: "Dropped Stale Frames",
        .publicLANVidBroadcastTitle: "Public LANVid Broadcast",
        .publicLANVidBroadcastToggle: "Enable Public LANVid Stream",
        .publicLANVidBroadcastQuality: "Broadcast Quality",
        .publicLANVidTargetReceiver: "LANVid Receiver (IP:Port)",
        .publicLANVidScanButton: "Scan LANVid Receivers",
        .publicLANVidActiveClientsFormat: "%d Receivers Connected",
        .publicLANVidCopyURLButton: "Copy LANVid URL",
        .publicLANVidBadgeLiveFormat: "LANVID PUBLIC · %@",
        .publicLANVidBadgeOff: "LANVID PUBLIC · OFF",

        .panelZoomTitle: "Zoom",
        .cameraOpticalZoomLabel: "Camera Zoom",
        .zoomOpticalTag: "Optical",
        .zoomCropTag: "Crop",
        .zoomScrollHint: "Scroll / Pinch to Zoom",
        .cropStatusFullFrame: "Full Frame (Uncropped)",
        .cropStatusActive: "Cropped Region Active",
        .cropResetButton: "Reset Crop",
        .cropZoomInButton: "Zoom In (+)",
        .cropZoomOutButton: "Zoom Out (−)",
        .minimapTitle: "Full-Frame Minimap",
        .minimapSnapCornerTopLeading: "Top Left",
        .minimapSnapCornerTopTrailing: "Top Right",
        .minimapSnapCornerBottomLeading: "Bottom Left",
        .minimapSnapCornerBottomTrailing: "Bottom Right",

        .panelSaveTitle: "Save",
        .saveDestinationLabel: "Destination",
        .saveDestinationMacFolder: "Mac Folder",
        .saveDestinationIPhonePhotos: "iPhone Photos",
        .saveCustomFileNameLabel: "File Name",
        .saveCustomFileNamePlaceholder: "StudioTake",
        .saveFolderLabel: "Save Folder",
        .saveChooseFolderButton: "Choose Folder…",
        .saveCompactH264AACToggle: "Compact H.264 + AAC 160 kbps",
        .saveSeparateSourceStemsToggle: "Save Separate Source Tracks (48 kHz / 24-bit)",
        .saveKeepFullFrameWhenCroppedToggle: "Keep & Export Full-Frame Video",

        .recordStartButton: "REC",
        .recordPauseButton: "Pause",
        .recordResumeButton: "Resume",
        .recordStopButton: "Stop",
        .recordCancelButton: "Cancel",
        .recordCancelConfirmTitle: "Discard Current Take?",
        .recordCancelConfirmMessage: "Cancelling will permanently delete the temporary recording for this take.",
        .recordCancelConfirmDestructive: "Discard Take",
        .recordKeepRecordingButton: "Continue Recording",
        .lifecycleIdle: "Ready",
        .lifecyclePreparing: "Preparing Take…",
        .lifecycleRecording: "Recording",
        .lifecyclePaused: "Paused",
        .lifecycleFinalizingTransfer: "Transferring Original Video…",
        .lifecycleProcessingAudioAndMuxing: "Processing Audio & Assembling MOV…",

        .mixerPanelTitle: "Audio Mixer",
        .remoteMixerTitle: "Remote Mac Mixer",
        .mixerAddSourceButton: "Add Audio Source",
        .mixerRemoveSourceTooltip: "Remove Audio Source",
        .mixerDeviceLabel: "Audio Device",
        .mixerInputChannelLabel: "Input Channel",
        .mixerMonoInputsGroup: "Mono Inputs",
        .mixerStereoPairsGroup: "Stereo Pairs (Overlapping)",
        .mixerIPhoneMicrophoneName: "iPhone Microphone",
        .mixerVolumeLabel: "Volume",
        .mixerPanLabel: "Pan",
        .mixerBalanceLabel: "Balance",
        .mixerCenterResetButton: "Center",
        .mixerDelayMsLabel: "Delay (ms)",
        .mixerMuteButton: "Mute",
        .mixerSoloButton: "Solo",
        .mixerKeepSpeechToggle: "Keep Speech",
        .mixerLiveMonitoringToggle: "Live Monitoring",
        .mixerMonitoringOutputDeviceLabel: "Mac Output Device",
        .mixerMasterStereoOutTitle: "Stereo Out",
        .mixerMasterSampleRateLabel: "Sample Rate",
        .sampleRate44_1kHz: "44.1 kHz",
        .sampleRate48kHz: "48 kHz",
        .mixerMasterOutputFormatLabel: "Output Format",
        .audioFormatAAC160k: "MPEG-4 AAC 160 kbps",
        .audioFormatPCM16: "PCM 16-bit",
        .audioFormatPCM24: "PCM 24-bit",

        .metronomeTitle: "Metronome",
        .metronomeToggleOn: "Metronome On",
        .metronomeToggleOff: "Metronome Off",
        .metronomeTempoInputLabel: "Tempo (1–999 BPM)",
        .metronomePressEnterHint: "Press Enter to apply",
        .metronomeActiveTempoFormat: "Active Tempo: %d BPM",
        .metronomeBeatsPerBarLabel: "Beats",
        .metronomeAccentsLabel: "Beat Accents",
        .metronomeResetAllAccentsButton: "Reset All Accents",
        .metronomeSoundLabel: "Click Sound",
        .metronomeVolumeLabel: "Click Volume",
        .metronomeRecordInMasterMixToggle: "Record Click in Master Mix",
        .metronomeSoundWood: "Wood",
        .metronomeSoundDigital: "Digital",
        .metronomeSoundSoft: "Soft",
        .metronomeSoundSharp: "Sharp",
        .metronomeSoundThin: "Thin Click",
        .metronomeSoundWide: "Wide Click",
        .metronomeSoundKick: "Kick Drum",
        .metronomeSoundSnare: "Snare Drum",
        .metronomeSoundHiHat: "Hi-Hat",

        .setupsMenuTitle: "Shooting Setups",
        .setupCreateNewButton: "Save New Setup…",
        .setupUpdateCurrentButton: "Update Active Setup",
        .setupDeleteButton: "Delete Setup",
        .setupNamePlaceholder: "Setup Name",
        .ghostFrameSubmenuTitle: "Ghost Frame (Reference)",
        .ghostFrameCaptureReferenceButton: "Capture Reference Frame",
        .ghostFrameShowOverlayToggle: "Show Ghost Frame Overlay",
        .ghostFrameOpacityLabel: "Ghost Frame Opacity",
        .ghostFrameClearReferenceButton: "Clear Reference Frame",

        .latestTakeCardTitle: "Latest Take",
        .latestTakeMeasuredBitrateFormat: "Measured Video Bitrate: %.2f Mbps",
        .takeOpenFileButton: "Open",
        .takeShowInFinderButton: "Show in Finder",
        .takeOpenInEditorButton: "Edit",
        .recentTakesTitle: "Recent Takes",
        .takeMoveToTrashButton: "Move to Trash",
        .takeMoveToTrashConfirmTitle: "Move Take to Trash?",
        .takeMoveToTrashConfirmMessage: "The selected video file will be moved to Trash.",
        .incompleteTakesJournalTitle: "Incomplete Takes",
        .incompleteTakeStatusInterrupted: "Interrupted",
        .incompleteTakeStatusRetrying: "Retrying Transfer…",
        .incompleteTakeStatusDeferred: "Deferred",
        .incompleteTakeStatusFailedFormat: "Failed: %@",
        .incompleteTakeRetryButton: "Retry Save",
        .incompleteTakeDeferButton: "Defer",
        .incompleteTakeDeleteButton: "Delete Incomplete Take",
        .incompleteTakeDeleteConfirmTitle: "Delete Incomplete Take?",
        .incompleteTakeDeleteConfirmMessage: "Partial media files for this incomplete take will be permanently removed.",
        .importVideoFromIPhonePhotosButton: "Get Video from iPhone / Photos…",
        .sendPhotosVideoToMacEditorButton: "Send Video from Photos to Mac Editor",
        .diskSpaceLowWarningFormat: "Low disk space: %@ remaining.",
        .diskSpaceCriticalErrorFormat: "Insufficient disk space (%@ free). Recording paused/stopped.",

        .nleEditorWindowTitle: "Studio Take Editor",
        .nlePlayButton: "Play",
        .nlePauseButton: "Pause",
        .nleSetInPointButton: "Set In (I)",
        .nleSetOutPointButton: "Set Out (O)",
        .nleTrimStartButton: "Trim Start",
        .nleTrimEndButton: "Trim End",
        .nleCutMiddleRippleButton: "Cut Middle & Splice",
        .nleUndoCutButton: "Undo Cut",
        .nleRevertToOriginalButton: "Revert to Original",
        .nleExportMOVButton: "Export MOV…",
        .nleVideoTrackTitle: "Video Track",
        .nleAudioTracksSectionTitle: "Audio Tracks & Audio Units",
        .nleAddAudioUnitEffectButton: "Add Audio Unit Effect",
        .nleRemoveEffectButton: "Remove Effect",
        .nleConfigureEffectParametersButton: "Parameters",
        .nleNoEffectsPlaceholder: "No Audio Unit effects inserted",

        .statusReconnectingToPeer: "Connection interrupted — reconnecting to trusted device…",
        .statusTransferResumingFormat: "Resuming transfer from %@…",
        .errorTransferIntegrityFailed: "File integrity verification failed (SHA-256 mismatch).",
        .errorNetworkDisconnected: "Device disconnected from local network.",
        .errorCameraUnavailable: "Selected camera device is currently unavailable."
    ]

    // MARK: - Complete Ukrainian Catalog (Українська)

    public static let ukrainianCatalog: [L10nKey: String] = [
        .appTitleMac: "iPhone Studio",
        .appTitleIOS: "iPhone Studio Camera",
        .languageMenuTitle: "Мова",
        .settingsTitle: "Налаштування",
        .closeButton: "Закрити",
        .cancelButton: "Скасувати",
        .confirmButton: "Підтвердити",
        .saveButton: "Зберегти",
        .deleteButton: "Видалити",
        .retryButton: "Повторити",
        .dismissButton: "Сховати",
        .doneButton: "Готово",
        .enabledLabel: "Увімк.",
        .disabledLabel: "Вимк.",

        .toolbarLanguage: "Мова",
        .toolbarSetups: "Сетапи",
        .toolbarTakes: "Дублі",
        .toolbarMetronome: "Метроном",
        .toolbarVideoSource: "Джерело відео",
        .toolbarShowInspector: "Показати інспектор",
        .toolbarHideInspector: "Сховати інспектор",
        .monitorEnterFullScreen: "На весь екран",
        .monitorExitFullScreen: "Вийти з повного екрана",
        .inspectorTabCamera: "Camera",
        .inspectorTabMixer: "Mixer",

        .sourceRemoteIPhone: "Камера iPhone",
        .sourceMacBuiltInFaceTime: "Вбудована FaceTime HD Camera",
        .sourceMacExternalCamera: "Зовнішня камера Mac",
        .connectionStateDisconnected: "Відключено",
        .connectionStateDiscovering: "Пошук у локальній мережі…",
        .connectionStatePairing: "Сполучення…",
        .connectionStateConnected: "Підключено",
        .connectionConnectedToFormat: "Підключено до %@",
        .connectionRouteWiFi: "Wi-Fi",
        .connectionRouteWired: "Дротова мережа",
        .deviceDisplayNameLabel: "Ім’я iPhone у мережі",
        .deviceDisplayNamePlaceholder: "Студійний iPhone",
        .pairingEnterSixDigitCode: "Введіть 6-значний код сполучення",
        .pairingCodeOnIPhonePrompt: "Введіть 6-значний код, показаний на екрані iPhone Studio Camera.",
        .pairingConfirmSheetTitle: "Сполучення з Mac",
        .pairingConfirmCodeMessageFormat: "Код підтвердження: %@",
        .pairingSubmitCodeButton: "З’єднати в пару",
        .pairingTrustedMacLabel: "Довірений Mac підключено",
        .pairingManualReconnectButton: "Перепідключити",
        .pairingDisconnectFromMacButton: "Відключити Mac",
        .pairingResetUnpairButton: "Скинути сполучення",
        .pairingRejectedError: "Помилка сполучення: невірний код або недовірений пристрій.",

        .lensUltraWide0_5x: "Надширококутна 0,5×",
        .lensWide1x: "Основна 1×",
        .lensTelephoto2x: "Телеоб’єктив 2×",
        .lensTelephoto3x: "Телеоб’єктив 3×",
        .lensTelephoto5x: "Телеоб’єктив 5×",
        .lensFront: "Фронтальна камера",
        .lensMacCamera: "Камера Mac",
        .lensCustomFormat: "Об’єктив %@",

        .panelCaptureTitle: "Зйомка",
        .capturePhysicalLens: "Об’єктив",
        .captureOrientation: "Орієнтація",
        .orientationLandscape: "Горизонтальна",
        .orientationPortrait: "Вертикальна",
        .captureResolution: "Роздільна здатність",
        .resolution480p: "480p",
        .resolution720p: "720p HD",
        .resolution1080p: "Full HD (1080p)",
        .resolution1440p: "2K / 1440p",
        .resolution2160p: "4K (2160p)",
        .captureFrameRate: "Частота кадрів",
        .fpsFormat: "%d кадр/с",
        .captureVideoCodec: "Відеокодек",
        .codecH264: "H.264",
        .codecH264Compatible: "H.264 (режим сумісності)",
        .codecHEVC: "HEVC (H.265)",
        .captureTargetBitrate: "Цільовий бітрейт",
        .bitrateMbpsFormat: "%d Мбіт/с",
        .sdrRec709PipelineBadge: "SDR Rec.709",
        .captureAutoRotateToggle: "Автоповорот з iPhone",

        .panelPreviewTitle: "Передперегляд",
        .previewPresetLabel: "Якість передперегляду",
        .previewMatchRecordingQualityToggle: "Як у записі (роздільність, бітрейт і FPS)",
        .previewLatencyLabel: "Затримка (буфер)",
        .previewLatencyModeAuto: "Авто",
        .previewLatencyModeManual: "Вручну",
        .previewLatencyMsFormat: "%d мс",
        .previewManualLatencyWarningFormat: "Замало затримки (%d мс) для стабільних %d fps — збільште до ~%d мс або увімкніть Auto",
        .mixerRefreshDevicesButton: "Оновити аудіопристрої",
        .previewPreset480Light: "480p Light",
        .previewPreset720Smooth: "720p Smooth",
        .previewPreset1080Detailed: "1080p Detailed",
        .previewPreset1440_2K: "1440p 2K",
        .previewPreset2160_4K: "2160p 4K",
        .previewAdaptiveDowngradeNoticeFormat: "Автоматично знижено до %@ через пропускну здатність мережі",
        .previewTransportLANVidPrivate: "Закритий LANVid",
        .previewTransportJPEGFallback: "Резервний JPEG",
        .previewTransportLocalDirect: "Локальна камера",
        .previewActualResolution: "Фактична роздільна здатність",
        .previewActualFPS: "Фактичний FPS",
        .previewNetworkBitrate: "Мережевий бітрейт",
        .previewBitrateUnavailable: "Недоступно",
        .previewMeasuredBitrateMbpsFormat: "%.2f Мбіт/с",
        .previewDroppedStaleFrames: "Відкинуто застарілих кадрів",
        .publicLANVidBroadcastTitle: "Публічна LANVid-трансляція",
        .publicLANVidBroadcastToggle: "Увімкнути публічний LANVid-потік",
        .publicLANVidBroadcastQuality: "Якість трансляції",
        .publicLANVidTargetReceiver: "Приймач LANVid (IP:Порт)",
        .publicLANVidScanButton: "Знайти приймачі LANVid",
        .publicLANVidActiveClientsFormat: "Підключено приймачів: %d",
        .publicLANVidCopyURLButton: "Копіювати LANVid URL",
        .publicLANVidBadgeLiveFormat: "LANVID ПУБЛІЧНИЙ · %@",
        .publicLANVidBadgeOff: "LANVID ПУБЛІЧНИЙ · ВИМК",

        .panelZoomTitle: "Зум",
        .cameraOpticalZoomLabel: "Зум камери",
        .zoomOpticalTag: "Оптика",
        .zoomCropTag: "Кроп",
        .zoomScrollHint: "Колесо / трекпад — зум",
        .cropStatusFullFrame: "Повний кадр (без кадрування)",
        .cropStatusActive: "Кадрування активне",
        .cropResetButton: "Скинути кадрування",
        .cropZoomInButton: "Збільшити (+)",
        .cropZoomOutButton: "Зменшити (−)",
        .minimapTitle: "Міні-карта повного кадра",
        .minimapSnapCornerTopLeading: "Верхній лівий кут",
        .minimapSnapCornerTopTrailing: "Верхній правий кут",
        .minimapSnapCornerBottomLeading: "Нижній лівий кут",
        .minimapSnapCornerBottomTrailing: "Нижній правий кут",

        .panelSaveTitle: "Збереження",
        .saveDestinationLabel: "Місце збереження",
        .saveDestinationMacFolder: "Папка на Mac",
        .saveDestinationIPhonePhotos: "Галерея «Фото» на iPhone",
        .saveCustomFileNameLabel: "Ім’я файлу",
        .saveCustomFileNamePlaceholder: "StudioTake",
        .saveFolderLabel: "Save Folder",
        .saveChooseFolderButton: "Обрати папку…",
        .saveCompactH264AACToggle: "Компактний H.264 + MPEG-4 AAC 160 кбіт/с",
        .saveSeparateSourceStemsToggle: "Зберігати окремі вихідні доріжки (48 кГц / 24 біт)",
        .saveKeepFullFrameWhenCroppedToggle: "Залишити та експортувати повний кадр окремо",

        .recordStartButton: "REC",
        .recordPauseButton: "Пауза",
        .recordResumeButton: "Продовжити",
        .recordStopButton: "Зупинити",
        .recordCancelButton: "Скасувати",
        .recordCancelConfirmTitle: "Скасувати поточний дубль?",
        .recordCancelConfirmMessage: "Тимчасові файли цього дубля буде остаточно видалено.",
        .recordCancelConfirmDestructive: "Видалити дубль",
        .recordKeepRecordingButton: "Продовжити зйомку",
        .lifecycleIdle: "Готово",
        .lifecyclePreparing: "Підготовка до запису…",
        .lifecycleRecording: "Запис",
        .lifecyclePaused: "Пауза",
        .lifecycleFinalizingTransfer: "Передача оригіналу відео…",
        .lifecycleProcessingAudioAndMuxing: "Обробка звуку та збирання MOV…",

        .mixerPanelTitle: "Аудіомікшер",
        .remoteMixerTitle: "Дистанційний мікшер Mac",
        .mixerAddSourceButton: "Додати джерело",
        .mixerRemoveSourceTooltip: "Видалити джерело",
        .mixerDeviceLabel: "Аудіопристрій",
        .mixerInputChannelLabel: "Вхідний канал",
        .mixerMonoInputsGroup: "Моновходи",
        .mixerStereoPairsGroup: "Стереопари з перекриттям",
        .mixerIPhoneMicrophoneName: "Мікрофон iPhone",
        .mixerVolumeLabel: "Гучність",
        .mixerPanLabel: "Панорама",
        .mixerBalanceLabel: "Баланс",
        .mixerCenterResetButton: "У центр",
        .mixerDelayMsLabel: "Затримка (мс)",
        .mixerMuteButton: "Mute",
        .mixerSoloButton: "Solo",
        .mixerKeepSpeechToggle: "Залишити мовлення",
        .mixerLiveMonitoringToggle: "Моніторинг звуку",
        .mixerMonitoringOutputDeviceLabel: "Пристрій виводу на Mac",
        .mixerMasterStereoOutTitle: "Stereo Out",
        .mixerMasterSampleRateLabel: "Частота дискретизації",
        .sampleRate44_1kHz: "44,1 кГц",
        .sampleRate48kHz: "48 кГц",
        .mixerMasterOutputFormatLabel: "Вихідний формат",
        .audioFormatAAC160k: "MPEG-4 AAC 160 кбіт/с",
        .audioFormatPCM16: "PCM 16 біт",
        .audioFormatPCM24: "PCM 24 біт",

        .metronomeTitle: "Метроном",
        .metronomeToggleOn: "Метроном увімкнено",
        .metronomeToggleOff: "Метроном вимкнено",
        .metronomeTempoInputLabel: "Темп (1–999 BPM)",
        .metronomePressEnterHint: "Натисніть Enter для застосування",
        .metronomeActiveTempoFormat: "Діючий темп: %d BPM",
        .metronomeBeatsPerBarLabel: "Частки",
        .metronomeAccentsLabel: "Акценти часток",
        .metronomeResetAllAccentsButton: "Скинути всі акценти",
        .metronomeSoundLabel: "Звук кліку",
        .metronomeVolumeLabel: "Гучність кліку",
        .metronomeRecordInMasterMixToggle: "Записувати клік у майстер-мікс",
        .metronomeSoundWood: "Дерев’яний",
        .metronomeSoundDigital: "Цифровий",
        .metronomeSoundSoft: "М’який",
        .metronomeSoundSharp: "Різкий",
        .metronomeSoundThin: "Тонкий клік",
        .metronomeSoundWide: "Широкий клік",
        .metronomeSoundKick: "Бочка",
        .metronomeSoundSnare: "Малий барабан",
        .metronomeSoundHiHat: "Хай-хет",

        .setupsMenuTitle: "Сетапи зйомки",
        .setupCreateNewButton: "Зберегти новий сетап…",
        .setupUpdateCurrentButton: "Оновити активний сетап",
        .setupDeleteButton: "Видалити сетап",
        .setupNamePlaceholder: "Назва сетапу",
        .ghostFrameSubmenuTitle: "Привид кадра (еталон)",
        .ghostFrameCaptureReferenceButton: "Захопити еталонний кадр",
        .ghostFrameShowOverlayToggle: "Показувати «привид кадра»",
        .ghostFrameOpacityLabel: "Прозорість привида кадра",
        .ghostFrameClearReferenceButton: "Очистити еталонний кадр",

        .latestTakeCardTitle: "Останній дубль",
        .latestTakeMeasuredBitrateFormat: "Середній бітрейт відео: %.2f Мбіт/с",
        .takeOpenFileButton: "Відкрити",
        .takeShowInFinderButton: "Показати у Finder",
        .takeOpenInEditorButton: "У редактор",
        .recentTakesTitle: "Нещодавні дублі",
        .takeMoveToTrashButton: "Перемістити у смітник",
        .takeMoveToTrashConfirmTitle: "Перемістити дубль у смітник?",
        .takeMoveToTrashConfirmMessage: "Вибраний відеофайл буде переміщено до смітника.",
        .incompleteTakesJournalTitle: "Журнал незавершених дублів",
        .incompleteTakeStatusInterrupted: "Перервано",
        .incompleteTakeStatusRetrying: "Повторне збереження…",
        .incompleteTakeStatusDeferred: "Відкладено",
        .incompleteTakeStatusFailedFormat: "Помилка: %@",
        .incompleteTakeRetryButton: "Повторити збереження",
        .incompleteTakeDeferButton: "Відкласти",
        .incompleteTakeDeleteButton: "Видалити незавершений дубль",
        .incompleteTakeDeleteConfirmTitle: "Видалити незавершений дубль?",
        .incompleteTakeDeleteConfirmMessage: "Часткові файли цього незавершеного дубля буде остаточно видалено.",
        .importVideoFromIPhonePhotosButton: "Отримати відео з iPhone / «Фото»…",
        .sendPhotosVideoToMacEditorButton: "Надіслати відео з «Фото» у редактор Mac",
        .diskSpaceLowWarningFormat: "Мало вільного місця на диску: залишилося %@.",
        .diskSpaceCriticalErrorFormat: "Недостатньо вільного місця (%@). Запис зупинено.",

        .nleEditorWindowTitle: "Редактор дублів",
        .nlePlayButton: "Відтворити",
        .nlePauseButton: "Пауза",
        .nleSetInPointButton: "Точка входу (I)",
        .nleSetOutPointButton: "Точка виходу (O)",
        .nleTrimStartButton: "Обрізати початок",
        .nleTrimEndButton: "Обрізати кінець",
        .nleCutMiddleRippleButton: "Вирізати середину зі склейкою",
        .nleUndoCutButton: "Скасувати вирізання",
        .nleRevertToOriginalButton: "Повернути до оригіналу",
        .nleExportMOVButton: "Експортувати в MOV…",
        .nleVideoTrackTitle: "Відеодоріжка",
        .nleAudioTracksSectionTitle: "Аудіодоріжки та ефекти Audio Units",
        .nleAddAudioUnitEffectButton: "Додати ефект Audio Unit",
        .nleRemoveEffectButton: "Видалити ефект",
        .nleConfigureEffectParametersButton: "Параметри",
        .nleNoEffectsPlaceholder: "Ефекти Audio Units не додані",

        .statusReconnectingToPeer: "З’єднання втрачено — повторне підключення до довіреної пари…",
        .statusTransferResumingFormat: "Відновлення передачі з позиції %@…",
        .errorTransferIntegrityFailed: "Помилка перевірки цілісності файлу (розбіжність SHA-256).",
        .errorNetworkDisconnected: "Пристрій відключився від локальної мережі.",
        .errorCameraUnavailable: "Вибрана камера зараз недоступна."
    ]

    // MARK: - Complete Russian Catalog (Русский)

    public static let russianCatalog: [L10nKey: String] = [
        .appTitleMac: "iPhone Studio",
        .appTitleIOS: "iPhone Studio Camera",
        .languageMenuTitle: "Язык",
        .settingsTitle: "Настройки",
        .closeButton: "Закрыть",
        .cancelButton: "Отмена",
        .confirmButton: "Подтвердить",
        .saveButton: "Сохранить",
        .deleteButton: "Удалить",
        .retryButton: "Повторить",
        .dismissButton: "Закрыть",
        .doneButton: "Готово",
        .enabledLabel: "Вкл.",
        .disabledLabel: "Выкл.",

        .toolbarLanguage: "Язык",
        .toolbarSetups: "Сетапы",
        .toolbarTakes: "Дубли",
        .toolbarMetronome: "Метроном",
        .toolbarVideoSource: "Источник видео",
        .toolbarShowInspector: "Показать инспектор",
        .toolbarHideInspector: "Скрыть инспектор",
        .monitorEnterFullScreen: "Полный экран",
        .monitorExitFullScreen: "Выйти из полного экрана",
        .inspectorTabCamera: "Camera",
        .inspectorTabMixer: "Mixer",

        .sourceRemoteIPhone: "Камера iPhone",
        .sourceMacBuiltInFaceTime: "Встроенная FaceTime HD Camera",
        .sourceMacExternalCamera: "Внешняя камера Mac",
        .connectionStateDisconnected: "Отключено",
        .connectionStateDiscovering: "Поиск в локальной сети…",
        .connectionStatePairing: "Сопряжение…",
        .connectionStateConnected: "Подключено",
        .connectionConnectedToFormat: "Подключено к %@",
        .connectionRouteWiFi: "Wi-Fi",
        .connectionRouteWired: "Проводная сеть",
        .deviceDisplayNameLabel: "Отображаемое имя iPhone",
        .deviceDisplayNamePlaceholder: "Студийный iPhone",
        .pairingEnterSixDigitCode: "Введите 6-значный код сопряжения",
        .pairingCodeOnIPhonePrompt: "Введите 6-значный код, показанный на экране iPhone Studio Camera.",
        .pairingConfirmSheetTitle: "Сопряжение с Mac",
        .pairingConfirmCodeMessageFormat: "Код подтверждения: %@",
        .pairingSubmitCodeButton: "Сопрячь устройство",
        .pairingTrustedMacLabel: "Доверенный Mac подключён",
        .pairingManualReconnectButton: "Переподключить",
        .pairingDisconnectFromMacButton: "Отключить Mac",
        .pairingResetUnpairButton: "Сбросить сопряжение",
        .pairingRejectedError: "Ошибка сопряжения: неверный код или недоверенное устройство.",

        .lensUltraWide0_5x: "Сверхширокоугольная 0,5×",
        .lensWide1x: "Основная камера 1×",
        .lensTelephoto2x: "Телеобъектив 2×",
        .lensTelephoto3x: "Телеобъектив 3×",
        .lensTelephoto5x: "Телеобъектив 5×",
        .lensFront: "Фронтальная камера",
        .lensMacCamera: "Камера Mac",
        .lensCustomFormat: "Объектив %@",

        .panelCaptureTitle: "Съёмка",
        .capturePhysicalLens: "Объектив",
        .captureOrientation: "Ориентация",
        .orientationLandscape: "Горизонтальная",
        .orientationPortrait: "Вертикальная",
        .captureResolution: "Разрешение",
        .resolution480p: "480p",
        .resolution720p: "720p HD",
        .resolution1080p: "Full HD (1080p)",
        .resolution1440p: "2K / 1440p",
        .resolution2160p: "4K (2160p)",
        .captureFrameRate: "Частота кадров",
        .fpsFormat: "%d кадр/с",
        .captureVideoCodec: "Видеокодек",
        .codecH264: "H.264",
        .codecH264Compatible: "H.264 (режим совместимости)",
        .codecHEVC: "HEVC (H.265)",
        .captureTargetBitrate: "Целевой битрейт",
        .bitrateMbpsFormat: "%d Мбит/с",
        .sdrRec709PipelineBadge: "SDR Rec.709",
        .captureAutoRotateToggle: "Автоповорот с iPhone",

        .panelPreviewTitle: "Предпросмотр",
        .previewPresetLabel: "Качество предпросмотра",
        .previewMatchRecordingQualityToggle: "Как у записи (разрешение, битрейт и FPS)",
        .previewLatencyLabel: "Задержка (буфер)",
        .previewLatencyModeAuto: "Авто",
        .previewLatencyModeManual: "Вручную",
        .previewLatencyMsFormat: "%d мс",
        .previewManualLatencyWarningFormat: "Замало затримки (%d мс) для стабільних %d fps — збільште до ~%d мс або увімкніть Auto",
        .mixerRefreshDevicesButton: "Обновить аудиоустройства",
        .previewPreset480Light: "480p Light",
        .previewPreset720Smooth: "720p Smooth",
        .previewPreset1080Detailed: "1080p Detailed",
        .previewPreset1440_2K: "1440p 2K",
        .previewPreset2160_4K: "2160p 4K",
        .previewAdaptiveDowngradeNoticeFormat: "Автоматически снижено до %@ из-за нехватки пропускной способности",
        .previewTransportLANVidPrivate: "Закрытый LANVid",
        .previewTransportJPEGFallback: "Резервный JPEG",
        .previewTransportLocalDirect: "Локальная камера",
        .previewActualResolution: "Фактическое разрешение",
        .previewActualFPS: "Фактический FPS",
        .previewNetworkBitrate: "Сетевой битрейт",
        .previewBitrateUnavailable: "Недоступно",
        .previewMeasuredBitrateMbpsFormat: "%.2f Мбит/с",
        .previewDroppedStaleFrames: "Отброшено устаревших кадров",
        .publicLANVidBroadcastTitle: "Публичная LANVid-трансляция",
        .publicLANVidBroadcastToggle: "Включить публичный LANVid-поток",
        .publicLANVidBroadcastQuality: "Качество трансляции",
        .publicLANVidTargetReceiver: "Приёмник LANVid (IP:Порт)",
        .publicLANVidScanButton: "Найти приёмники LANVid",
        .publicLANVidActiveClientsFormat: "Подключено приёмников: %d",
        .publicLANVidCopyURLButton: "Скопировать LANVid URL",
        .publicLANVidBadgeLiveFormat: "LANVID ПУБЛИЧНЫЙ · %@",
        .publicLANVidBadgeOff: "LANVID ПУБЛИЧНЫЙ · ВЫКЛ",

        .panelZoomTitle: "Зум",
        .cameraOpticalZoomLabel: "Зум камеры",
        .zoomOpticalTag: "Оптика",
        .zoomCropTag: "Кроп",
        .zoomScrollHint: "Колесо / трекпад — зум",
        .cropStatusFullFrame: "Полный кадр (без кадрирования)",
        .cropStatusActive: "Кадрирование активно",
        .cropResetButton: "Сбросить кадрирование",
        .cropZoomInButton: "Увеличить (+)",
        .cropZoomOutButton: "Уменьшить (−)",
        .minimapTitle: "Мини-карта полного кадра",
        .minimapSnapCornerTopLeading: "Верхний левый угол",
        .minimapSnapCornerTopTrailing: "Верхний правый угол",
        .minimapSnapCornerBottomLeading: "Нижний левый угол",
        .minimapSnapCornerBottomTrailing: "Нижний правый угол",

        .panelSaveTitle: "Сохранение",
        .saveDestinationLabel: "Назначение",
        .saveDestinationMacFolder: "Папка на Mac",
        .saveDestinationIPhonePhotos: "Галерея «Фото» на iPhone",
        .saveCustomFileNameLabel: "Имя файла",
        .saveCustomFileNamePlaceholder: "StudioTake",
        .saveFolderLabel: "Save Folder",
        .saveChooseFolderButton: "Выбрать папку…",
        .saveCompactH264AACToggle: "Компактный H.264 + MPEG-4 AAC 160 кбит/с",
        .saveSeparateSourceStemsToggle: "Сохранять отдельные исходные дорожки (48 кГц / 24 бит)",
        .saveKeepFullFrameWhenCroppedToggle: "Оставить и экспортировать полный кадр отдельно",

        .recordStartButton: "REC",
        .recordPauseButton: "Пауза",
        .recordResumeButton: "Продолжить",
        .recordStopButton: "Остановить",
        .recordCancelButton: "Отмена",
        .recordCancelConfirmTitle: "Отменить текущий дубль?",
        .recordCancelConfirmMessage: "Временные файлы этого дубля будут безвозвратно удалены.",
        .recordCancelConfirmDestructive: "Удалить дубль",
        .recordKeepRecordingButton: "Продолжить запись",
        .lifecycleIdle: "Готово",
        .lifecyclePreparing: "Подготовка к записи…",
        .lifecycleRecording: "Запись",
        .lifecyclePaused: "Пауза",
        .lifecycleFinalizingTransfer: "Получение оригинала видео…",
        .lifecycleProcessingAudioAndMuxing: "Обработка звука и сборка MOV…",

        .mixerPanelTitle: "Аудиомикшер",
        .remoteMixerTitle: "Удалённый микшер Mac",
        .mixerAddSourceButton: "Добавить источник",
        .mixerRemoveSourceTooltip: "Удалить источник",
        .mixerDeviceLabel: "Аудиоустройство",
        .mixerInputChannelLabel: "Входной канал",
        .mixerMonoInputsGroup: "Моновходы",
        .mixerStereoPairsGroup: "Стереопары с перекрытием",
        .mixerIPhoneMicrophoneName: "Микрофон iPhone",
        .mixerVolumeLabel: "Громкость",
        .mixerPanLabel: "Панорама",
        .mixerBalanceLabel: "Баланс",
        .mixerCenterResetButton: "В центр",
        .mixerDelayMsLabel: "Задержка (мс)",
        .mixerMuteButton: "Mute",
        .mixerSoloButton: "Solo",
        .mixerKeepSpeechToggle: "Оставить речь",
        .mixerLiveMonitoringToggle: "Мониторинг звука",
        .mixerMonitoringOutputDeviceLabel: "Устройство вывода на Mac",
        .mixerMasterStereoOutTitle: "Stereo Out",
        .mixerMasterSampleRateLabel: "Частота дискретизации",
        .sampleRate44_1kHz: "44,1 кГц",
        .sampleRate48kHz: "48 кГц",
        .mixerMasterOutputFormatLabel: "Выходной формат",
        .audioFormatAAC160k: "MPEG-4 AAC 160 кбит/с",
        .audioFormatPCM16: "PCM 16 бит",
        .audioFormatPCM24: "PCM 24 бит",

        .metronomeTitle: "Метроном",
        .metronomeToggleOn: "Метроном включён",
        .metronomeToggleOff: "Метроном выключен",
        .metronomeTempoInputLabel: "Темп (1–999 BPM)",
        .metronomePressEnterHint: "Нажмите Enter для применения",
        .metronomeActiveTempoFormat: "Действующий темп: %d BPM",
        .metronomeBeatsPerBarLabel: "Доли",
        .metronomeAccentsLabel: "Акценты долей",
        .metronomeResetAllAccentsButton: "Сбросить все акценты",
        .metronomeSoundLabel: "Звук клика",
        .metronomeVolumeLabel: "Громкость клика",
        .metronomeRecordInMasterMixToggle: "Записывать клик в мастер-микс",
        .metronomeSoundWood: "Деревянный",
        .metronomeSoundDigital: "Цифровой",
        .metronomeSoundSoft: "Мягкий",
        .metronomeSoundSharp: "Резкий",
        .metronomeSoundThin: "Тонкий клик",
        .metronomeSoundWide: "Широкий клик",
        .metronomeSoundKick: "Бочка",
        .metronomeSoundSnare: "Малый барабан",
        .metronomeSoundHiHat: "Хай-хэт",

        .setupsMenuTitle: "Сетапы съёмки",
        .setupCreateNewButton: "Сохранить новый сетап…",
        .setupUpdateCurrentButton: "Обновить активный сетап",
        .setupDeleteButton: "Удалить сетап",
        .setupNamePlaceholder: "Название сетапа",
        .ghostFrameSubmenuTitle: "Призрак кадра (эталон)",
        .ghostFrameCaptureReferenceButton: "Захватить эталонный кадр",
        .ghostFrameShowOverlayToggle: "Показывать «призрак кадра»",
        .ghostFrameOpacityLabel: "Прозрачность призрака кадра",
        .ghostFrameClearReferenceButton: "Очистить эталонный кадр",

        .latestTakeCardTitle: "Последний дубль",
        .latestTakeMeasuredBitrateFormat: "Средний битрейт видео: %.2f Мбит/с",
        .takeOpenFileButton: "Открыть",
        .takeShowInFinderButton: "Показать в Finder",
        .takeOpenInEditorButton: "В редактор",
        .recentTakesTitle: "Недавние дубли",
        .takeMoveToTrashButton: "Удалить в корзину",
        .takeMoveToTrashConfirmTitle: "Удалить дубль в корзину?",
        .takeMoveToTrashConfirmMessage: "Выбранный видеофайл будет перемещён в корзину.",
        .incompleteTakesJournalTitle: "Журнал незавершённых дублей",
        .incompleteTakeStatusInterrupted: "Прерван",
        .incompleteTakeStatusRetrying: "Повтор сохранения…",
        .incompleteTakeStatusDeferred: "Отложен",
        .incompleteTakeStatusFailedFormat: "Ошибка: %@",
        .incompleteTakeRetryButton: "Повторить сохранение",
        .incompleteTakeDeferButton: "Отложить",
        .incompleteTakeDeleteButton: "Удалить незавершённый дубль",
        .incompleteTakeDeleteConfirmTitle: "Удалить незавершённый дубль?",
        .incompleteTakeDeleteConfirmMessage: "Частичные файлы этого незавершённого дубля будут удалены.",
        .importVideoFromIPhonePhotosButton: "Получить видео с iPhone / «Фото»…",
        .sendPhotosVideoToMacEditorButton: "Отправить видео из «Фото» в редактор Mac",
        .diskSpaceLowWarningFormat: "Мало свободного места на диске: осталось %@.",
        .diskSpaceCriticalErrorFormat: "Недостаточно свободного места (%@). Запись остановлена.",

        .nleEditorWindowTitle: "Редактор дублей",
        .nlePlayButton: "Воспроизвести",
        .nlePauseButton: "Пауза",
        .nleSetInPointButton: "Точка входа (I)",
        .nleSetOutPointButton: "Точка выхода (O)",
        .nleTrimStartButton: "Обрезать начало",
        .nleTrimEndButton: "Обрезать конец",
        .nleCutMiddleRippleButton: "Вырезать середину со склейкой",
        .nleUndoCutButton: "Отменить вырезание",
        .nleRevertToOriginalButton: "Вернуть к исходнику",
        .nleExportMOVButton: "Экспорт в MOV…",
        .nleVideoTrackTitle: "Видеодорожка",
        .nleAudioTracksSectionTitle: "Аудиодорожки и эффекты Audio Units",
        .nleAddAudioUnitEffectButton: "Добавить эффект Audio Unit",
        .nleRemoveEffectButton: "Удалить эффект",
        .nleConfigureEffectParametersButton: "Параметры",
        .nleNoEffectsPlaceholder: "Эффекты Audio Units не добавлены",

        .statusReconnectingToPeer: "Соединение прервано — переподключение к доверенной паре…",
        .statusTransferResumingFormat: "Возобновление передачи с позиции %@…",
        .errorTransferIntegrityFailed: "Ошибка проверки целостности файла (несовпадение SHA-256).",
        .errorNetworkDisconnected: "Устройство отключилось от локальной сети.",
        .errorCameraUnavailable: "Выбранная камера сейчас недоступна."
    ]
}

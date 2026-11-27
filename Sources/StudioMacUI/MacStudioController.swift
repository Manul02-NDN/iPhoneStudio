#if os(macOS)
import Foundation
import Observation
import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import QuartzCore
import VideoToolbox
import CryptoKit
import ImageIO
import Network
import UniformTypeIdentifiers
import StudioCore
import StudioLANVid
import StudioMedia

// MARK: - Supporting UI State Models

public enum InspectorTabSelection: String, CaseIterable, Identifiable, Sendable {
    case camera
    case mixer

    public var id: String { rawValue }
}

public struct StudioStatusBanner: Identifiable, Equatable {
    public enum Severity: Equatable, Sendable {
        case info
        case warning
        case error
    }

    public let id = UUID()
    public var severity: Severity
    public var message: String
    public var canRetry: Bool
    public var retryActionTag: RetryActionTag?

    public enum RetryActionTag: Equatable, Sendable {
        case reconnectPeer
        case retryIncompleteTake(UUID)
        case refreshCameraDevices
    }

    public init(
        severity: Severity,
        message: String,
        canRetry: Bool = false,
        retryActionTag: RetryActionTag? = nil
    ) {
        self.severity = severity
        self.message = message
        self.canRetry = canRetry
        self.retryActionTag = retryActionTag
    }
}

// MARK: - Main macOS Studio Controller (`MacStudioController`)

@MainActor
@Observable
public final class MacStudioController {
    public static let macDeviceIDDefaultsKey = "studio.mac.deviceID"
    public static let minimapCornerDefaultsKey = "studio.mac.minimapCorner"
    public static let minimapWidthDefaultsKey = "studio.mac.minimapWidth"
    public static let saveFolderPathDefaultsKey = "studio.mac.saveFolderPath"
    public static let saveFolderBookmarkDefaultsKey = "studio.mac.saveFolderBookmark"

    public static let shared = MacStudioController()

    // Core Services & Engines
    public let userDefaults: UserDefaults
    public let l10n: LocalizationManager
    public let storageDirectoryURL: URL
    public let setupStore: SetupStore
    public let takesStore: TakesStore
    public let incompleteJournal: IncompleteTakesJournal
    public let trustStore: PairingTrustStore
    public let peerNode: StudioPeerNode
    public let bonjourDiscovery: BonjourDiscoveryService
    public let diskSpaceMonitor: DiskSpaceMonitor

    public let cameraCaptureManager: CameraCaptureManager
    public let metronomeEngine: StudioMetronomeEngine
    public let mixerEngine: StudioAudioMixerEngine
    public let cropKeyframeRecorder = CropKeyframeRecorder()
    public let takeAssembler = TakeAssembler()
    public let photosMediaService = PhotosMediaService()

    private let enableHardwareCapture: Bool
    private let enableNetworkServices: Bool

    // Paired Remote LANVid Runtime
    public private(set) var lanvidReceiver: LANVidReceiverEngine?
    public private(set) var lanvidReceiverRelay: LANVidReceiverLocalRelay?
    public private(set) var previewDecoder: LANVidPreviewVideoDecoder?
    private var lanvidRelayWatchdogTask: Task<Void, Never>?
    private var liveDiagnosticsTask: Task<Void, Never>?
    private var lastMonitorFrameSnapshotSeconds: Double = -100.0
    private let diagnosticsWriteQueue = DispatchQueue(
        label: "com.pashamac.iphonestudio.mac.diagnostics",
        qos: .utility
    )

    // Window & Layout State
    public var isInspectorVisible: Bool = true
    public var selectedInspectorTab: InspectorTabSelection = .camera
    public var isMonitorFullScreen: Bool = false
    public var isShowingTakesPopover: Bool = false
    public var isShowingMetronomePopover: Bool = false

    // Sources & Connection State
    public private(set) var macDeviceID: String
    public private(set) var discoveredIPhonePeers: [DiscoveredStudioPeer] = []
    public private(set) var localMacCameraSources: [VideoSourceDescriptor] = []
    public private(set) var peerConnectionStatus: StudioPeerNode.ConnectionStatus = .disconnected
    public private(set) var selectedSourceID: String = ""
    public private(set) var isRemoteIPhoneSelected: Bool = false

    // 6-Digit PIN Pairing Sheet State
    public var isShowingPINPairingSheet: Bool = false
    public var pendingPairingPeer: DiscoveredStudioPeer?
    public var pinInputText: String = ""
    public private(set) var isPairingInFlight: Bool = false
    public private(set) var pairingErrorMessage: String?

    // Camera, Preview, Crop & Save State
    public private(set) var capabilityMatrix: CameraCapabilityMatrix
    public private(set) var captureParameters: CaptureParameters
    public private(set) var previewPreset: PreviewPreset = .p1080Detailed
    public private(set) var previewMatchesRecordingQuality: Bool = false
    public private(set) var previewLatencyConfig: PreviewLatencyConfig = PreviewLatencyConfig()
    public private(set) var manualLatencyWarningMessage: String? = nil
    public private(set) var previewTelemetry: PreviewTelemetry = PreviewTelemetry(
        transportMode: .localCameraDirect,
        requestedPreset: .p1080Detailed,
        effectivePreset: .p1080Detailed,
        actualWidth: 1920,
        actualHeight: 1080,
        actualFPS: 0
    )
    public private(set) var remotePublicLANVidConfig = PublicLANVidBroadcastConfig()
    public private(set) var cropRect: NormalizedCropRect = .fullFrame
    public private(set) var minimapLayout: MinimapLayoutState
    public var minimapDragPreviewCorner: MinimapCorner?
    public private(set) var saveOptions: RecordingSaveOptions

    // Live Video Frame & Ghost Frame State
    public let monitorRenderBridge = MacMonitorRenderBridge()
    public private(set) var currentFullFrameCGImage: CGImage?
    public private(set) var currentCroppedMonitorCGImage: CGImage?
    public private(set) var activeGhostFrameCGImage: CGImage?
    private var latestPreviewPixelBuffer: CVPixelBuffer?

    // Audio Mixer & Metronome State
    public private(set) var mixerState: MixerState
    public private(set) var latestMeterFrame = MixerLevelMeterFrame()
    public private(set) var metronomeConfig: MetronomeConfiguration

    /// Draft text bound directly to the BPM `TextField`. Editing this NEVER mutates `metronomeConfig.activeBPM`
    /// until `commitMetronomeBPMOnEnter()` is invoked on `Enter` / `Return`!
    public var metronomeBPMDraftText: String {
        get { metronomeConfig.pendingBPMText }
        set { metronomeConfig.pendingBPMText = newValue }
    }

    // Setups, Takes, Incomplete Journal & NLE State
    public private(set) var setups: [StudioSetup] = []
    public private(set) var activeSetupID: UUID?
    public var isShowingSaveSetupSheet: Bool = false
    public var newSetupNameDraft: String = ""
    public var renamingSetupID: UUID?
    public var setupPendingDeleteConfirmation: StudioSetup?

    public private(set) var lifecycleState: RecordingLifecycleState = .idle
    public private(set) var latestTake: CompletedTakeRecord?
    public private(set) var recentTakes: [CompletedTakeRecord] = []
    public private(set) var incompleteTakes: [IncompleteTakeEntry] = []

    public var isShowingCancelTakeConfirmation: Bool = false
    public var takePendingTrashConfirmation: CompletedTakeRecord?
    public var incompleteTakePendingDeleteConfirmation: IncompleteTakeEntry?

    public var activeBanner: StudioStatusBanner?
    public var activeNLEViewModel: StudioNLEViewModel?

    // Internal Timers, Render Context & Pending Take Context
    private final class MonitorFrameCoalescer: @unchecked Sendable {
        private let lock = NSLock()
        private var pendingFrameBox: (box: SendablePixelBufferBox, mode: PreviewTransportMode, timestampSeconds: Double)?
        private var isRenderingMonitorFrame: Bool = false

        func submit(
            _ box: SendablePixelBufferBox,
            mode: PreviewTransportMode,
            timestampSeconds: Double
        ) -> Bool {
            lock.withLock {
                pendingFrameBox = (box, mode, timestampSeconds)
                guard !isRenderingMonitorFrame else { return false }
                isRenderingMonitorFrame = true
                return true
            }
        }

        func takePending() -> (box: SendablePixelBufferBox, mode: PreviewTransportMode, timestampSeconds: Double)? {
            lock.withLock {
                let next = pendingFrameBox
                pendingFrameBox = nil
                if next == nil {
                    isRenderingMonitorFrame = false
                }
                return next
            }
        }

        func hasMoreOrComplete() -> Bool {
            lock.withLock {
                if pendingFrameBox != nil {
                    return true
                }
                isRenderingMonitorFrame = false
                return false
            }
        }
    }

    private final class LatestPeerEndpointsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var endpointsByPeerID: [String: NWEndpoint] = [:]

        func update(from peers: [DiscoveredStudioPeer]) {
            lock.withLock {
                var next: [String: NWEndpoint] = [:]
                for peer in peers {
                    if let endpoint = peer.preferredEndpoint ?? peer.allCandidateEndpoints.first {
                        next[peer.id] = endpoint
                    }
                }
                endpointsByPeerID = next
            }
        }

        func endpoint(for peerID: String) -> NWEndpoint? {
            lock.withLock { endpointsByPeerID[peerID] }
        }
    }

    private final class MonitorCGImageThrottleBox: @unchecked Sendable {
        private let lock = NSLock()
        private var lastSubmittedSeconds: Double = -100.0
        private var hasPublishedInitialCGImage: Bool = false

        func shouldGenerateCGImage(mode: PreviewTransportMode, at nowSeconds: Double) -> Bool {
            lock.withLock {
                if !hasPublishedInitialCGImage || mode != .lanvidPrivate {
                    lastSubmittedSeconds = nowSeconds
                    return true
                }
                if (nowSeconds - lastSubmittedSeconds) >= 0.50 {
                    lastSubmittedSeconds = nowSeconds
                    return true
                }
                return false
            }
        }

        func markPublished(at nowSeconds: Double) {
            lock.withLock {
                hasPublishedInitialCGImage = true
                lastSubmittedSeconds = nowSeconds
            }
        }

        func reset() {
            lock.withLock {
                hasPublishedInitialCGImage = false
                lastSubmittedSeconds = -100.0
            }
        }
    }

    private let renderCIContext: CIContext
    private let renderColorSpace: CGColorSpace
    private let frameRenderQueue = DispatchQueue(label: "com.pashamac.iphonestudio.mac.framerender", qos: .userInteractive)
    private let monitorFrameCoalescer = MonitorFrameCoalescer()
    private let monitorCGImageThrottleBox = MonitorCGImageThrottleBox()
    private let latestPeerEndpointsBox = LatestPeerEndpointsBox()
    private var localFrameTimestamps: [Double] = []
    private var lastZoomControlSentSeconds: Double = -100.0
    private var pendingZoomSendTask: Task<Void, Never>?
    private var lastCropControlSentSeconds: Double = -100.0
    private var pendingCropSendTask: Task<Void, Never>?
    private var lastRemoteMeterSentSeconds: Double = 0.0
    private var lastCGImagePublishSeconds: Double = 0.0
    private var lastLANVidTelemetryRefreshSeconds: Double = -100.0
    private var isApplyingRemoteSync: Bool = false
    private var isAutoConnectInFlight: Bool = false

    private var reconnectBackgroundTimer: Timer?
    private var clockSyncTimer: Timer?
    private var telemetryTimer: Timer?
    private var recordingElapsedTimer: Timer?
    private var activeLocalRawVideoURL: URL?
    private var recordingStartedWallTime: Double?
    private var accumulatedRecordingSecondsBeforePause: Double = 0.0

    private struct PendingRemoteTakeContext {
        var takeID: UUID
        var takeBaseName: String
        var captureParameters: CaptureParameters
        var cropKeyframes: [CropKeyframe]
        var saveOptions: RecordingSaveOptions
        var driftPPM: Double
    }
    private var pendingRemoteTake: PendingRemoteTakeContext?
    private var receivedRemoteBackupStemURL: URL?

    // MARK: - Initialization

    public init(
        userDefaults: UserDefaults = .standard,
        storageDirectoryURL: URL? = nil,
        defaultSaveFolderURL: URL? = nil,
        enableHardwareCapture: Bool = true,
        enableNetworkServices: Bool = true,
        diskSpaceMonitor: DiskSpaceMonitor = DiskSpaceMonitor()
    ) {
        self.userDefaults = userDefaults
        self.l10n = LocalizationManager(userDefaults: userDefaults)
        let storageDir = storageDirectoryURL ?? SetupStore.defaultApplicationSupportDirectory()
        try? FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
        self.storageDirectoryURL = storageDir
        self.enableHardwareCapture = enableHardwareCapture
        self.enableNetworkServices = enableNetworkServices
        self.diskSpaceMonitor = diskSpaceMonitor

        let cs = CGColorSpace(name: CGColorSpace.itur_709)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        self.renderColorSpace = cs
        self.renderCIContext = PixelBufferScaler.makeDefaultRec709CIContext(colorSpace: cs)

        // Persistent Mac deviceID
        let resolvedMacDeviceID: String
        if let savedDevID = userDefaults.string(forKey: Self.macDeviceIDDefaultsKey), !savedDevID.isEmpty {
            resolvedMacDeviceID = savedDevID
        } else {
            let generated = "mac-\(UUID().uuidString)"
            userDefaults.set(generated, forKey: Self.macDeviceIDDefaultsKey)
            resolvedMacDeviceID = generated
        }
        self.macDeviceID = resolvedMacDeviceID

        // Persistent Stores
        let setupStoreInst = SetupStore(directoryURL: storageDir)
        let takesStoreInst = TakesStore(directoryURL: storageDir)
        let incompleteJournalInst = IncompleteTakesJournal(directoryURL: storageDir)
        let trustStoreInst = PairingTrustStore(directoryURL: storageDir, enableSystemKeychain: false)
        self.setupStore = setupStoreInst
        self.takesStore = takesStoreInst
        self.incompleteJournal = incompleteJournalInst
        self.trustStore = trustStoreInst

        let inboxDir = storageDir.appendingPathComponent("IncomingTransfers", isDirectory: true)
        let hostName = Host.current().localizedName ?? "Mac Studio"
        let node = StudioPeerNode(
            deviceID: resolvedMacDeviceID,
            displayName: hostName,
            trustStore: trustStoreInst,
            incompleteJournal: incompleteJournalInst,
            destinationDirectoryURL: inboxDir
        )
        self.peerNode = node
        self.bonjourDiscovery = BonjourDiscoveryService()

        // Minimap persisted layout
        let savedCorner = userDefaults.string(forKey: Self.minimapCornerDefaultsKey)
            .flatMap(MinimapCorner.init(rawValue:)) ?? .bottomTrailing
        let savedWidth = userDefaults.object(forKey: Self.minimapWidthDefaultsKey) as? Double
            ?? MinimapLayoutState.defaultWidthPoints
        self.minimapLayout = MinimapLayoutState(pinnedCorner: savedCorner, widthPoints: savedWidth)

        // Save Folder persisted options
        let resolvedFolderPath: String
        let resolvedBookmark = userDefaults.data(forKey: Self.saveFolderBookmarkDefaultsKey)
        if let bookmark = resolvedBookmark,
           let bookmarkedURL = Self.resolveSecurityScopedFolderBookmark(bookmark) {
            resolvedFolderPath = bookmarkedURL.path
        } else if let defaultSaveFolderURL {
            resolvedFolderPath = defaultSaveFolderURL.path
        } else if let storedPath = userDefaults.string(forKey: Self.saveFolderPathDefaultsKey), !storedPath.isEmpty {
            resolvedFolderPath = storedPath
        } else {
            resolvedFolderPath = RecordingSaveOptions.defaultMoviesDirectoryPath()
        }
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: resolvedFolderPath, isDirectory: true),
            withIntermediateDirectories: true
        )
        self.saveOptions = RecordingSaveOptions(
            destination: .macFolder,
            customFileNamePrefix: "StudioTake",
            macSaveFolderPath: resolvedFolderPath,
            macSaveFolderBookmark: resolvedBookmark
        )

        // Media Engines
        let camMgr = CameraCaptureManager(initialPreset: .p1080Detailed)
        self.cameraCaptureManager = camMgr
        self.capabilityMatrix = camMgr.capabilityMatrix
        self.captureParameters = camMgr.captureParameters

        let metro = StudioMetronomeEngine()
        self.metronomeEngine = metro
        self.metronomeConfig = metro.configuration

        // Seed default mixer with 1 source so out-of-the-box mixer has an active strip ready
        let discoveredInputs = CoreAudioDeviceCatalog.discoverInputDevices(includeIPhoneMic: true)
        let discoveredOutputs = CoreAudioDeviceCatalog.discoverOutputDevices()
        let defaultDevice = discoveredInputs.first(where: { !$0.isIPhoneMicrophone }) ?? .defaultIPhoneMicrophone
        let defaultInput = defaultDevice.monoInputs.first ?? .mono(channelIndex1Based: 1, systemName: "Input 1")
        let initialStrip = MixerSourceChannel(
            deviceID: defaultDevice.id,
            deviceName: defaultDevice.name,
            inputSelection: defaultInput,
            volume: 1.0
        )
        let initialMixer = MixerState(
            sources: [initialStrip],
            masterVolume: 1.0,
            masterSampleRate: .hz48000,
            masterAudioFormat: .aac160k,
            monitoringEnabled: false,
            monitoringOutputDeviceID: discoveredOutputs.first?.id,
            availableInputDevices: discoveredInputs,
            availableOutputDevices: discoveredOutputs
        )
        let mixEng = StudioAudioMixerEngine(
            initialState: initialMixer,
            iPhoneJitterBuffer: node.liveAudioJitterBuffer,
            metronomeEngine: metro
        )
        self.mixerEngine = mixEng
        self.mixerState = mixEng.state

        // Hydrate persisted setups, takes, and incomplete journal
        self.setups = setupStore.setups
        self.activeSetupID = setupStore.activeSetupID
        self.latestTake = takesStore.latestTake
        self.recentTakes = takesStore.recentTakes
        self.incompleteTakes = incompleteJournal.entries

        // Discover local Mac cameras
        let macSources = camMgr.refreshAvailableCameras()
        self.localMacCameraSources = macSources
        if let firstMac = macSources.first {
            self.selectedSourceID = firstMac.id
            if enableHardwareCapture {
                self.capabilityMatrix = camMgr.selectMacCameraSource(sourceID: firstMac.id)
                self.captureParameters = camMgr.captureParameters
            }
        } else {
            self.selectedSourceID = "mac.facetime"
        }

        // Restore active setup Ghost Frame if saved
        if let active = setupStore.activeSetup {
            loadGhostFrameImageFromDisk(path: active.referenceGhostImagePath)
        }

        bindCallbacks()

        if enableHardwareCapture {
            if !macSources.isEmpty {
                camMgr.startSession()
            }
            try? mixEng.startLiveHardwareProcessing(enableHardwareAUHALCapture: true)
        }

        if enableNetworkServices {
            bonjourDiscovery.start()
            startReconnectBackgroundTimerIfNeeded()
            startLiveDiagnosticsMonitor()
        }
    }

    public func shutdown() {
        liveDiagnosticsTask?.cancel()
        liveDiagnosticsTask = nil
        reconnectBackgroundTimer?.invalidate()
        reconnectBackgroundTimer = nil
        clockSyncTimer?.invalidate()
        clockSyncTimer = nil
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = nil
        tearDownPairedLANVid()
        bonjourDiscovery.stop()
        peerNode.stopAll()
        cameraCaptureManager.stopSession()
        mixerEngine.stopLiveHardwareProcessing()
        activeNLEViewModel?.shutdown()
    }

    // MARK: - Localization Helpers (`EN` default, `UK`, `RU` persisted independently on Mac)

    public var currentLanguage: StudioLanguage {
        get { l10n.language }
        set { l10n.language = newValue }
    }

    public func setLanguage(_ language: StudioLanguage) {
        l10n.language = language
    }

    public func tr(_ key: L10nKey, _ args: CVarArg...) -> String {
        l10n.translate(key, in: l10n.language, arguments: args)
    }

    // MARK: - Computed Properties for UI Rules & Restrictions

    /// Section 9.10 strict rule: Minimap is visible ONLY when cropping is active (`cropRect.isCropped == true`).
    public var isMinimapVisible: Bool {
        cropRect.isCropped
    }

    public var activeSetup: StudioSetup? {
        guard let activeSetupID else { return nil }
        return setups.first(where: { $0.id == activeSetupID })
    }

    public var canModifyCaptureConfiguration: Bool {
        lifecycleState.canStartRecording
    }

    public var currentRecordingElapsedSeconds: Double {
        switch lifecycleState {
        case .recording(_, let sec), .paused(_, let sec):
            return sec
        default:
            return 0.0
        }
    }

    public var formattedRecordingTimer: String {
        let total = max(0.0, currentRecordingElapsedSeconds)
        let tenths = Int((total * 10.0).rounded(.down)) % 10
        let whole = Int(total.rounded(.down))
        let s = whole % 60
        let m = (whole / 60) % 60
        let h = whole / 3600
        return String(format: "%02d:%02d:%02d.%d", h, m, s, tenths)
    }

    public var recordingFormatSummaryString: String {
        let dims = captureParameters.outputDimensions
        let effCodec: VideoCodecOption = saveOptions.compactH264AACMode
            ? (captureParameters.codec == .h264Compatible ? .h264Compatible : .h264)
            : captureParameters.codec
        let effAudio: MasterAudioFormat = saveOptions.compactH264AACMode ? .aac160k : mixerState.masterAudioFormat
        return "\(dims.width)×\(dims.height) · \(tr(.fpsFormat, captureParameters.fps)) · \(effCodec.localizedName(using: l10n)) · \(tr(.bitrateMbpsFormat, captureParameters.targetBitrateMbps)) · \(mixerState.masterSampleRate.localizedName(using: l10n)) \(effAudio.localizedName(using: l10n))"
    }

    public var availableVideoSources: [VideoSourceDescriptor] {
        var result: [VideoSourceDescriptor] = []
        let (connectedID, connectedName): (String?, String?) = {
            if case .connected(let id, let name) = peerConnectionStatus { return (id, name) }
            return (nil, nil)
        }()

        for peer in discoveredIPhonePeers {
            let isConn = (connectedID == peer.id)
            let isTrusted = trustStore.isTrusted(deviceID: peer.id)
            var descriptor = peer.toVideoSourceDescriptor(isConnected: isConn, isPairedTrusted: isTrusted)
            if isConn, let connectedName, !connectedName.isEmpty {
                descriptor.displayName = connectedName
            }
            result.append(descriptor)
        }

        // Include active connected peer even if Bonjour browser hasn't emitted a fresh packet yet
        if case .connected(let peerID, let peerName) = peerConnectionStatus,
           !result.contains(where: { $0.id == peerID }) {
            result.append(
                VideoSourceDescriptor(
                    id: peerID,
                    kind: .remoteIPhone,
                    displayName: peerName,
                    isConnected: true,
                    isPairedTrusted: trustStore.isTrusted(deviceID: peerID)
                )
            )
        }

        if localMacCameraSources.isEmpty {
            result.append(
                VideoSourceDescriptor(
                    id: "mac.facetime",
                    kind: .macBuiltInFaceTime,
                    displayName: tr(.sourceMacBuiltInFaceTime),
                    isConnected: false,
                    isPairedTrusted: true
                )
            )
        } else {
            result.append(contentsOf: localMacCameraSources)
        }

        return result
    }

    public var activeSourceDescriptor: VideoSourceDescriptor? {
        availableVideoSources.first(where: { $0.id == selectedSourceID }) ?? availableVideoSources.first
    }

    public var availableLenses: [PhysicalLens] {
        let list = capabilityMatrix.lenses
        return list.isEmpty ? [.defaultMacPrimary] : list
    }

    public var activeLens: PhysicalLens {
        capabilityMatrix.capabilities(forLensID: captureParameters.lensID)?.lens
            ?? availableLenses.first
            ?? .defaultMacPrimary
    }

    public var availableResolutions: [CaptureResolution] {
        let list = capabilityMatrix.availableResolutions(forLensID: captureParameters.lensID)
        return list.isEmpty ? [.r720p, .r1080p] : list
    }

    public var availableFPSList: [Int] {
        let list = capabilityMatrix.availableFPS(forLensID: captureParameters.lensID, resolution: captureParameters.resolution)
        return list.isEmpty ? [30] : list
    }

    public var availableCodecs: [VideoCodecOption] {
        let all = capabilityMatrix.availableCodecs(forLensID: captureParameters.lensID)
        if saveOptions.compactH264AACMode {
            return all.filter { $0 != .hevc }
        }
        return all.isEmpty ? [.h264] : all
    }

    public var availableBitratesMbps: [Int] {
        BitrateTable.availableMbps(
            codec: captureParameters.codec,
            resolution: captureParameters.resolution,
            fps: captureParameters.fps
        )
    }

    public var allowedPreviewPresets: [PreviewPreset] {
        PreviewPreset.allowedPresets(cappedBy: captureParameters.resolution)
    }

    // MARK: - Internal Callback Wiring

    private func bindCallbacks() {
        peerNode.resolveLatestEndpointForPeer = { [weak endpointBox = latestPeerEndpointsBox, weak bonjour = bonjourDiscovery] peerID in
            if let cached = endpointBox?.endpoint(for: peerID) {
                return cached
            }
            if let peer = bonjour?.discoveredPeers.first(where: { $0.id == peerID }) {
                return peer.preferredEndpoint ?? peer.allCandidateEndpoints.first
            }
            return nil
        }

        bonjourDiscovery.onPeersChanged = { [weak self] peers in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredIPhonePeers = peers
                self.latestPeerEndpointsBox.update(from: peers)
                await self.attemptTrustedAutoConnectIfEligible(from: peers)
            }
        }

        cameraCaptureManager.onLocalPreviewFrame = { [weak self] boxedPB, pts in
            guard let self else { return }
            let nowSec = pts.isNumeric ? CMTimeGetSeconds(pts) : ClockSyncEngine.monotonicSeconds()
            self.ingestPreviewPixelBuffer(boxedPB, mode: .localCameraDirect, timestampSeconds: nowSec)
        }

        cameraCaptureManager.onActiveRecordingFrameTimestamp = { [weak self] recSeconds in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .recording(let takeID, _) = self.lifecycleState, !self.isRemoteIPhoneSelected {
                    self.lifecycleState = .recording(takeID: takeID, elapsedSeconds: recSeconds)
                }
            }
        }

        mixerEngine.onMeterFramePublished = { [weak self] meter in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.latestMeterFrame = meter
                let now = ClockSyncEngine.monotonicSeconds()
                if (now - self.lastRemoteMeterSentSeconds) >= 0.082,
                   let session = self.peerNode.activeSession {
                    self.lastRemoteMeterSentSeconds = now
                    session.sendControl(.mixerMeterFrame(meter))
                }
            }
        }

        mixerEngine.onMixerStateChanged = { [weak self] updatedState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.mixerState = updatedState
                if !self.isApplyingRemoteSync {
                    self.peerNode.activeSession?.sendControl(.updateMixerState(updatedState))
                }
            }
        }

        peerNode.onConnectionStatusChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.handlePeerConnectionStatusChanged(status)
            }
        }

        peerNode.onControlMessageReceived = { [weak self] envelope in
            Task { @MainActor [weak self] in
                self?.handleInboundControlEnvelope(envelope)
            }
        }

        peerNode.onCompletedFileReceived = { [weak self] offer, fileURL, sha256Hex in
            Task { @MainActor [weak self] in
                await self?.handleCompletedInboundFile(offer: offer, fileURL: fileURL, sha256Hex: sha256Hex)
            }
        }
    }

    // MARK: - Video Source Selection, Bonjour Pairing & LANVid Setup

    private func startReconnectBackgroundTimerIfNeeded() {
        guard enableNetworkServices else { return }
        reconnectBackgroundTimer?.invalidate()
        reconnectBackgroundTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.enableNetworkServices else { return }
                guard self.peerConnectionStatus == .disconnected else { return }
                self.bonjourDiscovery.refreshNow()
                await self.attemptTrustedAutoConnectIfEligible(from: self.discoveredIPhonePeers)
            }
        }
    }

    private func attemptTrustedAutoConnectIfEligible(from peers: [DiscoveredStudioPeer]) async {
        guard enableNetworkServices,
              peerConnectionStatus == .disconnected,
              canModifyCaptureConfiguration,
              !isPairingInFlight,
              !isShowingPINPairingSheet,
              !isAutoConnectInFlight,
              !peerNode.isAutoReconnectSuppressedByUser else {
            return
        }
        let trustedCandidates = peers.filter { trustStore.isTrusted(deviceID: $0.id) }
        let preferredTrusted = trustedCandidates.first(where: { $0.metadata.pairedMacHint == macDeviceID })
            ?? trustedCandidates.first
        if let trustedPeer = preferredTrusted {
            isAutoConnectInFlight = true
            defer { isAutoConnectInFlight = false }
            await connectToDiscoveredPeer(trustedPeer)
        }
    }

    public func refreshDevices() {
        let macSources = cameraCaptureManager.refreshAvailableCameras(
            preferredSourceID: isRemoteIPhoneSelected ? nil : selectedSourceID
        )
        localMacCameraSources = macSources
        mixerEngine.refreshHardwareDevices(includeIPhoneMic: true)
        mixerState = mixerEngine.state
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updateMixerState(mixerState))
        }
    }

    public func selectVideoSource(_ sourceID: String) {
        guard canModifyCaptureConfiguration else { return }

        if let peer = discoveredIPhonePeers.first(where: { $0.id == sourceID }) {
            Task {
                await connectToDiscoveredPeer(peer)
            }
            return
        }

        if case .connected(let connectedID, _) = peerConnectionStatus, connectedID == sourceID {
            selectedSourceID = connectedID
            isRemoteIPhoneSelected = true
            cameraCaptureManager.stopSession()
            return
        }

        // Switch to Local Mac Camera
        selectedSourceID = sourceID
        isRemoteIPhoneSelected = false
        monitorRenderBridge.clear()
        monitorCGImageThrottleBox.reset()
        lastCGImagePublishSeconds = 0
        if saveOptions.destination == .iPhonePhotos {
            var updatedSave = saveOptions
            updatedSave.destination = .macFolder
            saveOptions = updatedSave
        }

        if enableHardwareCapture {
            let matrix = cameraCaptureManager.selectMacCameraSource(sourceID: sourceID)
            capabilityMatrix = matrix
            captureParameters = cameraCaptureManager.captureParameters
        } else {
            _ = cameraCaptureManager.refreshAvailableCameras(preferredSourceID: sourceID)
            capabilityMatrix = cameraCaptureManager.capabilityMatrix
            captureParameters = capabilityMatrix.validatedParameters(captureParameters)
        }
        let clampedPreset = previewPreset.clamped(to: captureParameters.resolution)
        if clampedPreset != previewPreset {
            previewPreset = clampedPreset
        }
        let dims = captureParameters.outputDimensions
        previewTelemetry = PreviewTelemetry(
            transportMode: .localCameraDirect,
            requestedPreset: previewPreset,
            effectivePreset: previewPreset,
            actualWidth: dims.width,
            actualHeight: dims.height,
            actualFPS: 0
        )

        let isAvailableHardware = localMacCameraSources.contains(where: { $0.id == sourceID && $0.isConnected })
        if enableHardwareCapture && isAvailableHardware {
            cameraCaptureManager.startSession()
        } else if enableHardwareCapture && localMacCameraSources.isEmpty {
            activeBanner = StudioStatusBanner(
                severity: .warning,
                message: tr(.errorCameraUnavailable),
                canRetry: true,
                retryActionTag: .refreshCameraDevices
            )
        }
    }

    public func connectToDiscoveredPeer(_ peer: DiscoveredStudioPeer) async {
        peerNode.clearAutoReconnectSuppression()
        let candidates = peer.allCandidateEndpoints
        guard !candidates.isEmpty else { return }
        pairingErrorMessage = nil

        if trustStore.isTrusted(deviceID: peer.id) {
            var trustRejected = false
            for endpoint in candidates {
                do {
                    try await peerNode.connectTrustedPeer(endpoint: endpoint, peerDeviceID: peer.id)
                    return
                } catch let pairingErr as PairingError {
                    switch pairingErr {
                    case .untrustedPeer, .invalidPINOrAuthenticationFailed, .serverRejected:
                        trustRejected = true
                    case .malformedHandshakeFrame, .connectionClosedDuringHandshake:
                        continue
                    }
                    if trustRejected {
                        break
                    }
                } catch {
                    continue
                }
            }

            var reachedForPIN = false
            for endpoint in candidates {
                if (try? await peerNode.requestRemotePINDisplay(endpoint: endpoint)) != nil {
                    reachedForPIN = true
                    break
                }
            }
            if trustRejected || reachedForPIN {
                trustStore.removeTrustedPeer(deviceID: peer.id)
                pendingPairingPeer = peer
                pinInputText = ""
                isShowingPINPairingSheet = true
            } else if !isAutoConnectInFlight {
                activeBanner = StudioStatusBanner(
                    severity: .warning,
                    message: tr(.errorNetworkDisconnected),
                    canRetry: true,
                    retryActionTag: .reconnectPeer
                )
            }
        } else {
            for endpoint in candidates {
                if (try? await peerNode.requestRemotePINDisplay(endpoint: endpoint)) != nil {
                    break
                }
            }
            pendingPairingPeer = peer
            pinInputText = ""
            isShowingPINPairingSheet = true
        }
    }

    public func submitPairingPIN() async {
        guard let peer = pendingPairingPeer else { return }
        let candidates = peer.allCandidateEndpoints
        guard !candidates.isEmpty else { return }
        let cleanedPIN = pinInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanedPIN.count == 6, cleanedPIN.allSatisfy(\.isNumber) else {
            pairingErrorMessage = tr(.pairingRejectedError)
            return
        }

        isPairingInFlight = true
        pairingErrorMessage = nil
        defer { isPairingInFlight = false }

        for endpoint in candidates {
            do {
                try await peerNode.connectWithPIN(
                    endpoint: endpoint,
                    expectedPeerDeviceID: peer.id,
                    sixDigitPIN: cleanedPIN
                )
                isShowingPINPairingSheet = false
                pendingPairingPeer = nil
                pinInputText = ""
                return
            } catch let pairingErr as PairingError {
                switch pairingErr {
                case .invalidPINOrAuthenticationFailed, .serverRejected, .untrustedPeer:
                    break
                case .malformedHandshakeFrame, .connectionClosedDuringHandshake:
                    continue
                }
                break
            } catch {
                continue
            }
        }
        pairingErrorMessage = tr(.pairingRejectedError)
        activeBanner = StudioStatusBanner(
            severity: .error,
            message: tr(.pairingRejectedError),
            canRetry: false
        )
    }

    public func manualReconnect() async {
        peerNode.clearAutoReconnectSuppression()
        do {
            try await peerNode.manualReconnect()
            if activeBanner?.retryActionTag == .reconnectPeer {
                activeBanner = nil
            }
        } catch {
            let trustedCandidate = discoveredIPhonePeers.first(where: { trustStore.isTrusted(deviceID: $0.id) })
                ?? discoveredIPhonePeers.first
            if let candidate = trustedCandidate {
                await connectToDiscoveredPeer(candidate)
            } else {
                activeBanner = StudioStatusBanner(
                    severity: .error,
                    message: tr(.errorNetworkDisconnected),
                    canRetry: true,
                    retryActionTag: .reconnectPeer
                )
            }
        }
    }

    public func disconnectPeer() {
        tearDownPairedLANVid()
        peerNode.disconnectInitiatedByUser(reason: "Disconnected from Mac")
        peerConnectionStatus = .disconnected
        fallbackToMacCameraAfterDisconnect()
    }

    public func unpairPeer(deviceID: String? = nil) {
        tearDownPairedLANVid()
        peerNode.resetPairingAndUnpair(peerDeviceID: deviceID)
        peerConnectionStatus = .disconnected
        fallbackToMacCameraAfterDisconnect()
    }

    private func fallbackToMacCameraAfterDisconnect() {
        isRemoteIPhoneSelected = false
        if let firstMac = localMacCameraSources.first {
            selectVideoSource(firstMac.id)
        } else {
            selectedSourceID = "mac.facetime"
            capabilityMatrix = CameraCapabilityMatrix.defaultMacFaceTimeMatrix()
            captureParameters = capabilityMatrix.validatedParameters(captureParameters)
        }
    }

    private func handlePeerConnectionStatusChanged(_ status: StudioPeerNode.ConnectionStatus) {
        peerConnectionStatus = status
        incompleteTakes = incompleteJournal.entries

        switch status {
        case .connected(let peerID, _):
            selectedSourceID = peerID
            isRemoteIPhoneSelected = true
            cameraCaptureManager.stopSession()
            if activeBanner?.retryActionTag == .reconnectPeer {
                activeBanner = nil
            }
            setupPairedLANVidSessionAndNegotiate()

        case .disconnected:
            tearDownPairedLANVid()
            if isRemoteIPhoneSelected {
                activeBanner = StudioStatusBanner(
                    severity: .warning,
                    message: tr(.errorNetworkDisconnected),
                    canRetry: true,
                    retryActionTag: .reconnectPeer
                )
            }

        case .connecting, .awaitingPIN:
            break
        }
    }

    private func setupPairedLANVidSessionAndNegotiate() {
        tearDownPairedLANVid()
        guard let activeSession = peerNode.activeSession else { return }

        let clampedPreset = previewPreset.clamped(to: captureParameters.resolution)
        if clampedPreset != previewPreset {
            previewPreset = clampedPreset
        }

        let rx = LANVidReceiverEngine(
            requestedPreset: clampedPreset,
            adaptiveController: LANVidAdaptiveController(
                requestedPreset: clampedPreset,
                requiredCongestedSamples: 3
            ),
            autoAdaptiveQualityEnabled: false,
            latencyConfig: previewLatencyConfig
        )
        let decoder = LANVidPreviewVideoDecoder(receiverEngine: rx)

        let remoteAddr = peerNode.activeRemoteHostAddress ?? ""
        let isWiFi = !(remoteAddr == "127.0.0.1"
            || remoteAddr == "::1"
            || remoteAddr.hasPrefix("169.254.")
            || remoteAddr.contains("%bridge")
            || remoteAddr.contains("%anpi"))

        do {
            try rx.start(
                configuration: LANVidReceiverConfiguration(
                    bindIP: "0.0.0.0",
                    bindPort: 0,
                    enableDiscovery: false,
                    deviceName: Host.current().localizedName ?? "iPhone Studio Mac",
                    adaptiveWiFiJitter: isWiFi,
                    autoAdaptiveQualityEnabled: false,
                    latencyConfig: previewLatencyConfig,
                    enableFramePacer: true
                )
            )
        } catch {
            activeBanner = StudioStatusBanner(
                severity: .error,
                message: error.localizedDescription,
                canRetry: true,
                retryActionTag: .reconnectPeer
            )
            return
        }

        decoder.onDecodedPreviewFrame = { [weak self] decodedFrame in
            guard let self else { return }
            self.ingestPreviewPixelBuffer(
                SendablePixelBufferBox(decodedFrame.pixelBuffer),
                mode: decodedFrame.transportMode,
                timestampSeconds: ClockSyncEngine.monotonicSeconds()
            )
        }

        self.lanvidReceiver = rx
        self.previewDecoder = decoder
        var initialTel = rx.currentTelemetry(requestedPreset: clampedPreset, effectivePreset: clampedPreset)
        initialTel.rttMilliseconds = max(initialTel.rttMilliseconds, rx.effectiveBufferLatencyMs)
        self.previewTelemetry = initialTel

        let rxRelay = LANVidReceiverLocalRelay(targetReceiverPort: rx.localPort)
        let peer = self.peerNode
        rxRelay.onReturnDatagramToSender = { [weak peer] data in
            peer?.activeSession?.sendLANVidDatagram(data)
        }
        try? rxRelay.start()
        self.lanvidReceiverRelay = rxRelay
        peerNode.onLANVidDatagramReceived = { [weak rxRelay] data in
            rxRelay?.deliverInboundDatagramFromSender(data)
        }

        // Negotiate zero-copy LVSP v1 UDP receiver port with iPhone + push Mac's authoritative live mixer & metronome state
        activeSession.sendControl(
            .negotiateLANVidSession(
                LANVidSessionNegotiation(
                    streamID: "paired.primary",
                    senderUDPPort: 0,
                    receiverUDPPort: rx.localPort,
                    preset: clampedPreset,
                    codec: captureParameters.codec,
                    candidateHosts: NetworkRoutePolicy.localRoutableIPv4Addresses(),
                    adaptiveWiFiJitter: isWiFi,
                    previewMatchesRecordingQuality: previewMatchesRecordingQuality,
                    recordingResolution: captureParameters.resolution,
                    recordingFPS: captureParameters.fps,
                    recordingBitrateMbps: captureParameters.targetBitrateMbps,
                    latencyConfig: previewLatencyConfig
                )
            )
        )
        lanvidRelayWatchdogTask = Task { @MainActor [weak self, weak rx, weak activeSession] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.isRemoteIPhoneSelected,
                  let currentRX = self.lanvidReceiver,
                  currentRX === rx,
                  currentRX.isRunning,
                  currentRX.currentMetrics().packetsTotal == 0 else {
                return
            }
            activeSession?.sendControl(.switchLANVidToRelay(streamID: "paired.primary"))
        }
        activeSession.sendControl(.updateMixerState(mixerState))
        activeSession.sendControl(.updateMetronomeConfig(metronomeConfig))

        startRemoteSessionTimers()
    }

    private func tearDownPairedLANVid() {
        lanvidRelayWatchdogTask?.cancel()
        lanvidRelayWatchdogTask = nil
        peerNode.onLANVidDatagramReceived = nil
        lanvidReceiverRelay?.stop()
        lanvidReceiverRelay = nil
        clockSyncTimer?.invalidate()
        clockSyncTimer = nil
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        previewDecoder?.reset()
        previewDecoder = nil
        lanvidReceiver?.stop()
        lanvidReceiver = nil
        monitorRenderBridge.clear()
        monitorCGImageThrottleBox.reset()
        lastCGImagePublishSeconds = 0
        latestPreviewPixelBuffer = nil
    }

    private func startRemoteSessionTimers() {
        clockSyncTimer?.invalidate()
        clockSyncTimer = Timer.scheduledTimer(withTimeInterval: ClockSyncEngine.steadyProbeIntervalSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let session = self.peerNode.activeSession else { return }
                let ping = self.peerNode.clockSyncEngine.makePing()
                session.sendControl(.clockSyncPing(ping))
            }
        }

        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.20, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRemoteIPhoneSelected, let rx = self.lanvidReceiver else { return }
                let metrics = rx.currentMetrics()
                var tel = rx.currentTelemetry(
                    requestedPreset: self.previewPreset,
                    effectivePreset: self.previewPreset
                )
                tel.rttMilliseconds = max(metrics.latencyP50Ms, rx.effectiveBufferLatencyMs)
                self.previewTelemetry = tel
            }
        }
    }

    // MARK: - Inbound Control Envelope Dispatch (`StudioPeerNode`)

    public func handleInboundControlEnvelope(_ envelope: ControlEnvelope) {
        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = false }

        switch envelope {
        case .stateSnapshot(let snap):
            // Language is NEVER touched by peer state sync (Section 2.1 & 10.6)!
            if case .connected(let peerID, let oldName) = peerConnectionStatus,
               peerID == snap.deviceID,
               oldName != snap.displayName {
                peerConnectionStatus = .connected(peerDeviceID: peerID, peerDisplayName: snap.displayName)
                if var existingTrust = trustStore.trustedPeer(forDeviceID: peerID) {
                    existingTrust.peerDisplayName = snap.displayName
                    trustStore.saveTrustedPeer(existingTrust)
                }
                if let idx = discoveredIPhonePeers.firstIndex(where: { $0.id == peerID }) {
                    discoveredIPhonePeers[idx].metadata.displayName = snap.displayName
                }
            }

            if let matrix = snap.capabilityMatrix {
                capabilityMatrix = matrix
            }
            captureParameters = capabilityMatrix.validatedParameters(snap.captureParameters)
            previewMatchesRecordingQuality = snap.previewMatchesRecordingQuality
            previewLatencyConfig = snap.previewLatencyConfig
            lanvidReceiver?.applyLatencyConfig(snap.previewLatencyConfig)
            let clampedPreset = snap.previewPreset.clamped(to: captureParameters.resolution)
            previewPreset = clampedPreset
            cameraCaptureManager.previewEncoder.syncStreamProfile(
                preset: clampedPreset,
                orientation: captureParameters.orientation,
                matchRecording: previewMatchesRecordingQuality,
                recordingParameters: captureParameters
            )
            lanvidReceiver?.adaptiveController.setRequestedPreset(clampedPreset)
            remotePublicLANVidConfig = snap.publicLANVidConfig
            cropRect = snap.cropRect
            monitorRenderBridge.updateCropRect(snap.cropRect)
            recomputeCroppedMonitorCGImage()

            // Merge remote destination/options while preserving Mac's local save folder path & bookmark
            var mergedSave = snap.saveOptions
            mergedSave.macSaveFolderPath = saveOptions.macSaveFolderPath
            mergedSave.macSaveFolderBookmark = saveOptions.macSaveFolderBookmark
            saveOptions = mergedSave

            // Preserve Mac's authoritative Audio Mixer & Metronome state, pushing them to the connected iPhone!
            peerNode.activeSession?.sendControl(.updateMixerState(mixerState))
            peerNode.activeSession?.sendControl(.updateMetronomeConfig(metronomeConfig))
            synchronizeRemoteRecordingLifecycle(snap.lifecycleState)

        case .updateCaptureParameters(let params):
            captureParameters = capabilityMatrix.validatedParameters(params)
            let clampedPreset = previewPreset.clamped(to: captureParameters.resolution)
            if clampedPreset != previewPreset {
                previewPreset = clampedPreset
                lanvidReceiver?.adaptiveController.setRequestedPreset(clampedPreset)
                peerNode.activeSession?.sendControl(.updatePreviewPreset(clampedPreset))
            }
            cameraCaptureManager.previewEncoder.syncStreamProfile(
                preset: previewPreset,
                orientation: captureParameters.orientation,
                matchRecording: previewMatchesRecordingQuality,
                recordingParameters: captureParameters
            )

        case .updateCameraZoom(let zoom):
            captureParameters.cameraZoomFactor = activeLens.clampZoom(zoom)

        case .updatePreviewPreset(let preset):
            let clamped = preset.clamped(to: captureParameters.resolution)
            previewPreset = clamped
            cameraCaptureManager.previewEncoder.syncStreamProfile(
                preset: clamped,
                orientation: captureParameters.orientation,
                matchRecording: previewMatchesRecordingQuality,
                recordingParameters: captureParameters
            )
            lanvidReceiver?.adaptiveController.setRequestedPreset(clamped)

        case .updatePreviewMatchRecording(let enabled):
            previewMatchesRecordingQuality = enabled
            cameraCaptureManager.previewEncoder.syncStreamProfile(
                preset: previewPreset,
                orientation: captureParameters.orientation,
                matchRecording: enabled,
                recordingParameters: captureParameters
            )

        case .updatePreviewLatencyConfig(let latencyCfg):
            previewLatencyConfig = latencyCfg
            lanvidReceiver?.applyLatencyConfig(latencyCfg)
            if let rx = lanvidReceiver {
                var tel = rx.currentTelemetry(requestedPreset: previewPreset, effectivePreset: previewPreset)
                tel.rttMilliseconds = max(tel.rttMilliseconds, rx.effectiveBufferLatencyMs)
                previewTelemetry = tel
            } else if latencyCfg.mode == .manual {
                previewTelemetry.rttMilliseconds = Double(latencyCfg.manualMilliseconds)
            }

        case .updatePublicLANVidConfig(let pub):
            remotePublicLANVidConfig = pub

        case .updateCropRect(let incomingCrop):
            cropRect = incomingCrop
            cropKeyframeRecorder.recordCropChange(incomingCrop, atTakeTimeSeconds: currentRecordingElapsedSeconds)
            recomputeCroppedMonitorCGImage()

        case .updateSaveOptions(let incomingSave):
            var merged = incomingSave
            if !FileManager.default.fileExists(atPath: incomingSave.macSaveFolderPath)
                || incomingSave.macSaveFolderPath.contains("/Containers/Data/Application/") {
                merged.macSaveFolderPath = saveOptions.macSaveFolderPath
                merged.macSaveFolderBookmark = saveOptions.macSaveFolderBookmark
            }
            saveOptions = merged

        case .updateMixerState(let incomingMixer):
            let lackedDevices = incomingMixer.availableInputDevices.isEmpty
            mixerEngine.applyRemoteOrSetupMixerState(incomingMixer)
            mixerState = mixerEngine.state
            if lackedDevices {
                peerNode.activeSession?.sendControl(.updateMixerState(mixerState))
            }

        case .requestRefreshAudioDevices:
            refreshDevices()
            peerNode.activeSession?.sendControl(.updateMixerState(mixerState))

        case .updateMetronomeConfig(let incomingMetro):
            metronomeConfig = incomingMetro
            metronomeEngine.updateConfiguration(incomingMetro, atTakeTimeSeconds: currentRecordingElapsedSeconds)

        case .negotiateLANVidSession(let reply):
            if reply.senderUDPPort > 0 {
                previewTelemetry = lanvidReceiver?.currentTelemetry(requestedPreset: previewPreset) ?? previewTelemetry
            }

        case .jpegFallbackFrame(let pkt):
            _ = previewDecoder?.ingestJPEGFallbackPacket(pkt)
            if let rx = lanvidReceiver {
                previewTelemetry = rx.currentTelemetry(requestedPreset: previewPreset)
            }

        case .recordingCommand(let cmd):
            Task {
                await executeRemoteInitiatedRecordingCommand(cmd)
            }

        case .recordingLifecycleChanged(let remoteState):
            synchronizeRemoteRecordingLifecycle(remoteState)

        default:
            break
        }
    }

    private func executeRemoteInitiatedRecordingCommand(_ cmd: RecordingRemoteCommand) async {
        switch cmd {
        case .start:
            if lifecycleState.canStartRecording {
                await startRecording(initiatedRemotely: true)
            }
        case .pause:
            if lifecycleState.canPause {
                pauseRecording(initiatedRemotely: true)
            }
        case .resume:
            if lifecycleState.canResume {
                resumeRecording(initiatedRemotely: true)
            }
        case .stop:
            if lifecycleState.canStop {
                await stopRecording(initiatedRemotely: true)
            }
        case .requestCancel:
            if lifecycleState.canCancel {
                isShowingCancelTakeConfirmation = true
            }
        case .confirmCancel:
            confirmCancelRecording(initiatedRemotely: true)
        case .dismissCancel:
            isShowingCancelTakeConfirmation = false
        }
    }

    private func synchronizeRemoteRecordingLifecycle(_ remoteState: RecordingLifecycleState) {
        guard isRemoteIPhoneSelected else { return }
        switch remoteState {
        case .recording(let takeID, let elapsed):
            if case .idle = lifecycleState {
                cropKeyframeRecorder.start(initialCrop: cropRect)
                mixerEngine.startTakeRecording()
            }
            lifecycleState = .recording(takeID: takeID, elapsedSeconds: elapsed)

        case .paused(let takeID, let elapsed):
            mixerEngine.pauseTakeRecording()
            cropKeyframeRecorder.pause()
            lifecycleState = .paused(takeID: takeID, elapsedSeconds: elapsed)

        case .preparing(let takeID):
            lifecycleState = .preparing(takeID: takeID)

        case .finalizingTransfer(let takeID, let progress):
            if pendingRemoteTake == nil {
                preparePendingRemoteTakeAndHandlePhotosAudioIfNeeded(takeID: takeID)
            }
            lifecycleState = .finalizingTransfer(takeID: takeID, progress: progress)

        case .processingAudioAndMuxing(let takeID, let progress):
            if pendingRemoteTake == nil {
                preparePendingRemoteTakeAndHandlePhotosAudioIfNeeded(takeID: takeID)
            }
            lifecycleState = .processingAudioAndMuxing(takeID: takeID, progress: progress)

        case .cancellingConfirmation:
            isShowingCancelTakeConfirmation = true

        case .idle:
            if pendingRemoteTake == nil {
                lifecycleState = .idle
            }
        }
    }

    // MARK: - Live Video Monitor Frame Rendering

    nonisolated private static func renderCGImage(
        from pixelBuffer: CVPixelBuffer,
        ciContext: CIContext,
        colorSpace: CGColorSpace,
        maxDimension: Int? = nil
    ) -> CGImage? {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w > 0, h > 0 else { return nil }
        if maxDimension == nil || max(w, h) <= (maxDimension ?? Int.max) {
            var vtCG: CGImage?
            _ = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &vtCG)
            if let fastCG = vtCG {
                return fastCG
            }
            let ciImg = CIImage(cvPixelBuffer: pixelBuffer)
            return ciContext.createCGImage(
                ciImg,
                from: CGRect(x: 0, y: 0, width: w, height: h),
                format: .RGBA8,
                colorSpace: colorSpace
            )
        }
        let maxDim = CGFloat(maxDimension ?? max(w, h))
        let scale = maxDim / CGFloat(max(w, h))
        let scaled = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ciContext.createCGImage(
            scaled,
            from: scaled.extent.integral,
            format: .RGBA8,
            colorSpace: colorSpace
        )
    }

    @discardableResult
    private func regenerateCGImageFromLatestPixelBufferIfAvailable() -> CGImage? {
        guard let pb = latestPreviewPixelBuffer,
              let cg = Self.renderCGImage(from: pb, ciContext: renderCIContext, colorSpace: renderColorSpace) else {
            return currentFullFrameCGImage
        }
        let nowMono = ClockSyncEngine.monotonicSeconds()
        lastCGImagePublishSeconds = nowMono
        monitorCGImageThrottleBox.markPublished(at: nowMono)
        currentFullFrameCGImage = cg
        recomputeCroppedMonitorCGImage()
        return cg
    }

    nonisolated private func ingestPreviewPixelBuffer(
        _ boxedPB: SendablePixelBufferBox,
        mode: PreviewTransportMode,
        timestampSeconds: Double
    ) {
        let monoNow = ClockSyncEngine.monotonicSeconds()
        if mode == .lanvidPrivate {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.latestPreviewPixelBuffer = boxedPB.pixelBuffer
                self.monitorRenderBridge.enqueuePixelBuffer(boxedPB.pixelBuffer, cropRect: self.cropRect)
                if let rx = self.lanvidReceiver,
                   (self.previewTelemetry.transportMode != .lanvidPrivate || (monoNow - self.lastLANVidTelemetryRefreshSeconds) >= 0.25) {
                    self.lastLANVidTelemetryRefreshSeconds = monoNow
                    var tel = rx.currentTelemetry(requestedPreset: self.previewPreset, effectivePreset: self.previewPreset)
                    tel.rttMilliseconds = max(tel.rttMilliseconds, rx.effectiveBufferLatencyMs)
                    self.previewTelemetry = tel
                    self.updateManualLatencyWarning(using: rx)
                }
            }
        }

        guard monitorCGImageThrottleBox.shouldGenerateCGImage(mode: mode, at: monoNow) else {
            return
        }
        guard monitorFrameCoalescer.submit(boxedPB, mode: mode, timestampSeconds: timestampSeconds) else {
            return
        }
        frameRenderQueue.async { [weak self] in
            self?.processNextMonitorFrame()
        }
    }

    nonisolated private func processNextMonitorFrame() {
        guard let item = monitorFrameCoalescer.takePending() else {
            return
        }
        let pb = item.box.pixelBuffer
        let mode = item.mode
        let timestampSeconds = item.timestampSeconds
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)

        guard let cgImage = Self.renderCGImage(
            from: pb,
            ciContext: renderCIContext,
            colorSpace: renderColorSpace,
            maxDimension: (mode == .lanvidPrivate) ? 640 : nil
        ) else {
            if monitorFrameCoalescer.hasMoreOrComplete() {
                frameRenderQueue.async { [weak self] in
                    self?.processNextMonitorFrame()
                }
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.monitorFrameCoalescer.hasMoreOrComplete() {
                    self.frameRenderQueue.async { [weak self] in
                        self?.processNextMonitorFrame()
                    }
                }
            }
            if mode == .localCameraDirect && self.isRemoteIPhoneSelected {
                return
            }
            let nowMono = ClockSyncEngine.monotonicSeconds()
            self.lastCGImagePublishSeconds = nowMono
            self.monitorCGImageThrottleBox.markPublished(at: nowMono)
            self.latestPreviewPixelBuffer = pb
            if mode != .lanvidPrivate && self.monitorRenderBridge.hasActiveSurface {
                self.monitorRenderBridge.clear()
            }
            self.currentFullFrameCGImage = cgImage
            self.recomputeCroppedMonitorCGImage()
            if self.enableNetworkServices {
                self.maybeWriteMonitorFrameSnapshot(cgImage)
            }

            if mode == .localCameraDirect {
                self.localFrameTimestamps.append(timestampSeconds)
                let cutoff = timestampSeconds - 1.0
                self.localFrameTimestamps.removeAll(where: { $0 <= cutoff })
                let fps = Double(self.localFrameTimestamps.count)
                self.previewTelemetry = PreviewTelemetry(
                    transportMode: .localCameraDirect,
                    requestedPreset: self.previewPreset,
                    effectivePreset: self.previewPreset,
                    actualWidth: w,
                    actualHeight: h,
                    actualFPS: fps,
                    networkBitrate: .measuredJpegBitsPerSecond(0),
                    rttMilliseconds: 0,
                    droppedStaleFrames: 0
                )
            } else if let rx = self.lanvidReceiver {
                var tel = rx.currentTelemetry(requestedPreset: self.previewPreset, effectivePreset: self.previewPreset)
                tel.rttMilliseconds = max(tel.rttMilliseconds, rx.effectiveBufferLatencyMs)
                self.previewTelemetry = tel
                self.updateManualLatencyWarning(using: rx)
            }
        }
    }

    /// Injects a `CVPixelBuffer` directly into the active Mac camera pipeline (for deterministic tests & Ghost Frame capture).
    public func injectSyntheticCameraFrame(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        SDRRec709Pipeline.applyRec709Attachments(to: pixelBuffer)
        latestPreviewPixelBuffer = pixelBuffer
        if let cg = Self.renderCGImage(from: pixelBuffer, ciContext: renderCIContext, colorSpace: renderColorSpace) {
            let nowMono = ClockSyncEngine.monotonicSeconds()
            lastCGImagePublishSeconds = nowMono
            monitorCGImageThrottleBox.markPublished(at: nowMono)
            currentFullFrameCGImage = cg
            recomputeCroppedMonitorCGImage()
        }
        if let recSec = try? cameraCaptureManager.localRecorder.appendFrame(
            pixelBuffer,
            presentationTime: presentationTime,
            softwareCenterZoom: captureParameters.cameraZoomFactor
        ) {
            if case .recording(let takeID, _) = lifecycleState, !isRemoteIPhoneSelected {
                lifecycleState = .recording(takeID: takeID, elapsedSeconds: recSec)
            }
        }
    }

    private func recomputeCroppedMonitorCGImage() {
        guard let full = currentFullFrameCGImage else {
            currentCroppedMonitorCGImage = nil
            return
        }
        if cropRect.isCropped {
            let pxRect = cropRect.pixelRect(forFrameWidth: full.width, frameHeight: full.height)
            currentCroppedMonitorCGImage = full.cropping(to: pxRect) ?? full
        } else {
            currentCroppedMonitorCGImage = full
        }
    }

    // MARK: - Camera Capture, Preview, Zoom, Crop, Minimap & Save Controls

    public func setPhysicalLens(_ lensID: String) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        next.lensID = lensID
        applyUpdatedCaptureParameters(next)
    }

    public func setCaptureOrientation(_ orientation: CaptureOrientation) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        next.orientation = orientation
        next.autoRotateOrientation = false
        applyUpdatedCaptureParameters(next)
    }

    public func setAutoRotateOrientation(_ enabled: Bool) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        next.autoRotateOrientation = enabled
        applyUpdatedCaptureParameters(next)
    }

    public func setCaptureResolution(_ resolution: CaptureResolution) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        next.resolution = resolution
        next.targetBitrateMbps = BitrateTable.defaultMbps(codec: next.codec, resolution: resolution, fps: next.fps)
        applyUpdatedCaptureParameters(next)
    }

    public func setCaptureFPS(_ fps: Int) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        next.fps = fps
        next.targetBitrateMbps = BitrateTable.defaultMbps(codec: next.codec, resolution: next.resolution, fps: fps)
        applyUpdatedCaptureParameters(next)
    }

    public func setCaptureCodec(_ codec: VideoCodecOption) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        if saveOptions.compactH264AACMode && codec == .hevc {
            next.codec = .h264
        } else {
            next.codec = codec
        }
        next.targetBitrateMbps = BitrateTable.defaultMbps(codec: next.codec, resolution: next.resolution, fps: next.fps)
        applyUpdatedCaptureParameters(next)
    }

    public func setTargetBitrateMbps(_ mbps: Int) {
        guard canModifyCaptureConfiguration else { return }
        var next = captureParameters
        next.targetBitrateMbps = mbps
        applyUpdatedCaptureParameters(next)
    }

    private func applyUpdatedCaptureParameters(_ requested: CaptureParameters) {
        let validated = capabilityMatrix.validatedParameters(requested)
        captureParameters = validated
        let clampedPreset = previewPreset.clamped(to: validated.resolution)
        if clampedPreset != previewPreset {
            setPreviewPreset(clampedPreset)
        } else {
            cameraCaptureManager.previewEncoder.syncStreamProfile(
                preset: clampedPreset,
                orientation: validated.orientation,
                matchRecording: previewMatchesRecordingQuality,
                recordingParameters: validated
            )
        }
        if !isRemoteIPhoneSelected {
            if enableHardwareCapture {
                _ = cameraCaptureManager.applyCaptureParameters(validated)
            }
        } else {
            peerNode.activeSession?.sendControl(.updateCaptureParameters(validated))
        }
    }

    public var unifiedZoomState: UnifiedZoomState {
        UnifiedZoomState(
            lens: activeLens,
            opticalZoom: captureParameters.cameraZoomFactor,
            cropRect: cropRect
        )
    }

    public func setCameraZoomFactor(_ requestedZoom: Double) {
        let clamped = activeLens.clampZoom(requestedZoom)
        guard abs(captureParameters.cameraZoomFactor - clamped) > 0.0005 else { return }
        captureParameters.cameraZoomFactor = clamped
        if !isRemoteIPhoneSelected {
            _ = cameraCaptureManager.setCameraZoomFactor(clamped)
        } else if !isApplyingRemoteSync {
            sendCoalescedCameraZoom(clamped)
        }
    }

    private func sendCoalescedCameraZoom(_ zoom: Double) {
        let now = ClockSyncEngine.monotonicSeconds()
        pendingZoomSendTask?.cancel()
        if (now - lastZoomControlSentSeconds) >= 0.03 {
            lastZoomControlSentSeconds = now
            peerNode.activeSession?.sendControl(.updateCameraZoom(zoom))
        } else {
            pendingZoomSendTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 32_000_000)
                guard let self, !Task.isCancelled else { return }
                self.lastZoomControlSentSeconds = ClockSyncEngine.monotonicSeconds()
                self.peerNode.activeSession?.sendControl(.updateCameraZoom(self.captureParameters.cameraZoomFactor))
            }
        }
    }

    /// Unified optical-first -> crop (+5.0x max) zoom setter used by the zoom slider,
    /// mouse wheel, trackpad scroll/pinch, and zoom buttons.
    public func setUnifiedZoomFactor(_ requestedTotalZoom: Double, anchorPoint: CGPoint? = nil) {
        let (opticalZoom, cropMag) = UnifiedZoomState.decompose(totalZoom: requestedTotalZoom, for: activeLens)
        setCameraZoomFactor(opticalZoom)

        if cropMag <= 1.001 {
            if cropRect.isCropped {
                commitCropRect(.fullFrame)
            }
            return
        }

        let targetSpan = max(1.0 / (1.0 + UnifiedZoomState.maxAddedCropZoom), min(1.0, 1.0 / cropMag))
        let center = anchorPoint ?? cropRect.center
        let nextCrop = NormalizedCropRect(
            x: Double(center.x) - targetSpan * 0.5,
            y: Double(center.y) - targetSpan * 0.5,
            width: targetSpan,
            height: targetSpan
        )
        if nextCrop != cropRect {
            commitCropRect(nextCrop)
        }
    }

    public func zoomUnifiedBy(multiplier: Double, atViewportNormalizedPoint viewportPoint: CGPoint? = nil) {
        let safeMultiplier = max(0.25, min(4.0, multiplier))
        let state = unifiedZoomState
        let targetTotal = state.totalZoom * safeMultiplier
        let anchor: CGPoint?
        if let vp = viewportPoint {
            anchor = CGPoint(
                x: cropRect.x + min(max(0.0, Double(vp.x)), 1.0) * cropRect.width,
                y: cropRect.y + min(max(0.0, Double(vp.y)), 1.0) * cropRect.height
            )
        } else {
            anchor = nil
        }
        setUnifiedZoomFactor(targetTotal, anchorPoint: anchor)
    }

    public func setPreviewPreset(_ preset: PreviewPreset) {
        let clamped = preset.clamped(to: captureParameters.resolution)
        previewPreset = clamped
        cameraCaptureManager.previewEncoder.syncStreamProfile(
            preset: clamped,
            orientation: captureParameters.orientation,
            matchRecording: previewMatchesRecordingQuality,
            recordingParameters: captureParameters
        )
        lanvidReceiver?.adaptiveController.setRequestedPreset(clamped)
        if isRemoteIPhoneSelected {
            if !isApplyingRemoteSync {
                peerNode.activeSession?.sendControl(.updatePreviewPreset(clamped))
            }
            if let rx = lanvidReceiver {
                var tel = rx.currentTelemetry(requestedPreset: clamped, effectivePreset: clamped)
                tel.rttMilliseconds = max(tel.rttMilliseconds, rx.effectiveBufferLatencyMs)
                previewTelemetry = tel
            }
        } else {
            previewTelemetry.requestedPreset = clamped
            previewTelemetry.effectivePreset = clamped
        }
    }

    public func selectPreviewPreset(_ preset: PreviewPreset) {
        setPreviewPreset(preset)
    }

    public func setPreviewMatchesRecordingQuality(_ enabled: Bool) {
        previewMatchesRecordingQuality = enabled
        cameraCaptureManager.previewEncoder.syncStreamProfile(
            preset: previewPreset,
            orientation: captureParameters.orientation,
            matchRecording: enabled,
            recordingParameters: captureParameters
        )
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updatePreviewMatchRecording(enabled))
            if enabled {
                peerNode.activeSession?.sendControl(.updateCaptureParameters(captureParameters))
            }
        }
    }

    public func setPreviewLatencyMode(_ mode: PreviewLatencyMode) {
        previewLatencyConfig.mode = mode
        lanvidReceiver?.applyLatencyConfig(previewLatencyConfig)
        if let rx = lanvidReceiver {
            var tel = rx.currentTelemetry(requestedPreset: previewPreset, effectivePreset: previewPreset)
            tel.rttMilliseconds = max(tel.rttMilliseconds, rx.effectiveBufferLatencyMs)
            previewTelemetry = tel
            updateManualLatencyWarning(using: rx)
        } else if mode == .manual {
            previewTelemetry.rttMilliseconds = Double(previewLatencyConfig.manualMilliseconds)
            manualLatencyWarningMessage = nil
        } else {
            manualLatencyWarningMessage = nil
        }
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updatePreviewLatencyConfig(previewLatencyConfig))
        }
    }

    public func setPreviewManualLatencyMs(_ ms: Int) {
        previewLatencyConfig.setManualMilliseconds(ms)
        lanvidReceiver?.applyLatencyConfig(previewLatencyConfig)
        if let rx = lanvidReceiver {
            var tel = rx.currentTelemetry(requestedPreset: previewPreset, effectivePreset: previewPreset)
            tel.rttMilliseconds = max(tel.rttMilliseconds, rx.effectiveBufferLatencyMs)
            previewTelemetry = tel
            updateManualLatencyWarning(using: rx)
        } else if previewLatencyConfig.mode == .manual {
            previewTelemetry.rttMilliseconds = Double(previewLatencyConfig.manualMilliseconds)
        }
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updatePreviewLatencyConfig(previewLatencyConfig))
        }
    }

    private func updateManualLatencyWarning(using receiver: LANVidReceiverEngine) {
        let check = receiver.isManualLatencyInsufficient(targetFPS: captureParameters.fps)
        if check.insufficient {
            manualLatencyWarningMessage = tr(
                .previewManualLatencyWarningFormat,
                previewLatencyConfig.manualMilliseconds,
                min(60, captureParameters.fps),
                check.recommendedMs
            )
        } else {
            manualLatencyWarningMessage = nil
        }
    }

    // MARK: Interactive Crop & Minimap Controls (Section 4 & Section 9.10)

    public func applyViewportMarqueeCrop(start: CGPoint, current: CGPoint) {
        guard let nextCrop = cropRect.applyingViewportMarquee(start: start, current: current) else { return }
        // Exhaust optical zoom first before applying crop, and clamp crop to +5x max over optical.
        if captureParameters.cameraZoomFactor < activeLens.maxZoomFactor - 0.001 {
            setCameraZoomFactor(activeLens.maxZoomFactor)
        }
        let minAllowedSpan = 1.0 / (1.0 + UnifiedZoomState.maxAddedCropZoom)
        let clampedSpan = max(minAllowedSpan, nextCrop.width)
        let center = nextCrop.center
        let clampedCrop = NormalizedCropRect(
            x: Double(center.x) - clampedSpan * 0.5,
            y: Double(center.y) - clampedSpan * 0.5,
            width: clampedSpan,
            height: clampedSpan
        )
        commitCropRect(clampedCrop)
    }

    public func doubleClickZoom(atViewportNormalizedPoint viewportPoint: CGPoint, factor: Double = 2.0) {
        zoomUnifiedBy(multiplier: factor, atViewportNormalizedPoint: viewportPoint)
    }

    public func zoomCropIn(stepFactor: Double = 1.25) {
        zoomUnifiedBy(multiplier: stepFactor)
    }

    public func zoomCropOut(stepFactor: Double = 1.25) {
        zoomUnifiedBy(multiplier: 1.0 / max(1.05, stepFactor))
    }

    public func panCrop(deltaX: Double, deltaY: Double) {
        commitCropRect(cropRect.panned(deltaX: deltaX, deltaY: deltaY))
    }

    public func recenterCrop(at fullFrameNormalizedCenter: CGPoint) {
        commitCropRect(cropRect.centered(at: fullFrameNormalizedCenter))
    }

    public func resetCrop() {
        commitCropRect(.fullFrame)
    }

    public func commitCropRect(_ nextCrop: NormalizedCropRect) {
        cropRect = nextCrop
        monitorRenderBridge.updateCropRect(nextCrop)
        cropKeyframeRecorder.recordCropChange(nextCrop, atTakeTimeSeconds: currentRecordingElapsedSeconds)
        let usingLiveIOSurface = isRemoteIPhoneSelected
            && previewTelemetry.transportMode == .lanvidPrivate
            && monitorRenderBridge.surfaceLayer != nil
        if !usingLiveIOSurface {
            if latestPreviewPixelBuffer != nil && (ClockSyncEngine.monotonicSeconds() - lastCGImagePublishSeconds) >= 0.02 {
                _ = regenerateCGImageFromLatestPixelBufferIfAvailable()
            } else {
                recomputeCroppedMonitorCGImage()
            }
        }
        if !isApplyingRemoteSync {
            sendCoalescedCropRect(nextCrop)
        }
    }

    private func sendCoalescedCropRect(_ nextCrop: NormalizedCropRect) {
        let now = ClockSyncEngine.monotonicSeconds()
        pendingCropSendTask?.cancel()
        if (now - lastCropControlSentSeconds) >= 0.03 {
            lastCropControlSentSeconds = now
            peerNode.activeSession?.sendControl(.updateCropRect(nextCrop))
        } else {
            pendingCropSendTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 32_000_000)
                guard let self, !Task.isCancelled else { return }
                self.lastCropControlSentSeconds = ClockSyncEngine.monotonicSeconds()
                self.peerNode.activeSession?.sendControl(.updateCropRect(self.cropRect))
            }
        }
    }

    public func snapMinimap(forDropPoint dropPoint: CGPoint, in containerSize: CGSize) {
        let corner = MinimapCorner.nearestCorner(for: dropPoint, in: containerSize)
        snapMinimap(to: corner)
    }

    public func snapMinimap(to corner: MinimapCorner) {
        minimapLayout = minimapLayout.snapped(to: corner)
        minimapDragPreviewCorner = nil
        userDefaults.set(corner.rawValue, forKey: Self.minimapCornerDefaultsKey)
    }

    public func resizeMinimap(toWidth proposedWidth: Double) {
        minimapLayout = minimapLayout.resized(toWidth: proposedWidth)
        userDefaults.set(minimapLayout.widthPoints, forKey: Self.minimapWidthDefaultsKey)
    }

    // MARK: Save Panel & Folder Controls

    public func setSaveDestination(_ destination: SaveDestination) {
        guard canModifyCaptureConfiguration else { return }
        if !isRemoteIPhoneSelected && destination == .iPhonePhotos {
            return
        }
        saveOptions.destination = destination
        syncSaveOptionsToPeer()
    }

    public func setCustomFileNamePrefix(_ rawPrefix: String) {
        saveOptions.customFileNamePrefix = RecordingSaveOptions.sanitizeFileNamePrefix(rawPrefix)
        syncSaveOptionsToPeer()
    }

    public func setCompactH264AACMode(_ enabled: Bool) {
        saveOptions.compactH264AACMode = enabled
        if enabled {
            if captureParameters.codec == .hevc {
                setCaptureCodec(.h264)
            }
            setMasterAudioFormat(.aac160k)
        }
        syncSaveOptionsToPeer()
    }

    public func setSaveSeparateSourceStems(_ enabled: Bool) {
        saveOptions.saveSeparateSourceStems48k24bit = enabled
        syncSaveOptionsToPeer()
    }

    public func setKeepFullFrameWhenCropped(_ enabled: Bool) {
        saveOptions.keepFullFrameWhenCropped = enabled
        syncSaveOptionsToPeer()
    }

    public func setMacSaveFolder(url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let bookmark = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        saveOptions.macSaveFolderPath = url.path
        saveOptions.macSaveFolderBookmark = bookmark
        userDefaults.set(url.path, forKey: Self.saveFolderPathDefaultsKey)
        if let bookmark {
            userDefaults.set(bookmark, forKey: Self.saveFolderBookmarkDefaultsKey)
        }
        evaluateDiskSpaceAndPublishBannerIfNeeded()
    }

    public func promptChooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.title = tr(.saveChooseFolderButton)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: saveOptions.macSaveFolderPath, isDirectory: true)
        if panel.runModal() == .OK, let selectedURL = panel.url {
            setMacSaveFolder(url: selectedURL)
        }
    }

    private func syncSaveOptionsToPeer() {
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updateSaveOptions(saveOptions))
        }
    }

    private static func resolveSecurityScopedFolderBookmark(_ bookmark: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }

    // MARK: - Audio Mixer Controls (Section 6 & Section 9.5–9.6)

    @discardableResult
    public func addAudioSource(deviceID: String? = nil) -> MixerSourceChannel {
        var devices = mixerState.availableInputDevices.isEmpty
            ? CoreAudioDeviceCatalog.discoverInputDevices(includeIPhoneMic: true)
            : mixerState.availableInputDevices
        let chosenDevice: AudioDeviceDescriptor
        if let deviceID {
            if let found = devices.first(where: { $0.id == deviceID }) {
                chosenDevice = found
            } else {
                let refreshed = CoreAudioDeviceCatalog.discoverInputDevices(includeIPhoneMic: true)
                devices = refreshed
                if let foundRefreshed = refreshed.first(where: { $0.id == deviceID }) {
                    chosenDevice = foundRefreshed
                } else if deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id {
                    chosenDevice = .defaultIPhoneMicrophone
                } else {
                    chosenDevice = AudioDeviceDescriptor.makeWithChannelCount(
                        id: deviceID,
                        name: deviceID,
                        isIPhoneMicrophone: false,
                        channelCount: 1
                    )
                }
            }
        } else if isRemoteIPhoneSelected,
                  !mixerState.sources.contains(where: { $0.deviceID == AudioDeviceDescriptor.defaultIPhoneMicrophone.id }),
                  let iphoneDev = devices.first(where: \.isIPhoneMicrophone) {
            chosenDevice = iphoneDev
        } else {
            chosenDevice = devices.first(where: { !$0.isIPhoneMicrophone }) ?? devices.first ?? .defaultIPhoneMicrophone
        }
        let defaultInput = chosenDevice.monoInputs.first
            ?? chosenDevice.stereoInputs.first
            ?? .mono(channelIndex1Based: 1, systemName: "Input 1")

        let channel = MixerSourceChannel(
            deviceID: chosenDevice.id,
            deviceName: chosenDevice.name,
            inputSelection: defaultInput
        )
        mixerEngine.addSource(channel)
        mixerState = mixerEngine.state
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updateMixerState(mixerState))
        }
        return channel
    }

    public func removeAudioSource(id: UUID) {
        mixerEngine.removeSource(id: id)
        mixerState = mixerEngine.state
    }

    public func selectSourceDevice(sourceID: UUID, deviceID: String) {
        guard let device = mixerState.availableInputDevices.first(where: { $0.id == deviceID }) else { return }
        let defaultInput = device.monoInputs.first
            ?? device.stereoInputs.first
            ?? .mono(channelIndex1Based: 1, systemName: "Input 1")
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.deviceID = device.id
            ch.deviceName = device.name
            ch.inputSelection = defaultInput
        }
        mixerState = mixerEngine.state
    }

    public func selectSourceInputChannel(sourceID: UUID, selection: AudioInputChannelSelection) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.inputSelection = selection
        }
        mixerState = mixerEngine.state
    }

    public func setSourceVolume(sourceID: UUID, volume: Double) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.volume = min(max(volume, MixerSourceChannel.minVolume), MixerSourceChannel.maxVolume)
        }
        mixerState = mixerEngine.state
    }

    public func setSourcePanOrBalance(sourceID: UUID, value: Double) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.panOrBalance = min(max(value, -1.0), 1.0)
        }
        mixerState = mixerEngine.state
    }

    public func resetSourcePanToCenter(sourceID: UUID) {
        mixerEngine.resetSourcePanToCenter(id: sourceID)
        mixerState = mixerEngine.state
    }

    public func setSourceDelayMilliseconds(sourceID: UUID, delayMs: Int) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.setDelayMilliseconds(delayMs)
        }
        mixerState = mixerEngine.state
    }

    public func toggleSourceMute(sourceID: UUID) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.isMuted.toggle()
        }
        mixerState = mixerEngine.state
    }

    public func toggleSourceSolo(sourceID: UUID) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.isSoloed.toggle()
        }
        mixerState = mixerEngine.state
    }

    public func setSourceKeepSpeech(sourceID: UUID, enabled: Bool) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.keepSpeechEnabled = enabled
        }
        mixerState = mixerEngine.state
    }

    public func toggleSourceExpandedInInspector(sourceID: UUID) {
        mixerEngine.updateSource(id: sourceID) { ch in
            ch.isExpandedInInspector.toggle()
        }
        mixerState = mixerEngine.state
    }

    public func setLiveMonitoring(enabled: Bool, outputDeviceID: String? = nil) {
        mixerEngine.setMonitoring(enabled: enabled, outputDeviceID: outputDeviceID)
        mixerState = mixerEngine.state
    }

    public func setMasterVolume(_ volume: Double) {
        var next = mixerEngine.state
        next.masterVolume = min(max(volume, 0.0), 1.5)
        mixerEngine.applyRemoteOrSetupMixerState(next)
        mixerState = mixerEngine.state
    }

    public func setMasterSampleRate(_ sampleRate: MasterSampleRate) {
        var next = mixerEngine.state
        next.masterSampleRate = sampleRate
        mixerEngine.applyRemoteOrSetupMixerState(next)
        mixerState = mixerEngine.state
    }

    public func setMasterAudioFormat(_ format: MasterAudioFormat) {
        var next = mixerEngine.state
        if saveOptions.compactH264AACMode && format != .aac160k {
            saveOptions.compactH264AACMode = false
        }
        next.masterAudioFormat = format
        mixerEngine.applyRemoteOrSetupMixerState(next)
        mixerState = mixerEngine.state
    }

    // MARK: - 9-Sound Studio Metronome Controls (Section 7)

    public func setMetronomeRunning(_ running: Bool) {
        metronomeConfig.isRunning = running
        commitMetronomeConfigurationToEngineAndPeer()
    }

    public func toggleMetronomeRunning() {
        setMetronomeRunning(!metronomeConfig.isRunning)
    }

    /// Commits `metronomeBPMDraftText` ONLY when the user presses `Enter` / `Return`!
    @discardableResult
    public func commitMetronomeBPMOnEnter() -> Bool {
        let didCommit = metronomeConfig.commitPendingBPMOnEnter()
        if didCommit {
            commitMetronomeConfigurationToEngineAndPeer()
        }
        return didCommit
    }

    public func setMetronomeBeatsPerBar(_ beats: Int) {
        metronomeConfig.setBeatsPerBar(beats)
        commitMetronomeConfigurationToEngineAndPeer()
    }

    public func toggleMetronomeBeatAccent(indexZeroBased: Int) {
        metronomeConfig.toggleAccent(beatIndexZeroBased: indexZeroBased)
        commitMetronomeConfigurationToEngineAndPeer()
    }

    public func resetAllMetronomeAccents() {
        metronomeConfig.resetAllAccents()
        commitMetronomeConfigurationToEngineAndPeer()
    }

    public func setMetronomeSound(_ sound: MetronomeSound) {
        metronomeConfig.sound = sound
        commitMetronomeConfigurationToEngineAndPeer()
    }

    public func setMetronomeVolume(_ volume: Double) {
        metronomeConfig.volume = min(max(volume, 0.0), 1.0)
        commitMetronomeConfigurationToEngineAndPeer()
    }

    public func setMetronomeRecordInMasterMix(_ enabled: Bool) {
        metronomeConfig.recordInMasterMix = enabled
        commitMetronomeConfigurationToEngineAndPeer()
    }

    private func commitMetronomeConfigurationToEngineAndPeer() {
        let takeSeconds: Double? = (lifecycleState.canPause || lifecycleState.canResume)
            ? currentRecordingElapsedSeconds
            : nil
        metronomeEngine.updateConfiguration(metronomeConfig, atTakeTimeSeconds: takeSeconds)
        if !isApplyingRemoteSync {
            peerNode.activeSession?.sendControl(.updateMetronomeConfig(metronomeConfig))
        }
    }

    // MARK: - Named Shooting Setups & Ghost Frame («Призрак кадра», Section 8.1, 8.2, 9.10)

    @discardableResult
    public func createNewSetup(name: String) -> StudioSetup {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? "Setup \(setups.count + 1)" : cleanName
        let latestMixer = mixerEngine.state
        self.mixerState = latestMixer
        let created = StudioSetup(
            name: finalName,
            selectedSourceID: selectedSourceID,
            captureParameters: captureParameters,
            cropRect: cropRect,
            previewPreset: previewPreset,
            mixerState: latestMixer,
            saveOptions: saveOptions,
            referenceGhostImagePath: nil,
            ghostOverlayEnabled: false,
            ghostOverlayOpacity: StudioSetup.defaultGhostOpacity
        )
        setupStore.saveOrUpdate(created, makeActive: true)
        activeGhostFrameCGImage = nil
        refreshSetupsState()
        return created
    }

    public func updateActiveSetup() {
        guard var current = activeSetup else { return }
        let latestMixer = mixerEngine.state
        self.mixerState = latestMixer
        current.selectedSourceID = selectedSourceID
        current.captureParameters = captureParameters
        current.cropRect = cropRect
        current.previewPreset = previewPreset
        current.mixerState = latestMixer
        current.saveOptions = saveOptions
        setupStore.saveOrUpdate(current, makeActive: true)
        refreshSetupsState()
    }

    public func renameSetup(id: UUID, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, var target = setups.first(where: { $0.id == id }) else { return }
        target.name = clean
        setupStore.saveOrUpdate(target, makeActive: activeSetupID == id)
        refreshSetupsState()
    }

    public func activateSetup(id: UUID) {
        guard canModifyCaptureConfiguration,
              let target = setups.first(where: { $0.id == id }) else {
            return
        }
        setupStore.activeSetupID = id
        activeSetupID = id

        if let savedSource = target.selectedSourceID,
           availableVideoSources.contains(where: { $0.id == savedSource }) {
            selectVideoSource(savedSource)
        }

        saveOptions = target.saveOptions
        applyUpdatedCaptureParameters(target.captureParameters)
        setPreviewPreset(target.previewPreset)
        commitCropRect(target.cropRect)
        mixerEngine.applyRemoteOrSetupMixerState(target.mixerState)
        mixerState = mixerEngine.state
        loadGhostFrameImageFromDisk(path: target.referenceGhostImagePath)
    }

    public func requestDeleteSetup(_ setup: StudioSetup) {
        setupPendingDeleteConfirmation = setup
    }

    public func confirmDeleteSetup() {
        guard let target = setupPendingDeleteConfirmation else { return }
        setupPendingDeleteConfirmation = nil
        deleteSetupImmediately(id: target.id)
    }

    public func deleteSetupImmediately(id: UUID) {
        setupStore.deleteSetup(id: id)
        refreshSetupsState()
        loadGhostFrameImageFromDisk(path: activeSetup?.referenceGhostImagePath)
    }

    @discardableResult
    public func captureReferenceFrameForActiveSetup(overrideImage: CGImage? = nil) -> Bool {
        if activeSetup == nil {
            _ = createNewSetup(name: "Studio Setup 1")
        }
        guard let activeID = activeSetupID else { return false }
        if overrideImage == nil {
            _ = regenerateCGImageFromLatestPixelBufferIfAvailable()
        }
        guard let sourceImage = overrideImage ?? currentFullFrameCGImage ?? currentCroppedMonitorCGImage,
              let pngData = Self.encodePNGData(from: sourceImage) else {
            return false
        }

        guard let updated = try? setupStore.saveReferenceGhostImageData(pngData, forSetupID: activeID, fileExtension: "png") else {
            return false
        }
        refreshSetupsState()
        loadGhostFrameImageFromDisk(path: updated.referenceGhostImagePath)
        return true
    }

    public func setGhostOverlayEnabled(_ enabled: Bool) {
        guard var current = activeSetup else { return }
        current.ghostOverlayEnabled = enabled && (current.referenceGhostImagePath != nil)
        setupStore.saveOrUpdate(current, makeActive: true)
        refreshSetupsState()
    }

    public func setGhostOverlayOpacity(_ opacity: Double) {
        guard var current = activeSetup else { return }
        current.ghostOverlayOpacity = min(max(opacity, StudioSetup.minGhostOpacity), StudioSetup.maxGhostOpacity)
        setupStore.saveOrUpdate(current, makeActive: true)
        refreshSetupsState()
    }

    public func clearActiveSetupGhostFrame() {
        guard let activeID = activeSetupID else { return }
        _ = setupStore.clearReferenceGhostImage(forSetupID: activeID)
        activeGhostFrameCGImage = nil
        refreshSetupsState()
    }

    private func refreshSetupsState() {
        setups = setupStore.setups
        activeSetupID = setupStore.activeSetupID
    }

    private func loadGhostFrameImageFromDisk(path: String?) {
        guard let path, FileManager.default.fileExists(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            activeGhostFrameCGImage = nil
            return
        }
        activeGhostFrameCGImage = cg
    }

    private static func encodePNGData(from cgImage: CGImage) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    // MARK: - Recording Transport, Disk Space Guard, Cancel Confirmation & Take Assembly (Section 5)

    @discardableResult
    public func evaluateDiskSpaceAndPublishBannerIfNeeded() -> DiskSpaceStatus {
        let folderURL = URL(fileURLWithPath: saveOptions.macSaveFolderPath, isDirectory: true)
        let status = diskSpaceMonitor.evaluateStatus(forDirectoryURL: folderURL)
        switch status {
        case .healthy:
            break
        case .lowSpaceWarning(let bytes, _):
            activeBanner = StudioStatusBanner(
                severity: .warning,
                message: tr(.diskSpaceLowWarningFormat, DiskSpaceMonitor.formatByteCount(bytes)),
                canRetry: false
            )
        case .criticalInsufficientSpace(let bytes, _):
            activeBanner = StudioStatusBanner(
                severity: .error,
                message: tr(.diskSpaceCriticalErrorFormat, DiskSpaceMonitor.formatByteCount(bytes)),
                canRetry: false
            )
        }
        return status
    }

    @discardableResult
    public func startRecording(initiatedRemotely: Bool = false) async -> Bool {
        guard lifecycleState.canStartRecording else { return false }

        if saveOptions.destination == .macFolder || !isRemoteIPhoneSelected {
            let diskStatus = evaluateDiskSpaceAndPublishBannerIfNeeded()
            guard diskStatus.canContinueRecording else {
                return false
            }
        }

        let takeID = UUID()
        lifecycleState = .preparing(takeID: takeID)
        receivedRemoteBackupStemURL = nil
        pendingRemoteTake = nil

        cropKeyframeRecorder.start(initialCrop: cropRect)
        mixerEngine.startTakeRecording()
        recordingStartedWallTime = ClockSyncEngine.monotonicSeconds()
        accumulatedRecordingSecondsBeforePause = 0.0

        if isRemoteIPhoneSelected {
            if !initiatedRemotely {
                peerNode.activeSession?.sendControl(.recordingCommand(.start))
            }
            lifecycleState = .recording(takeID: takeID, elapsedSeconds: 0.0)
            startRecordingElapsedTimer()
            return true
        } else {
            let rawDir = storageDirectoryURL.appendingPathComponent("ActiveRawCaptures", isDirectory: true)
            try? FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)
            let rawURL = rawDir.appendingPathComponent("raw_\(takeID.uuidString).mov")
            do {
                try cameraCaptureManager.localRecorder.startRecording(to: rawURL, parameters: captureParameters)
                activeLocalRawVideoURL = rawURL
                lifecycleState = .recording(takeID: takeID, elapsedSeconds: 0.0)
                startRecordingElapsedTimer()
                return true
            } catch {
                cropKeyframeRecorder.reset()
                mixerEngine.cancelTakeRecording()
                lifecycleState = .idle
                activeBanner = StudioStatusBanner(severity: .error, message: error.localizedDescription)
                return false
            }
        }
    }

    public func pauseRecording(initiatedRemotely: Bool = false) {
        guard case .recording(let takeID, let elapsed) = lifecycleState else { return }
        accumulatedRecordingSecondsBeforePause = elapsed
        recordingStartedWallTime = nil
        cropKeyframeRecorder.pause()
        mixerEngine.pauseTakeRecording()

        if isRemoteIPhoneSelected {
            if !initiatedRemotely {
                peerNode.activeSession?.sendControl(.recordingCommand(.pause))
            }
        } else {
            try? cameraCaptureManager.localRecorder.pauseRecording()
        }
        lifecycleState = .paused(takeID: takeID, elapsedSeconds: elapsed)
    }

    public func resumeRecording(initiatedRemotely: Bool = false) {
        guard case .paused(let takeID, let elapsed) = lifecycleState else { return }
        recordingStartedWallTime = ClockSyncEngine.monotonicSeconds()
        cropKeyframeRecorder.resume(atTakeTimeSeconds: elapsed)
        mixerEngine.resumeTakeRecording()

        if isRemoteIPhoneSelected {
            if !initiatedRemotely {
                peerNode.activeSession?.sendControl(.recordingCommand(.resume))
            }
        } else {
            try? cameraCaptureManager.localRecorder.resumeRecording()
        }
        lifecycleState = .recording(takeID: takeID, elapsedSeconds: elapsed)
    }

    public func togglePauseResumeRecording() {
        if lifecycleState.canPause {
            pauseRecording()
        } else if lifecycleState.canResume {
            resumeRecording()
        }
    }

    /// Requests cancellation during preparation or active recording — ALWAYS shows confirmation dialog first (Section 5.2)!
    public func requestCancelRecording() {
        guard lifecycleState.canCancel else { return }
        isShowingCancelTakeConfirmation = true
        if isRemoteIPhoneSelected {
            peerNode.activeSession?.sendControl(.recordingCommand(.requestCancel))
        }
    }

    public func dismissCancelRecording() {
        isShowingCancelTakeConfirmation = false
        if isRemoteIPhoneSelected {
            peerNode.activeSession?.sendControl(.recordingCommand(.dismissCancel))
        }
    }

    public func confirmCancelRecording(initiatedRemotely: Bool = false) {
        isShowingCancelTakeConfirmation = false
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = nil
        recordingStartedWallTime = nil
        accumulatedRecordingSecondsBeforePause = 0.0

        if isRemoteIPhoneSelected {
            if !initiatedRemotely {
                peerNode.activeSession?.sendControl(.recordingCommand(.confirmCancel))
            }
        } else {
            cameraCaptureManager.localRecorder.cancelRecording()
            if let rawURL = activeLocalRawVideoURL {
                try? FileManager.default.removeItem(at: rawURL)
                activeLocalRawVideoURL = nil
            }
        }

        cropKeyframeRecorder.reset()
        mixerEngine.cancelTakeRecording()
        pendingRemoteTake = nil
        lifecycleState = .idle
    }

    @discardableResult
    public func stopRecording(initiatedRemotely: Bool = false) async -> CompletedTakeRecord? {
        guard lifecycleState.canStop, let takeID = lifecycleState.activeTakeID else { return nil }
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = nil
        recordingStartedWallTime = nil

        if isRemoteIPhoneSelected {
            if !initiatedRemotely {
                peerNode.activeSession?.sendControl(.recordingCommand(.stop))
            }
            preparePendingRemoteTakeAndHandlePhotosAudioIfNeeded(takeID: takeID)
            return nil
        }

        // Local Mac Camera take finalization & MOV assembly
        lifecycleState = .processingAudioAndMuxing(takeID: takeID, progress: 0.25)
        let capturedKeyframes = cropKeyframeRecorder.stop()

        do {
            let videoSummary = try await cameraCaptureManager.localRecorder.stopRecording()
            let folderURL = URL(fileURLWithPath: saveOptions.macSaveFolderPath, isDirectory: true)
            let baseName = TakeAssembler.resolveUniqueNamePreview(
                prefix: saveOptions.customFileNamePrefix,
                inFolder: folderURL
            )
            let stemsDir: URL? = saveOptions.saveSeparateSourceStems48k24bit
                ? folderURL.appendingPathComponent("\(baseName)_Stems", isDirectory: true)
                : nil

            let mixResult = try await mixerEngine.stopAndRenderTakeMixdown(
                targetVideoDurationSeconds: videoSummary.durationSeconds,
                iPhoneClockDriftPPM: 0.0,
                saveSeparateStems48k24bit: saveOptions.saveSeparateSourceStems48k24bit,
                stemsDirectoryURL: stemsDir,
                takeBaseName: baseName
            )

            lifecycleState = .processingAudioAndMuxing(takeID: takeID, progress: 0.70)

            let completed = try await takeAssembler.assembleMacTake(
                takeID: takeID,
                sourceVideoURL: videoSummary.outputURL,
                captureParameters: captureParameters,
                cropKeyframes: capturedKeyframes,
                masterStereoAudio: mixResult.masterStereoAudio,
                masterAudioFormat: mixerState.masterAudioFormat,
                saveOptions: saveOptions,
                stemFilePaths: mixResult.stemDescriptors
            )

            if let rawURL = activeLocalRawVideoURL {
                try? FileManager.default.removeItem(at: rawURL)
                activeLocalRawVideoURL = nil
            }

            registerCompletedTake(completed)
            lifecycleState = .idle
            return completed
        } catch {
            if let rawURL = activeLocalRawVideoURL {
                try? FileManager.default.removeItem(at: rawURL)
                activeLocalRawVideoURL = nil
            }
            lifecycleState = .idle
            activeBanner = StudioStatusBanner(severity: .error, message: error.localizedDescription)
            return nil
        }
    }

    private func preparePendingRemoteTakeAndHandlePhotosAudioIfNeeded(takeID: UUID) {
        guard pendingRemoteTake == nil else { return }
        // Freeze audio & metronome capture at the exact Stop timestamp while file transfer runs!
        mixerEngine.pauseTakeRecording()
        let keyframes = cropKeyframeRecorder.stop()
        let folderURL = URL(fileURLWithPath: saveOptions.macSaveFolderPath, isDirectory: true)
        let baseName = TakeAssembler.resolveUniqueNamePreview(
            prefix: saveOptions.customFileNamePrefix,
            inFolder: folderURL
        )
        let ctx = PendingRemoteTakeContext(
            takeID: takeID,
            takeBaseName: baseName,
            captureParameters: captureParameters,
            cropKeyframes: keyframes,
            saveOptions: saveOptions,
            driftPPM: peerNode.clockSyncEngine.driftPPM
        )
        pendingRemoteTake = ctx

        if saveOptions.destination == .macFolder {
            lifecycleState = .finalizingTransfer(takeID: takeID, progress: 0.10)
        } else {
            // Connected iPhone saving to iPhone Photos with Mac Mixer -> render & send finished stereo mix to iPhone!
            lifecycleState = .processingAudioAndMuxing(takeID: takeID, progress: 0.40)
            Task {
                await renderAndSendMixedStereoAudioToIPhone(context: ctx)
            }
        }
    }

    private func renderAndSendMixedStereoAudioToIPhone(context: PendingRemoteTakeContext) async {
        do {
            let folderURL = URL(fileURLWithPath: context.saveOptions.macSaveFolderPath, isDirectory: true)
            let stemsDir: URL? = context.saveOptions.saveSeparateSourceStems48k24bit
                ? folderURL.appendingPathComponent("\(context.takeBaseName)_Stems", isDirectory: true)
                : nil

            let mixResult = try await mixerEngine.stopAndRenderTakeMixdown(
                targetVideoDurationSeconds: nil,
                iPhoneClockDriftPPM: context.driftPPM,
                saveSeparateStems48k24bit: context.saveOptions.saveSeparateSourceStems48k24bit,
                stemsDirectoryURL: stemsDir,
                takeBaseName: context.takeBaseName
            )

            let outDir = storageDirectoryURL.appendingPathComponent("OutboundGalleryAudio", isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let wavURL = outDir.appendingPathComponent("\(context.takeBaseName)_MacStereoOut.wav")

            try StemFileWriter.writeWAVFile(
                channels: [mixResult.masterStereoAudio.left, mixResult.masterStereoAudio.right],
                sampleRate: mixResult.masterStereoAudio.sampleRate.rawValue,
                bitDepth: 24,
                to: wavURL
            )

            _ = try await peerNode.sendFileWithResumablePipeline(
                fileURL: wavURL,
                takeName: context.takeBaseName,
                purpose: .macMixedStereoAudioToIPhone
            )
            try? FileManager.default.removeItem(at: wavURL)
            pendingRemoteTake = nil
            lifecycleState = .idle
        } catch {
            pendingRemoteTake = nil
            lifecycleState = .idle
            activeBanner = StudioStatusBanner(severity: .error, message: error.localizedDescription)
        }
    }

    private func handleCompletedInboundFile(offer: FileTransferOffer, fileURL: URL, sha256Hex: String) async {
        _ = sha256Hex
        incompleteTakes = incompleteJournal.entries

        switch offer.purpose {
        case .backupAudioStemToMac:
            receivedRemoteBackupStemURL = fileURL
            try? mixerEngine.replaceIPhoneSourceWithLosslessBackupStem(wavFileURL: fileURL)

        case .originalTakeVideoToMac:
            await assembleReceivedIPhoneTakeOnMac(offer: offer, sourceVideoURL: fileURL)

        case .importedPhotosVideoForMacEditor:
            await openVideoFileInEditor(at: fileURL)

        case .macMixedStereoAudioToIPhone:
            break
        }
    }

    private func assembleReceivedIPhoneTakeOnMac(offer: FileTransferOffer, sourceVideoURL: URL) async {
        let context = pendingRemoteTake ?? PendingRemoteTakeContext(
            takeID: offer.transferID,
            takeBaseName: RecordingSaveOptions.sanitizeFileNamePrefix(offer.takeName),
            captureParameters: captureParameters,
            cropKeyframes: [],
            saveOptions: saveOptions,
            driftPPM: peerNode.clockSyncEngine.driftPPM
        )
        pendingRemoteTake = nil
        lifecycleState = .processingAudioAndMuxing(takeID: context.takeID, progress: 0.65)

        do {
            if let backupStem = receivedRemoteBackupStemURL {
                try? mixerEngine.replaceIPhoneSourceWithLosslessBackupStem(wavFileURL: backupStem)
                try? FileManager.default.removeItem(at: backupStem)
                receivedRemoteBackupStemURL = nil
            }

            let metrics = try await TakeAssembler.measureVideoTrackMetrics(at: sourceVideoURL)
            let folderURL = URL(fileURLWithPath: context.saveOptions.macSaveFolderPath, isDirectory: true)
            let stemsDir: URL? = context.saveOptions.saveSeparateSourceStems48k24bit
                ? folderURL.appendingPathComponent("\(context.takeBaseName)_Stems", isDirectory: true)
                : nil

            let mixResult = try await mixerEngine.stopAndRenderTakeMixdown(
                targetVideoDurationSeconds: metrics.durationSeconds,
                iPhoneClockDriftPPM: context.driftPPM,
                saveSeparateStems48k24bit: context.saveOptions.saveSeparateSourceStems48k24bit,
                stemsDirectoryURL: stemsDir,
                takeBaseName: context.takeBaseName
            )

            let completed = try await takeAssembler.assembleMacTake(
                takeID: context.takeID,
                sourceVideoURL: sourceVideoURL,
                captureParameters: context.captureParameters,
                cropKeyframes: context.cropKeyframes,
                masterStereoAudio: mixResult.masterStereoAudio,
                masterAudioFormat: mixerState.masterAudioFormat,
                saveOptions: context.saveOptions,
                stemFilePaths: mixResult.stemDescriptors
            )

            try? FileManager.default.removeItem(at: sourceVideoURL)
            incompleteJournal.markCompletedAndRemove(id: offer.transferID)
            incompleteTakes = incompleteJournal.entries
            registerCompletedTake(completed)
            lifecycleState = .idle
        } catch {
            incompleteJournal.markFailed(id: offer.transferID, reason: error.localizedDescription)
            incompleteTakes = incompleteJournal.entries
            lifecycleState = .idle
            activeBanner = StudioStatusBanner(
                severity: .error,
                message: error.localizedDescription,
                canRetry: true,
                retryActionTag: .retryIncompleteTake(offer.transferID)
            )
        }
    }

    private func startRecordingElapsedTimer() {
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .recording(let takeID, _) = self.lifecycleState {
                    if self.isRemoteIPhoneSelected, let started = self.recordingStartedWallTime {
                        let elapsed = self.accumulatedRecordingSecondsBeforePause + (ClockSyncEngine.monotonicSeconds() - started)
                        self.lifecycleState = .recording(takeID: takeID, elapsedSeconds: max(0.0, elapsed))
                    } else if !self.isRemoteIPhoneSelected {
                        let recSec = self.cameraCaptureManager.localRecorder.elapsedRecordingSeconds
                        if recSec > 0 {
                            self.lifecycleState = .recording(takeID: takeID, elapsedSeconds: recSec)
                        } else if let started = self.recordingStartedWallTime {
                            let fallback = self.accumulatedRecordingSecondsBeforePause + (ClockSyncEngine.monotonicSeconds() - started)
                            self.lifecycleState = .recording(takeID: takeID, elapsedSeconds: max(0.0, fallback))
                        }
                    }

                    // Periodic disk free-space safety check every ~2 seconds
                    if Int(self.currentRecordingElapsedSeconds * 10) % 20 == 0,
                       (self.saveOptions.destination == .macFolder || !self.isRemoteIPhoneSelected) {
                        let status = self.evaluateDiskSpaceAndPublishBannerIfNeeded()
                        if !status.canContinueRecording {
                            _ = await self.stopRecording()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Completed Takes, Incomplete Takes Journal & Built-In NLE Handoff (Section 8)

    public func registerCompletedTake(_ take: CompletedTakeRecord) {
        takesStore.recordCompletedTake(take)
        latestTake = takesStore.latestTake
        recentTakes = takesStore.recentTakes
    }

    public func dismissLatestTakeCard() {
        takesStore.dismissLatestTakeBanner()
        latestTake = nil
    }

    public func openTakeFile(_ take: CompletedTakeRecord) {
        let url = URL(fileURLWithPath: take.outputFileURLPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.open(url)
    }

    public func revealTakeInFinder(_ take: CompletedTakeRecord) {
        let url = URL(fileURLWithPath: take.outputFileURLPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func requestMoveTakeToTrash(_ take: CompletedTakeRecord) {
        takePendingTrashConfirmation = take
    }

    public func confirmMoveTakeToTrash() {
        guard let target = takePendingTrashConfirmation else { return }
        takePendingTrashConfirmation = nil
        do {
            try takesStore.removeTake(id: target.id, moveFilesToTrash: true)
            latestTake = takesStore.latestTake
            recentTakes = takesStore.recentTakes
        } catch {
            activeBanner = StudioStatusBanner(severity: .error, message: error.localizedDescription)
        }
    }

    public func dismissMoveTakeToTrash() {
        takePendingTrashConfirmation = nil
    }

    // MARK: Incomplete Takes Journal Actions (Retry / Defer / Delete)

    public func refreshIncompleteTakes() {
        incompleteTakes = incompleteJournal.entries
    }

    public func retryIncompleteTake(id: UUID) async {
        guard let entry = incompleteJournal.entry(forID: id) else { return }
        incompleteJournal.markRetrying(id: id)
        incompleteTakes = incompleteJournal.entries

        // If the video file was already fully transferred locally before muxing interrupted, assemble directly!
        if let localVideoPath = entry.localPartialVideoPath,
           FileManager.default.fileExists(atPath: localVideoPath),
           entry.expectedBytes > 0,
           entry.transferredBytes >= entry.expectedBytes {
            let url = URL(fileURLWithPath: localVideoPath)
            let syntheticOffer = FileTransferOffer(
                transferID: entry.id,
                takeName: entry.takeName,
                fileName: url.lastPathComponent,
                purpose: .originalTakeVideoToMac,
                totalBytes: entry.expectedBytes,
                sha256Hex: entry.expectedSHA256Hex ?? ""
            )
            pendingRemoteTake = PendingRemoteTakeContext(
                takeID: entry.id,
                takeBaseName: RecordingSaveOptions.sanitizeFileNamePrefix(entry.takeName),
                captureParameters: captureParameters,
                cropKeyframes: entry.cropKeyframes,
                saveOptions: saveOptions,
                driftPPM: peerNode.clockSyncEngine.driftPPM
            )
            await assembleReceivedIPhoneTakeOnMac(offer: syntheticOffer, sourceVideoURL: url)
            return
        }

        if let session = peerNode.activeSession {
            session.sendControl(
                .resumeTransferRequest(
                    ResumeTransferRequest(transferID: entry.id, fromOffset: entry.transferredBytes)
                )
            )
            activeBanner = StudioStatusBanner(
                severity: .info,
                message: tr(.statusTransferResumingFormat, DiskSpaceMonitor.formatByteCount(entry.transferredBytes))
            )
        } else {
            await manualReconnect()
        }
    }

    public func deferIncompleteTake(id: UUID) {
        incompleteJournal.markDeferred(id: id)
        incompleteTakes = incompleteJournal.entries
    }

    public func requestDeleteIncompleteTake(_ entry: IncompleteTakeEntry) {
        incompleteTakePendingDeleteConfirmation = entry
    }

    public func confirmDeleteIncompleteTake() {
        guard let entry = incompleteTakePendingDeleteConfirmation else { return }
        incompleteTakePendingDeleteConfirmation = nil
        incompleteJournal.deleteEntry(id: entry.id, removePartialFiles: true)
        incompleteTakes = incompleteJournal.entries
    }

    public func dismissDeleteIncompleteTake() {
        incompleteTakePendingDeleteConfirmation = nil
    }

    // MARK: Built-In Mac NLE Editor Launchers & Import

    public func openTakeInEditor(_ take: CompletedTakeRecord) async {
        let videoURL = URL(fileURLWithPath: take.outputFileURLPath)
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            activeBanner = StudioStatusBanner(severity: .error, message: "Missing video file: \(take.displayName)")
            return
        }
        await openVideoFileInEditor(at: videoURL, companionStems: take.stemFilePaths)
    }

    public func openVideoFileInEditor(
        at sourceURL: URL,
        companionStems: [TakeStemDescriptor] = [],
        discoverSystemAudioUnits: Bool = true
    ) async {
        do {
            let stagingDir = storageDirectoryURL.appendingPathComponent("EditorStaging", isDirectory: true)
            let validStems = companionStems.filter { FileManager.default.fileExists(atPath: $0.filePath) }
            let pkg = try await photosMediaService.prepareImportedVideoForMacEditing(
                sourceVideoURL: sourceURL,
                stagingDirectoryURL: stagingDir,
                companionStems: validStems
            )
            activeNLEViewModel?.shutdown()
            let vm = StudioNLEViewModel(
                project: pkg.projectModel,
                sourceMetrics: pkg.metrics,
                discoverSystemAudioUnits: discoverSystemAudioUnits
            )
            vm.exportVideoCodec = captureParameters.codec
            vm.exportBitrateMbps = captureParameters.targetBitrateMbps
            vm.exportAudioFormat = mixerState.masterAudioFormat
            vm.exportSampleRate = mixerState.masterSampleRate
            vm.onExportCompleted = { [weak self] exportedTake in
                self?.registerCompletedTake(exportedTake)
            }
            activeNLEViewModel = vm
            isShowingTakesPopover = false
            await vm.prepareInitialPlaybackGraph()
        } catch {
            activeBanner = StudioStatusBanner(severity: .error, message: error.localizedDescription)
        }
    }

    public func closeNLEEditor() {
        activeNLEViewModel?.shutdown()
        activeNLEViewModel = nil
    }

    public func promptImportVideoForEditor() {
        let panel = NSOpenPanel()
        panel.title = tr(.importVideoFromIPhonePhotosButton)
        panel.allowedContentTypes = [.movie, .quickTimeMovie, .mpeg4Movie, .audiovisualContent]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await openVideoFileInEditor(at: url)
            }
        }
    }

    // MARK: - Banner Retry & Dismiss

    public func retryActiveBannerAction() {
        guard let tag = activeBanner?.retryActionTag else { return }
        switch tag {
        case .reconnectPeer:
            Task { await manualReconnect() }
        case .retryIncompleteTake(let id):
            Task { await retryIncompleteTake(id: id) }
        case .refreshCameraDevices:
            refreshDevices()
            activeBanner = nil
        }
    }

    public func dismissActiveBanner() {
        activeBanner = nil
    }

    // MARK: - Live Diagnostics & Atomic Monitor PNG Snapshot

    private func startLiveDiagnosticsMonitor() {
        liveDiagnosticsTask?.cancel()
        liveDiagnosticsTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            while !Task.isCancelled {
                guard let self else { break }
                self.writeLiveDiagnosticsSnapshot()
                let cg = self.regenerateCGImageFromLatestPixelBufferIfAvailable() ?? self.currentFullFrameCGImage
                if let cg {
                    self.maybeWriteMonitorFrameSnapshot(cg)
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func maybeWriteMonitorFrameSnapshot(_ cgImage: CGImage) {
        let nowMono = ClockSyncEngine.monotonicSeconds()
        guard (nowMono - lastMonitorFrameSnapshotSeconds) >= 1.5 else { return }
        lastMonitorFrameSnapshotSeconds = nowMono

        let finalURL = storageDirectoryURL.appendingPathComponent("latest_monitor_frame.png")
        let tmpURL = storageDirectoryURL.appendingPathComponent(".latest_monitor_frame.tmp.png")
        diagnosticsWriteQueue.async {
            guard let dest = CGImageDestinationCreateWithURL(tmpURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else {
                try? FileManager.default.removeItem(at: tmpURL)
                return
            }
            if FileManager.default.fileExists(atPath: finalURL.path) {
                _ = try? FileManager.default.replaceItemAt(finalURL, withItemAt: tmpURL)
            } else {
                try? FileManager.default.moveItem(at: tmpURL, to: finalURL)
            }
        }
    }

    private func writeLiveDiagnosticsSnapshot() {
        let rxMetrics = lanvidReceiver?.currentMetrics()
        let peerStatusString: String
        switch peerConnectionStatus {
        case .disconnected: peerStatusString = "disconnected"
        case .connecting: peerStatusString = "connecting"
        case .awaitingPIN: peerStatusString = "awaitingPIN"
        case .connected(let id, let name): peerStatusString = "connected(\(id), \(name))"
        }

        let payload: [String: Any] = [
            "timestampISO8601": ISO8601DateFormatter().string(from: Date()),
            "peerConnectionStatus": peerStatusString,
            "selectedSourceID": selectedSourceID,
            "isRemoteIPhoneSelected": isRemoteIPhoneSelected,
            "transportMode": previewTelemetry.transportMode.rawValue,
            "actualWidth": previewTelemetry.actualWidth,
            "actualHeight": previewTelemetry.actualHeight,
            "actualFPS": previewTelemetry.actualFPS,
            "networkBitrateLabel": previewTelemetry.networkBitrate.formattedLabel(using: l10n),
            "lanvidPacketsTotal": rxMetrics?.packetsTotal ?? 0,
            "lanvidFramesTotal": rxMetrics?.framesTotal ?? 0,
            "decodedLANVidFrameCount": previewDecoder?.decodedLANVidFrameCount ?? 0,
            "activeBannerMessage": activeBanner?.message ?? NSNull(),
            "localMacCameraNames": localMacCameraSources.map(\.displayName),
            "availableAudioInputNames": mixerState.availableInputDevices.map(\.name),
            "hasCurrentMonitorImage": currentFullFrameCGImage != nil
        ]

        let destURL = storageDirectoryURL.appendingPathComponent("live_diagnostics.json")
        diagnosticsWriteQueue.async {
            guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
                return
            }
            try? jsonData.write(to: destURL, options: .atomic)
        }
    }
}

extension TakeAssembler {
    fileprivate static func resolveUniqueNamePreview(prefix: String, inFolder folderURL: URL) -> String {
        let clean = RecordingSaveOptions.sanitizeFileNamePrefix(prefix)
        let firstCandidate = folderURL.appendingPathComponent("\(clean).mov")
        if !FileManager.default.fileExists(atPath: firstCandidate.path) {
            return clean
        }
        var counter = 2
        while counter < 10_000 {
            let numbered = String(format: "%@_%03d", clean, counter)
            let candidate = folderURL.appendingPathComponent("\(numbered).mov")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return numbered
            }
            counter += 1
        }
        return "\(clean)_\(Int(Date().timeIntervalSince1970))"
    }
}
#endif

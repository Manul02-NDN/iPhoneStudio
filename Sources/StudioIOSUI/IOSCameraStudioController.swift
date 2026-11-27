import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
import CryptoKit
import Observation
import StudioCore
import StudioLANVid
import StudioMedia
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Supporting Controller Value Types

public struct PendingPairingPrompt: Identifiable, Equatable, Sendable {
    public var id: String { "\(requestingMacName)-\(pinCode)" }
    public var pinCode: String
    public var requestingMacName: String
    public var receivedAt: Date
    public var isConfirmedVisibleOnPhone: Bool

    public init(
        pinCode: String,
        requestingMacName: String,
        receivedAt: Date = Date(),
        isConfirmedVisibleOnPhone: Bool = false
    ) {
        self.pinCode = pinCode
        self.requestingMacName = requestingMacName
        self.receivedAt = receivedAt
        self.isConfirmedVisibleOnPhone = isConfirmedVisibleOnPhone
    }
}

public struct IOSStatusBannerMessage: Identifiable, Equatable, Sendable {
    public enum Severity: String, Codable, Equatable, Sendable {
        case info
        case success
        case warning
        case error
    }

    public var id: UUID
    public var severity: Severity
    public var message: String
    public var retryIncompleteTakeID: UUID?
    public var canRetryReconnect: Bool

    public init(
        id: UUID = UUID(),
        severity: Severity,
        message: String,
        retryIncompleteTakeID: UUID? = nil,
        canRetryReconnect: Bool = false
    ) {
        self.id = id
        self.severity = severity
        self.message = message
        self.retryIncompleteTakeID = retryIncompleteTakeID
        self.canRetryReconnect = canRetryReconnect
    }
}

// MARK: - Complete iPhone Studio Camera Controller (`IOSCameraStudioController`)

@Observable
@MainActor
public final class IOSCameraStudioController {
    // UserDefaults Keys (strictly matching cross-device contract)
    public static let deviceIDDefaultsKey = "studio.ios.deviceID"
    public static let displayNameDefaultsKey = "studio.ios.displayName"
    public static let captureParamsDefaultsKey = "studio.ios.captureParameters"
    public static let publicLANVidPresetDefaultsKey = "studio.ios.publicLANVidPreset"
    public static let publicLANVidPortDefaultsKey = "studio.ios.publicLANVidPort"
    public static let publicLANVidHostDefaultsKey = "studio.ios.publicLANVidHost"
    public static let saveDestinationDefaultsKey = "studio.ios.saveDestination"
    public static let previewFramingDefaultsKey = "studio.ios.previewFraming"

    // Core Services & Engines
    public let userDefaults: UserDefaults
    public let l10n: LocalizationManager
    public let storageDirectoryURL: URL
    public let recordingsStagingDirectoryURL: URL
    public let finalizedGalleryDirectoryURL: URL
    public let incomingFilesDirectoryURL: URL

    public let deviceID: String
    public private(set) var displayName: String

    public let trustStore: PairingTrustStore
    public let incompleteJournal: IncompleteTakesJournal
    public let takesStore: TakesStore
    public let diskSpaceMonitor: DiskSpaceMonitor
    public let peerNode: StudioPeerNode
    public let advertiser: BonjourAdvertiserService

    public let cameraManager: CameraCaptureManager
    public let micStreamer: MicrophoneCaptureStreamer
    public let publicBroadcaster: LANVidPublicBroadcaster
    public let photosService: PhotosMediaService
    public let cropKeyframeRecorder = CropKeyframeRecorder()

    // Observable UI State
    public private(set) var capabilityMatrix: CameraCapabilityMatrix
    public private(set) var captureParameters: CaptureParameters
    public var previewFramingMode: CameraPreviewFramingMode {
        didSet {
            userDefaults.set(previewFramingMode.rawValue, forKey: Self.previewFramingDefaultsKey)
        }
    }

    public private(set) var connectionStatus: StudioPeerNode.ConnectionStatus = .disconnected
    public private(set) var activeRouteCategory: RouteInterfaceCategory = .wifi
    public private(set) var trustedMacRecords: [TrustedPeerRecord] = []
    public var pendingPairingRequest: PendingPairingPrompt?
    public var isPairingModalPresented: Bool = false

    public private(set) var pairedPreviewPreset: PreviewPreset = .p1080Detailed
    public private(set) var previewMatchesRecordingQuality: Bool = false
    public private(set) var previewLatencyConfig: PreviewLatencyConfig = PreviewLatencyConfig()
    public private(set) var pairedLANVidActive: Bool = false
    public private(set) var pairedLANVidUDPPort: UInt16 = 0
    public private(set) var pairedLANVidTelemetry: PreviewTelemetry = PreviewTelemetry(
        transportMode: .lanvidPrivate,
        requestedPreset: .p1080Detailed,
        effectivePreset: .p1080Detailed
    )

    public private(set) var publicLANVidConfig: PublicLANVidBroadcastConfig
    public private(set) var lastCopiedLANVidURL: String?

    public private(set) var cropRect: NormalizedCropRect = .fullFrame
    public private(set) var saveOptions: RecordingSaveOptions
    public private(set) var mixerState: MixerState
    public private(set) var latestMixerMeters: MixerLevelMeterFrame = MixerLevelMeterFrame()
    public private(set) var metronomeConfig: MetronomeConfiguration = MetronomeConfiguration()

    public private(set) var lifecycleState: RecordingLifecycleState = .idle {
        didSet {
            if case .idle = lifecycleState, oldValue != .idle {
                applyPendingAutoRotatedOrientationIfNeeded()
            }
        }
    }
    public private(set) var recordingElapsedSeconds: Double = 0.0
    public var isShowingCancelTakeConfirmation: Bool = false

    public private(set) var diskSpaceStatus: DiskSpaceStatus = .healthy(availableBytes: 50_000_000_000)
    public private(set) var incompleteTakes: [IncompleteTakeEntry] = []
    public private(set) var latestCompletedTake: CompletedTakeRecord?
    public var statusBanner: IOSStatusBannerMessage?

    public var isSettingsPresented: Bool = false
    public var selectedSettingsSection: IOSSettingsSection = .camera

    public private(set) var isTransferringPhotosVideoToMac: Bool = false
    public private(set) var photosVideoTransferMessage: String?

    public private(set) var latestLocalPreviewCGImage: CGImage?
    public private(set) var isHardwareCaptureActive: Bool = false

    // Internal Session & Recording Contexts
    public private(set) var pairedLANVidSender: LANVidSenderEngine?
    public private(set) var pairedLANVidConfiguration: LANVidSenderConfiguration?
    public private(set) var pairedLANVidSenderRelay: LANVidSenderLocalRelay?
    public private(set) var pairedLANVidUsingRelay: Bool = false
    private var pairedLANVidDestHost: String = ""
    private var pairedLANVidAdaptiveWiFiJitter: Bool = true
    private var lastNegotiatedLANVidSession: LANVidSessionNegotiation?
    private var pendingAutoRotatedOrientation: CaptureOrientation?
    #if os(iOS)
    private final class DeviceOrientationObserverBox: @unchecked Sendable {
        private let lock = NSLock()
        private var token: NSObjectProtocol?

        var hasToken: Bool { lock.withLock { token != nil } }

        func setToken(_ newToken: NSObjectProtocol?) {
            let old = lock.withLock { () -> NSObjectProtocol? in
                let prev = token
                token = newToken
                return prev
            }
            if let old { NotificationCenter.default.removeObserver(old) }
        }

        func clear() { setToken(nil) }

        deinit { clear() }
    }

    private var didBeginDeviceOrientationNotifications: Bool = false
    @ObservationIgnored
    private let deviceOrientationObserverBox = DeviceOrientationObserverBox()
    #endif
    private let diagnosticsWriteQueue = DispatchQueue(
        label: "com.pashamac.iphonestudio.ios.diagnostics",
        qos: .utility
    )
    private var telemetryTimerTask: Task<Void, Never>?
    private var recordingElapsedTimerTask: Task<Void, Never>?

    private var statePriorToCancelConfirmation: RecordingLifecycleState?
    private var activeRecordingTakeID: UUID?
    private var activeLocalVideoTempURL: URL?
    private var activeLocalMicTempURL: URL?
    private var recordingWallStartMonotonic: Double?
    private var recordingAccumulatedBeforePause: Double = 0.0

    private struct PendingGalleryMixContext {
        let takeID: UUID
        let localVideoURL: URL
        let fallbackLocalMicURL: URL?
        let captureParameters: CaptureParameters
        let cropKeyframes: [CropKeyframe]
        let takePrefix: String
    }
    private var awaitingMacGalleryMixTakeID: UUID?
    private var pendingGalleryMixContext: PendingGalleryMixContext?
    private var stagedEarlyMacMixAudioURL: URL?

    private let previewCIContext = PixelBufferScaler.makeDefaultRec709CIContext()
    private let frameIngestQueue = DispatchQueue(
        label: "com.pashamac.iphonestudio.ios.frameingest",
        qos: .userInteractive
    )

    // MARK: - Initialization

    public init(
        userDefaults: UserDefaults = .standard,
        localizationManager: LocalizationManager? = nil,
        storageDirectoryURL: URL? = nil,
        diskSpaceMonitor: DiskSpaceMonitor = DiskSpaceMonitor(),
        photosService: PhotosMediaService = PhotosMediaService(),
        bonjourPort: UInt16 = 0,
        autoStartNetworkServices: Bool = true,
        autoStartHardwareCapture: Bool = false
    ) {
        self.userDefaults = userDefaults
        if let localizationManager {
            self.l10n = localizationManager
        } else if userDefaults === UserDefaults.standard {
            self.l10n = LocalizationManager.shared
        } else {
            self.l10n = LocalizationManager(userDefaults: userDefaults)
        }

        let rootDir = storageDirectoryURL
            ?? SetupStore.defaultApplicationSupportDirectory().appendingPathComponent("iOSCamera", isDirectory: true)
        self.storageDirectoryURL = rootDir
        self.recordingsStagingDirectoryURL = rootDir.appendingPathComponent("StagingTakes", isDirectory: true)
        self.finalizedGalleryDirectoryURL = rootDir.appendingPathComponent("GalleryFinalized", isDirectory: true)
        self.incomingFilesDirectoryURL = rootDir.appendingPathComponent("IncomingFromMac", isDirectory: true)

        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.recordingsStagingDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.finalizedGalleryDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.incomingFilesDirectoryURL, withIntermediateDirectories: true)

        // 1. Persist / Load iPhone Device ID & Editable Display Name
        let resolvedDeviceID: String
        if let savedID = userDefaults.string(forKey: Self.deviceIDDefaultsKey), !savedID.isEmpty {
            resolvedDeviceID = savedID
        } else {
            let freshID = "ios-\(UUID().uuidString.lowercased())"
            userDefaults.set(freshID, forKey: Self.deviceIDDefaultsKey)
            resolvedDeviceID = freshID
        }
        self.deviceID = resolvedDeviceID

        let resolvedDisplayName: String
        if let savedName = userDefaults.string(forKey: Self.displayNameDefaultsKey),
           !savedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedDisplayName = savedName.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let defaultName = Self.defaultDeviceDisplayName()
            userDefaults.set(defaultName, forKey: Self.displayNameDefaultsKey)
            resolvedDisplayName = defaultName
        }
        self.displayName = resolvedDisplayName

        // 2. Trust Store, Incomplete Journal, Disk Space & Peer Node
        let trust = PairingTrustStore(directoryURL: rootDir, enableSystemKeychain: false)
        let journal = IncompleteTakesJournal(directoryURL: rootDir)
        let takes = TakesStore(directoryURL: rootDir)
        self.trustStore = trust
        self.incompleteJournal = journal
        self.takesStore = takes
        self.diskSpaceMonitor = diskSpaceMonitor
        self.photosService = photosService

        self.trustedMacRecords = trust.allTrustedPeers
        self.incompleteTakes = journal.entries
        self.latestCompletedTake = takes.latestTake
        self.diskSpaceStatus = diskSpaceMonitor.evaluateStatus(forDirectoryURL: self.recordingsStagingDirectoryURL)

        let peer = StudioPeerNode(
            deviceID: resolvedDeviceID,
            displayName: resolvedDisplayName,
            trustStore: trust,
            incompleteJournal: journal,
            destinationDirectoryURL: self.incomingFilesDirectoryURL
        )
        self.peerNode = peer

        let initialHint = trust.allTrustedPeers.first?.peerDeviceID
        let bonjourAdv = BonjourAdvertiserService(
            deviceID: resolvedDeviceID,
            displayName: resolvedDisplayName,
            pairedMacHint: initialHint,
            port: bonjourPort
        )
        self.advertiser = bonjourAdv

        // 3. Public LANVid Broadcaster, Camera Engine & Microphone Streamer
        let savedPublicPreset = userDefaults.string(forKey: Self.publicLANVidPresetDefaultsKey)
            .flatMap { PreviewPreset(rawValue: $0) } ?? .p1080Detailed
        let savedPortInt = userDefaults.integer(forKey: Self.publicLANVidPortDefaultsKey)
        let savedPublicPort: UInt16 = (savedPortInt > 0 && savedPortInt <= 65535)
            ? UInt16(savedPortInt)
            : 5000
        let savedPublicHost = userDefaults.string(forKey: Self.publicLANVidHostDefaultsKey) ?? ""

        let initialPublicConfig = PublicLANVidBroadcastConfig(
            isEnabled: false,
            preset: savedPublicPreset,
            codec: .hevc,
            targetHost: savedPublicHost,
            targetPort: savedPublicPort
        )
        let pubBroadcaster = LANVidPublicBroadcaster(initialConfig: initialPublicConfig)
        self.publicBroadcaster = pubBroadcaster
        self.publicLANVidConfig = pubBroadcaster.config

        let camManager = CameraCaptureManager(initialPreset: .p1080Detailed)
        camManager.previewEncoder.publicBroadcaster = pubBroadcaster
        self.cameraManager = camManager
        self.micStreamer = MicrophoneCaptureStreamer(streamID: 1)

        #if os(iOS)
        let matrix = camManager.capabilityMatrix
        #else
        // When running StudioIOSTests on macOS, expose the full iPhone Pro physical lens capability matrix!
        let matrix = camManager.capabilityMatrix.isMacCamera
            ? CameraCapabilityMatrix.defaultIPhoneProMatrix(sourceID: resolvedDeviceID)
            : camManager.capabilityMatrix
        #endif
        self.capabilityMatrix = matrix

        let initialCaptureParams: CaptureParameters
        if let data = userDefaults.data(forKey: Self.captureParamsDefaultsKey),
           let decoded = try? JSONDecoder().decode(CaptureParameters.self, from: data) {
            initialCaptureParams = matrix.validatedParameters(decoded)
        } else {
            initialCaptureParams = matrix.validatedParameters(CaptureParameters())
        }
        self.captureParameters = initialCaptureParams
        pubBroadcaster.updateCodec(initialCaptureParams.codec)
        self.publicLANVidConfig = pubBroadcaster.config
        #if os(iOS)
        _ = camManager.applyCaptureParameters(initialCaptureParams)
        #else
        camManager.previewEncoder.codec = initialCaptureParams.codec
        camManager.previewEncoder.syncStreamProfile(
            preset: .p1080Detailed,
            orientation: initialCaptureParams.orientation,
            matchRecording: false,
            recordingParameters: initialCaptureParams
        )
        #endif

        if let framingRaw = userDefaults.string(forKey: Self.previewFramingDefaultsKey),
           let framing = CameraPreviewFramingMode(rawValue: framingRaw) {
            self.previewFramingMode = framing
        } else {
            self.previewFramingMode = .aspectFill
        }

        var initialSaveOpts = RecordingSaveOptions(destination: .iPhonePhotos)
        if let savedDestRaw = userDefaults.string(forKey: Self.saveDestinationDefaultsKey),
           let savedDest = SaveDestination(rawValue: savedDestRaw) {
            initialSaveOpts.destination = savedDest
        } else if !trust.allTrustedPeers.isEmpty {
            initialSaveOpts.destination = .macFolder
        }
        self.saveOptions = initialSaveOpts

        self.mixerState = MixerState(
            sources: [
                MixerSourceChannel(
                    deviceID: AudioDeviceDescriptor.defaultIPhoneMicrophone.id,
                    deviceName: AudioDeviceDescriptor.defaultIPhoneMicrophone.name,
                    inputSelection: AudioDeviceDescriptor.defaultIPhoneMicrophone.monoInputs.first
                        ?? .mono(channelIndex1Based: 1, systemName: "iPhone Mic")
                )
            ],
            availableInputDevices: [.defaultIPhoneMicrophone]
        )

        wireCallbacks()

        if autoStartNetworkServices {
            startNetworkServices()
        }
        if autoStartHardwareCapture {
            Task {
                await requestPermissionsAndStartHardwareCapture()
            }
        }
    }

    deinit {}

    public func shutdown() {
        #if os(iOS)
        deviceOrientationObserverBox.clear()
        if didBeginDeviceOrientationNotifications {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            didBeginDeviceOrientationNotifications = false
        }
        #endif
        telemetryTimerTask?.cancel()
        telemetryTimerTask = nil
        recordingElapsedTimerTask?.cancel()
        recordingElapsedTimerTask = nil
        teardownPairedLANVidSession()
        publicBroadcaster.stop()
        advertiser.stop()
        peerNode.stopAll()
        micStreamer.stopHardwareCapture()
        cameraManager.stopSession()
        cameraManager.previewEncoder.shutdown()
        isHardwareCaptureActive = false
    }

    // MARK: - Default Display Name Helper

    private static func defaultDeviceDisplayName() -> String {
        #if canImport(UIKit)
        let raw = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "iPhone Studio Camera" : raw
        #else
        return "iPhone Studio Camera"
        #endif
    }

    // MARK: - Internal Callback Wiring

    private func wireCallbacks() {
        let peer = self.peerNode
        advertiser.onIncomingConnection = { [weak peer] conn in
            peer?.acceptIncomingConnection(conn)
        }

        peerNode.onPINDisplayRequested = { [weak self] pin, macName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingPairingRequest = PendingPairingPrompt(
                    pinCode: pin,
                    requestingMacName: macName,
                    isConfirmedVisibleOnPhone: false
                )
                self.isPairingModalPresented = true
            }
        }

        peerNode.onConnectionStatusChanged = { [weak self] newStatus in
            Task { @MainActor [weak self] in
                self?.handlePeerConnectionStatusChanged(newStatus)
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

        publicBroadcaster.onConfigChanged = { [weak self] cfg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.publicLANVidConfig = cfg
                if self.isConnected {
                    self.peerNode.activeSession?.sendControl(.updatePublicLANVidConfig(cfg))
                }
            }
        }

        let pubBroadcasterRef = self.publicBroadcaster
        micStreamer.onLiveAudioPacket = { [weak peer, weak pubBroadcasterRef] packet in
            peer?.activeSession?.sendLiveAudioPacket(packet)
            if let pubBroadcasterRef, pubBroadcasterRef.config.isEnabled {
                let tsUs: UInt32 = (packet.captureTimestampSeconds.isFinite && packet.captureTimestampSeconds >= 0)
                    ? UInt32(truncatingIfNeeded: UInt64(packet.captureTimestampSeconds * 1_000_000.0))
                    : 0
                pubBroadcasterRef.pushAudioFloat32(
                    packet.interleavedSamples,
                    sampleRate: Int(packet.sampleRate),
                    channels: min(2, max(1, Int(packet.channelCount))),
                    timestampUs: tsUs
                )
            }
        }

        cameraManager.onJPEGFallbackPacketGenerated = { [weak peer] jpegPacket in
            peer?.activeSession?.sendControl(.jpegFallbackFrame(jpegPacket))
        }

        cameraManager.onActiveRecordingFrameTimestamp = { [weak self] elapsed in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .recording(let takeID, _) = self.lifecycleState {
                    self.recordingElapsedSeconds = max(self.recordingElapsedSeconds, elapsed)
                    self.lifecycleState = .recording(takeID: takeID, elapsedSeconds: self.recordingElapsedSeconds)
                }
            }
        }

        cameraManager.onAutoRotatedOrientationChanged = { [weak self] nextOrientation in
            Task { @MainActor [weak self] in
                self?.handleHardwareAutoRotatedOrientation(nextOrientation)
            }
        }

        #if os(iOS)
        if !didBeginDeviceOrientationNotifications {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            didBeginDeviceOrientationNotifications = true
        }
        if !deviceOrientationObserverBox.hasToken {
            let token = NotificationCenter.default.addObserver(
                forName: UIDevice.orientationDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let devOrient = UIDevice.current.orientation
                Task { @MainActor [weak self] in
                    self?.handleUIDeviceOrientationChanged(devOrient)
                }
            }
            deviceOrientationObserverBox.setToken(token)
        }
        #endif

        #if !os(iOS) || targetEnvironment(simulator)
        cameraManager.onLocalPreviewFrame = { [weak self] box, _ in
            guard let self else { return }
            let ci = CIImage(cvPixelBuffer: box.pixelBuffer)
            let cs = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
            if let cg = self.previewCIContext.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: cs) {
                Task { @MainActor [weak self] in
                    self?.latestLocalPreviewCGImage = cg
                }
            }
        }
        #endif
    }

    // MARK: - Network & Hardware Startup

    public func startNetworkServices() {
        do {
            try advertiser.start()
        } catch {
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: l10n.tr(.errorNetworkDisconnected)
            )
        }
        advertiser.refreshNetworkState()
        startPeriodicTelemetryMonitor()
    }

    public func refreshNetworkAndHardwareOnForeground() async {
        startNetworkServices()
        advertiser.refreshNetworkState()
        await ensureHardwareCaptureRunning()
    }

    public func requestPermissionsAndStartHardwareCapture() async {
        #if os(iOS)
        let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let videoGranted: Bool
        if videoStatus == .authorized {
            videoGranted = true
        } else if videoStatus == .notDetermined {
            videoGranted = await AVCaptureDevice.requestAccess(for: .video)
        } else {
            videoGranted = false
        }

        let audioStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let audioGranted: Bool
        if audioStatus == .authorized {
            audioGranted = true
        } else if audioStatus == .notDetermined {
            audioGranted = await AVCaptureDevice.requestAccess(for: .audio)
        } else {
            audioGranted = false
        }

        if videoGranted {
            _ = cameraManager.refreshAvailableCameras()
            capabilityMatrix = cameraManager.capabilityMatrix
            captureParameters = cameraManager.applyCaptureParameters(captureParameters)
            cameraManager.startSession()
            isHardwareCaptureActive = true
        } else {
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: l10n.tr(.errorCameraUnavailable)
            )
        }

        if audioGranted {
            try? micStreamer.startHardwareCapture()
        }
        #else
        isHardwareCaptureActive = true
        #endif
    }

    public func ensureHardwareCaptureRunning() async {
        #if os(iOS)
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
           !cameraManager.captureSession.isRunning {
            if cameraManager.captureSession.inputs.isEmpty {
                _ = cameraManager.refreshAvailableCameras()
                capabilityMatrix = cameraManager.capabilityMatrix
                captureParameters = cameraManager.applyCaptureParameters(captureParameters)
            }
            cameraManager.startSession()
            isHardwareCaptureActive = true
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           !micStreamer.isHardwareCaptureRunning {
            try? micStreamer.startHardwareCapture()
        }
        #endif
    }

    private func startPeriodicTelemetryMonitor() {
        telemetryTimerTask?.cancel()
        telemetryTimerTask = Task { @MainActor [weak self] in
            var tickCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { break }
                if let sender = self.pairedLANVidSender, self.pairedLANVidActive {
                    self.pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: self.pairedPreviewPreset)
                }
                tickCount += 1
                if tickCount == 1 || tickCount % 3 == 0 {
                    self.writeLiveDiagnosticsSnapshot()
                }
                if tickCount % 10 == 0 {
                    self.refreshLiveTelemetryAndDiskHealth()
                }
            }
        }
    }

    private func writeLiveDiagnosticsSnapshot() {
        let senderMetrics = pairedLANVidSender?.currentMetrics()
        let connDesc: String
        switch connectionStatus {
        case .disconnected: connDesc = "disconnected"
        case .connecting: connDesc = "connecting"
        case .awaitingPIN: connDesc = "awaitingPIN"
        case .connected(let id, let name): connDesc = "connected(\(id), \(name))"
        }
        let payload: [String: Any] = [
            "timestampISO8601": ISO8601DateFormatter().string(from: Date()),
            "displayName": displayName,
            "isHardwareCaptureActive": isHardwareCaptureActive,
            "captureSessionRunning": cameraManager.captureSession.isRunning,
            "micCaptureRunning": micStreamer.isHardwareCaptureRunning,
            "connectionStatus": connDesc,
            "pairedLANVidActive": pairedLANVidActive,
            "pairedLANVidDestHost": pairedLANVidDestHost,
            "pairedLANVidUsingRelay": pairedLANVidUsingRelay,
            "senderFramesTotal": senderMetrics?.framesTotal ?? 0,
            "senderPacketsTotal": senderMetrics?.packetsTotal ?? 0,
            "senderBitrateMbps": senderMetrics?.bitrateMbps ?? 0.0,
            "senderEncodeFPS": senderMetrics?.fps ?? 0.0,
            "senderEncodeMs": senderMetrics?.encodeMs ?? 0.0,
            "codecBackend": senderMetrics?.codecBackend ?? "",
            "senderDroppedStaleFrames": pairedLANVidSender?.droppedStaleFrames ?? 0,
            "cameraRawFPS": cameraManager.measuredIncomingCameraFPS,
            "sensorDiag": cameraManager.hardwareSensorDiagnosticSummary,
            "captureProfile": "\(captureParameters.resolution.rawValue)@\(captureParameters.fps)fps_\(captureParameters.targetBitrateMbps)Mbps",
            "previewProfile": previewMatchesRecordingQuality ? "matchRecording" : pairedPreviewPreset.rawValue,
            "remotePeerAddress": peerNode.activeRemoteHostAddress ?? "",
            "statusBannerMessage": statusBanner?.message ?? NSNull()
        ]
        let destURL = storageDirectoryURL.appendingPathComponent("ios_live_diagnostics.json")
        diagnosticsWriteQueue.async {
            guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
                return
            }
            try? jsonData.write(to: destURL, options: .atomic)
        }
    }

    public func refreshLiveTelemetryAndDiskHealth() {
        if let sender = pairedLANVidSender, pairedLANVidActive {
            pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: pairedPreviewPreset)
        }
        let disk = diskSpaceMonitor.evaluateStatus(forDirectoryURL: recordingsStagingDirectoryURL)
        diskSpaceStatus = disk

        switch disk {
        case .criticalInsufficientSpace(let avail, _):
            let formatted = DiskSpaceMonitor.formatByteCount(avail)
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: l10n.tr(.diskSpaceCriticalErrorFormat, formatted)
            )
            if lifecycleState.canStop {
                Task {
                    await stopRecording()
                }
            }
        case .lowSpaceWarning(let avail, _):
            if statusBanner == nil {
                let formatted = DiskSpaceMonitor.formatByteCount(avail)
                statusBanner = IOSStatusBannerMessage(
                    severity: .warning,
                    message: l10n.tr(.diskSpaceLowWarningFormat, formatted)
                )
            }
        case .healthy:
            break
        }
    }

    // MARK: - Language Selection (Section 10.6 — Independent iPhone Persistence!)

    public var selectedLanguage: StudioLanguage {
        get { l10n.language }
        set { l10n.language = newValue }
    }

    public func selectLanguage(_ language: StudioLanguage) {
        l10n.language = language
    }

    // MARK: - Connection, Display Name & Pairing Management (Section 1 & 10.5)

    public var isConnected: Bool {
        if case .connected = connectionStatus { return true }
        return false
    }

    public var connectedMacDisplayName: String? {
        if case .connected(_, let name) = connectionStatus {
            return name
        }
        return nil
    }

    /// Updates the editable iPhone Display Name, persisting it locally and immediately updating
    /// `StudioPeerNode` AND `BonjourAdvertiserService` TXT metadata + service name.
    public func updateDisplayName(_ newName: String) {
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        displayName = cleaned
        userDefaults.set(cleaned, forKey: Self.displayNameDefaultsKey)
        peerNode.setDisplayName(cleaned)
        let hint = trustStore.allTrustedPeers.first?.peerDeviceID
        advertiser.updateDisplayName(cleaned, pairedMacHint: hint)

        if isConnected {
            peerNode.activeSession?.sendControl(.stateSnapshot(makeCurrentStateSnapshot()))
        }
    }

    /// Confirms the displayed 6-digit pairing PIN on iPhone, keeping the modal/card active until Mac finishes verifying.
    public func acceptPendingPairingPrompt() {
        guard var prompt = pendingPairingRequest else { return }
        prompt.isConfirmedVisibleOnPhone = true
        pendingPairingRequest = prompt
    }

    /// Rejects an untrusted pairing attempt on iPhone by rotating the server PIN and closing any pending connection.
    public func rejectPendingPairingPrompt() {
        _ = peerNode.generateFreshServerPIN()
        peerNode.disconnectInitiatedByUser(reason: "Pairing declined on iPhone")
        pendingPairingRequest = nil
        isPairingModalPresented = false
    }

    /// Pre-generates or rotates a fresh 6-digit pairing code on iPhone for first-time pairing.
    @discardableResult
    public func regeneratePairingPIN() -> String {
        let fresh = peerNode.generateFreshServerPIN()
        if var prompt = pendingPairingRequest {
            prompt.pinCode = fresh
            pendingPairingRequest = prompt
        }
        return fresh
    }

    public func manualReconnectToTrustedMac() async {
        let hint = trustStore.allTrustedPeers.first?.peerDeviceID
        advertiser.updateDisplayName(displayName, pairedMacHint: hint)
        do {
            try await peerNode.manualReconnect()
        } catch {
            // When iPhone acts purely as Bonjour server, refreshing Bonjour TXT triggers Mac's auto-reconnect browser
            try? advertiser.start()
        }
    }

    public func disconnectFromMac() {
        teardownPairedLANVidSession()
        cameraManager.setEmitJPEGFallbackFrames(false)
        pendingPairingRequest = nil
        isPairingModalPresented = false
        peerNode.disconnectInitiatedByUser(reason: "User disconnected from iPhone")
        connectionStatus = .disconnected
    }

    public func resetTrustedPairing() {
        teardownPairedLANVidSession()
        cameraManager.setEmitJPEGFallbackFrames(false)
        pendingPairingRequest = nil
        isPairingModalPresented = false
        peerNode.resetPairingAndUnpair()
        advertiser.updatePairedMacHint(nil)
        trustedMacRecords = trustStore.allTrustedPeers
        connectionStatus = .disconnected
    }

    private func handlePeerConnectionStatusChanged(_ newStatus: StudioPeerNode.ConnectionStatus) {
        connectionStatus = newStatus
        trustedMacRecords = trustStore.allTrustedPeers
        incompleteTakes = incompleteJournal.entries

        switch newStatus {
        case .connected(let macID, _):
            pendingPairingRequest = nil
            isPairingModalPresented = false
            advertiser.updatePairedMacHint(macID)
            activeRouteCategory = Self.detectRouteCategory(forRemoteHost: peerNode.activeRemoteHostAddress)
            cameraManager.setEmitJPEGFallbackFrames(false)
            cameraManager.previewEncoder.forceNextKeyframe()
            Task { @MainActor [weak self] in
                await self?.ensureHardwareCaptureRunning()
            }
            peerNode.activeSession?.sendControl(.stateSnapshot(makeCurrentStateSnapshot()))

        case .disconnected:
            teardownPairedLANVidSession()
            cameraManager.setEmitJPEGFallbackFrames(false)
            // Sensible fallback (Section 5.6): if Mac disconnected while iPhone was waiting for
            // `.macMixedStereoAudioToIPhone`, immediately finalize & save to Photos using the local iPhone mic stem!
            if let pendingCtx = pendingGalleryMixContext {
                Task { @MainActor [weak self] in
                    await self?.finalizeGalleryMixContext(pendingCtx, macMixedAudioURL: nil)
                }
            }

        case .connecting, .awaitingPIN:
            break
        }
    }

    private static func detectRouteCategory(forRemoteHost remoteHost: String?) -> RouteInterfaceCategory {
        guard let host = remoteHost, !host.isEmpty else { return .wifi }
        if host == "127.0.0.1" || host == "::1" {
            return .loopback
        }
        if host.hasPrefix("169.254.") || host.contains("%bridge") || host.contains("%anpi") {
            return .wiredEthernetOrBridge
        }
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
            defer { freeifaddrs(first) }
            var cur: UnsafeMutablePointer<ifaddrs>? = first
            while let ifa = cur {
                let name = String(cString: ifa.pointee.ifa_name).lowercased()
                let flags = Int32(ifa.pointee.ifa_flags)
                if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                   let sa = ifa.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                    if name.hasPrefix("bridge") || name.hasPrefix("anpi") || name.hasPrefix("usb") {
                        return .wiredEthernetOrBridge
                    }
                }
                cur = ifa.pointee.ifa_next
            }
        }
        return .wifi
    }

    // MARK: - Paired Private LANVid Session Negotiation & Teardown

    private func makeLANVidSenderConfiguration(
        destinationHost: String,
        destinationPort: UInt16,
        preset: PreviewPreset,
        orientation: CaptureOrientation,
        codec: VideoCodecOption,
        fecGroupSize: Int,
        matchRecording: Bool,
        recordingParameters: CaptureParameters
    ) -> LANVidSenderConfiguration {
        let clampedPreset = preset.clamped(to: recordingParameters.resolution)
        let effectiveBitrateKbps = matchRecording
            ? UInt32(max(500, recordingParameters.targetBitrateMbps * 1000))
            : UInt32(max(250.0, clampedPreset.targetEncodeBitrateMbps * 1000.0))
        let effectiveFEC = LANVidSenderEngine.recommendedWiFiFECGroupSize(
            bitrateKbps: effectiveBitrateKbps,
            adaptiveWiFiJitter: fecGroupSize >= 4
        )
        // Always use hardware HEVC for paired LANVid preview transport (~2x smaller Wi-Fi payloads,
        // zero codec-switch encoder restarts; local MOV recording still uses `recordingParameters.codec`).
        let previewCodec: LANVidCodecKind = .h265
        let targetFPS = matchRecording ? min(120, max(15, recordingParameters.fps)) : min(60, max(15, recordingParameters.fps))
        return LANVidSenderConfiguration(
            destinationHost: destinationHost,
            destinationPort: destinationPort,
            preset: clampedPreset,
            orientation: orientation,
            codec: previewCodec,
            fecGroupSize: effectiveFEC,
            adaptiveQuality: false,
            overrideWidth: matchRecording ? recordingParameters.outputDimensions.width : nil,
            overrideHeight: matchRecording ? recordingParameters.outputDimensions.height : nil,
            overrideFPS: Double(targetFPS),
            overrideBitrateKbps: matchRecording ? effectiveBitrateKbps : nil,
            matchRecordingExactProfile: matchRecording
        )
    }

    private func reconfigureActiveLANVidSenderIfNeeded(
        for params: CaptureParameters,
        preset: PreviewPreset,
        matchRecording: Bool
    ) {
        let clampedPreset = preset.clamped(to: params.resolution)
        if pairedLANVidActive, !pairedLANVidDestHost.isEmpty, pairedLANVidUDPPort > 0 {
            pairedLANVidConfiguration = makeLANVidSenderConfiguration(
                destinationHost: pairedLANVidDestHost,
                destinationPort: pairedLANVidUDPPort,
                preset: clampedPreset,
                orientation: params.orientation,
                codec: params.codec,
                fecGroupSize: pairedLANVidAdaptiveWiFiJitter ? 4 : 2,
                matchRecording: matchRecording,
                recordingParameters: params
            )
        }
        // Never restart `LvSenderHandle` (`sender.start`) mid-stream: doing so resets `ext_frame_id` to 0
        // and causes FrameAssembler (`frame_diff <= 0`) to drop incoming frames! `UdpSender::send_frame_yuv420`
        // handles dimension transitions in-place via `ensure_video_encoder(width, height)`.
        syncActiveLANVidSenderProfile()
        pairedLANVidSender?.forceKeyframe()
        cameraManager.previewEncoder.forceNextKeyframe()
        if let sender = pairedLANVidSender, pairedLANVidActive {
            pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: clampedPreset)
        }
    }

    public func syncActiveLANVidSenderProfile() {
        let clampedPreset = pairedPreviewPreset.clamped(to: captureParameters.resolution)
        pairedPreviewPreset = clampedPreset
        cameraManager.previewEncoder.syncStreamProfile(
            preset: clampedPreset,
            orientation: captureParameters.orientation,
            matchRecording: previewMatchesRecordingQuality,
            recordingParameters: captureParameters
        )
        if let sender = pairedLANVidSender, pairedLANVidActive {
            pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: clampedPreset)
        }
    }

    public func setPreviewMatchesRecordingQuality(_ enabled: Bool) {
        guard previewMatchesRecordingQuality != enabled else { return }
        previewMatchesRecordingQuality = enabled
        reconfigureActiveLANVidSenderIfNeeded(
            for: captureParameters,
            preset: pairedPreviewPreset,
            matchRecording: enabled
        )
        pairedLANVidSender?.forceKeyframe()
        cameraManager.previewEncoder.forceNextKeyframe()
        if isConnected {
            peerNode.activeSession?.sendControl(.updatePreviewMatchRecording(enabled))
        }
    }

    public func setPreviewLatencyConfig(_ config: PreviewLatencyConfig) {
        guard previewLatencyConfig != config else { return }
        previewLatencyConfig = config
        if isConnected {
            peerNode.activeSession?.sendControl(.updatePreviewLatencyConfig(config))
        }
    }

    private func handleLANVidSessionNegotiationFromMac(_ neg: LANVidSessionNegotiation) {
        // Respond when Mac sends initial negotiation (senderUDPPort == 0, receiverUDPPort > 0)
        guard neg.senderUDPPort == 0, neg.receiverUDPPort > 0,
              let activeSession = peerNode.activeSession else {
            return
        }

        teardownPairedLANVidSession()
        self.lastNegotiatedLANVidSession = neg

        let clampedPreset = neg.preset.clamped(to: captureParameters.resolution)
        self.pairedPreviewPreset = clampedPreset
        self.previewMatchesRecordingQuality = neg.previewMatchesRecordingQuality
        self.previewLatencyConfig = neg.latencyConfig

        let localIPv4s = NetworkRoutePolicy.localRoutableIPv4Addresses()
        let directDestHost = Self.resolveDirectLANTargetHost(
            remoteHost: peerNode.activeRemoteHostAddress ?? "",
            candidateHosts: neg.candidateHosts,
            localIPv4s: localIPv4s
        )

        let sender = LANVidSenderEngine()
        var createdRelay: LANVidSenderLocalRelay?
        do {
            let effectiveDestHost: String
            let effectiveDestPort: UInt16
            let usingRelay: Bool
            let effectiveAdaptiveJitter: Bool

            if let directHost = directDestHost {
                effectiveDestHost = directHost
                effectiveDestPort = neg.receiverUDPPort
                usingRelay = false
                effectiveAdaptiveJitter = neg.adaptiveWiFiJitter
            } else {
                let relay = LANVidSenderLocalRelay()
                relay.onOutboundDatagram = { [weak activeSession] d in
                    activeSession?.sendLANVidDatagram(d)
                }
                try relay.start()
                peerNode.onLANVidDatagramReceived = { [weak relay] data in
                    relay?.deliverReturnDatagramFromReceiver(data)
                }
                createdRelay = relay
                effectiveDestHost = "127.0.0.1"
                effectiveDestPort = relay.localPort
                usingRelay = true
                effectiveAdaptiveJitter = false
            }

            let senderConfig = makeLANVidSenderConfiguration(
                destinationHost: effectiveDestHost,
                destinationPort: effectiveDestPort,
                preset: clampedPreset,
                orientation: captureParameters.orientation,
                codec: neg.codec,
                fecGroupSize: effectiveAdaptiveJitter ? 4 : 2,
                matchRecording: neg.previewMatchesRecordingQuality,
                recordingParameters: captureParameters
            )
            try sender.start(configuration: senderConfig)

            cameraManager.setEmitJPEGFallbackFrames(false)
            cameraManager.previewEncoder.codec = neg.codec
            cameraManager.previewEncoder.pairedSender = sender

            self.pairedLANVidSenderRelay = createdRelay
            self.pairedLANVidUsingRelay = usingRelay
            self.pairedLANVidSender = sender
            self.pairedLANVidConfiguration = senderConfig
            self.pairedLANVidDestHost = effectiveDestHost
            self.pairedLANVidAdaptiveWiFiJitter = effectiveAdaptiveJitter
            self.pairedLANVidUDPPort = effectiveDestPort
            self.pairedLANVidActive = true

            syncActiveLANVidSenderProfile()
            sender.forceKeyframe()
            cameraManager.previewEncoder.forceNextKeyframe()
            self.pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: clampedPreset)

            let reply = LANVidSessionNegotiation(
                streamID: neg.streamID,
                senderUDPPort: 1,
                receiverUDPPort: neg.receiverUDPPort,
                preset: clampedPreset,
                codec: neg.codec,
                candidateHosts: localIPv4s,
                adaptiveWiFiJitter: neg.adaptiveWiFiJitter,
                previewMatchesRecordingQuality: neg.previewMatchesRecordingQuality,
                recordingResolution: captureParameters.resolution,
                recordingFPS: captureParameters.fps,
                recordingBitrateMbps: captureParameters.targetBitrateMbps,
                latencyConfig: neg.latencyConfig
            )
            activeSession.sendControl(.negotiateLANVidSession(reply))
        } catch {
            sender.stop()
            createdRelay?.stop()
            peerNode.onLANVidDatagramReceived = nil
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: error.localizedDescription
            )
        }
    }

    private func switchPairedLANVidToLocalRelay() {
        guard let activeSession = peerNode.activeSession else { return }
        if pairedLANVidUsingRelay, pairedLANVidSenderRelay != nil, let sender = pairedLANVidSender, sender.isRunning {
            sender.forceKeyframe()
            cameraManager.previewEncoder.forceNextKeyframe()
            return
        }
        guard lastNegotiatedLANVidSession != nil else { return }

        cameraManager.previewEncoder.pairedSender = nil
        pairedLANVidSender?.stop()
        pairedLANVidSender = nil
        pairedLANVidConfiguration = nil
        pairedLANVidSenderRelay?.stop()
        pairedLANVidSenderRelay = nil

        let relay = LANVidSenderLocalRelay()
        relay.onOutboundDatagram = { [weak activeSession] d in
            activeSession?.sendLANVidDatagram(d)
        }
        let sender = LANVidSenderEngine()
        do {
            try relay.start()
            peerNode.onLANVidDatagramReceived = { [weak relay] data in
                relay?.deliverReturnDatagramFromReceiver(data)
            }
            let clampedPreset = pairedPreviewPreset.clamped(to: captureParameters.resolution)
            let senderConfig = makeLANVidSenderConfiguration(
                destinationHost: "127.0.0.1",
                destinationPort: relay.localPort,
                preset: clampedPreset,
                orientation: captureParameters.orientation,
                codec: captureParameters.codec,
                fecGroupSize: 2,
                matchRecording: previewMatchesRecordingQuality,
                recordingParameters: captureParameters
            )
            try sender.start(configuration: senderConfig)

            cameraManager.setEmitJPEGFallbackFrames(false)
            cameraManager.previewEncoder.codec = captureParameters.codec
            cameraManager.previewEncoder.pairedSender = sender

            self.pairedPreviewPreset = clampedPreset
            self.pairedLANVidSenderRelay = relay
            self.pairedLANVidUsingRelay = true
            self.pairedLANVidSender = sender
            self.pairedLANVidConfiguration = senderConfig
            self.pairedLANVidDestHost = "127.0.0.1"
            self.pairedLANVidAdaptiveWiFiJitter = false
            self.pairedLANVidUDPPort = relay.localPort
            self.pairedLANVidActive = true

            syncActiveLANVidSenderProfile()
            sender.forceKeyframe()
            cameraManager.previewEncoder.forceNextKeyframe()
            self.pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: clampedPreset)
        } catch {
            sender.stop()
            relay.stop()
            peerNode.onLANVidDatagramReceived = nil
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: error.localizedDescription
            )
        }
    }

    private static func resolveDirectLANTargetHost(
        remoteHost: String,
        candidateHosts: [String],
        localIPv4s: [String]
    ) -> String? {
        let trimmedRemote = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerRemote = trimmedRemote.lowercased()
        if trimmedRemote == "127.0.0.1"
            || trimmedRemote == "::1"
            || lowerRemote.hasPrefix("::ffff:127.") {
            return "127.0.0.1"
        }

        // Even when Bonjour TCP resolved over IPv6 link-local (`fe80::`), still resolve direct LAN IPv4
        // from Mac's advertised `candidateHosts` matching our local `/24` Wi-Fi subnet.
        if !lowerRemote.hasPrefix("169.254.") {
            let cleanedCandidates = candidateHosts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { isPrivateLANIPv4($0) }
            let localPrefixes = Set(
                localIPv4s
                    .filter { isPrivateLANIPv4($0) }
                    .compactMap { ipv4Slash24Prefix($0) }
            )
            if let matchingSubnetHost = cleanedCandidates.first(where: { cand in
                guard let p = ipv4Slash24Prefix(cand) else { return false }
                return localPrefixes.contains(p)
            }) {
                return matchingSubnetHost
            }
            if isPrivateLANIPv4(trimmedRemote) {
                return trimmedRemote
            }
            if let fallbackCandidate = cleanedCandidates.first {
                return fallbackCandidate
            }
        }

        return nil
    }

    private static func isPrivateLANIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              let b0 = UInt8(parts[0]),
              let b1 = UInt8(parts[1]),
              UInt8(parts[2]) != nil,
              UInt8(parts[3]) != nil else {
            return false
        }
        if b0 == 10 { return true }
        if b0 == 192 && b1 == 168 { return true }
        if b0 == 172 && (16...31).contains(b1) { return true }
        return false
    }

    private static func ipv4Slash24Prefix(_ ip: String) -> String? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else {
            return nil
        }
        return "\(parts[0]).\(parts[1]).\(parts[2])"
    }

    private func teardownPairedLANVidSession() {
        cameraManager.previewEncoder.pairedSender = nil
        peerNode.onLANVidDatagramReceived = nil
        pairedLANVidSender?.stop()
        pairedLANVidSender = nil
        pairedLANVidConfiguration = nil
        pairedLANVidSenderRelay?.stop()
        pairedLANVidSenderRelay = nil
        pairedLANVidUsingRelay = false
        lastNegotiatedLANVidSession = nil
        pairedLANVidDestHost = ""
        pairedLANVidUDPPort = 0
        pairedLANVidActive = false
    }

    // MARK: - Independent Public LANVid Broadcast (Section 3.6, 10.3, 10.4)

    public func setPublicLANVidEnabled(
        _ enabled: Bool,
        targetHost: String? = nil,
        targetPort: UInt16? = nil
    ) {
        if targetHost != nil || targetPort != nil {
            let resolvedHost = targetHost ?? publicLANVidConfig.targetHost
            let resolvedPort = targetPort ?? publicLANVidConfig.targetPort
            publicBroadcaster.setTargetReceiver(host: resolvedHost, port: resolvedPort)
            let updatedTargetCfg = publicBroadcaster.config
            userDefaults.set(updatedTargetCfg.targetHost, forKey: Self.publicLANVidHostDefaultsKey)
            userDefaults.set(Int(updatedTargetCfg.targetPort), forKey: Self.publicLANVidPortDefaultsKey)
            publicLANVidConfig = updatedTargetCfg
        }

        if enabled {
            publicBroadcaster.updateCodec(captureParameters.codec)
            publicBroadcaster.updatePreset(publicLANVidConfig.preset)
            publicBroadcaster.setEnabled(true)
            publicLANVidConfig = publicBroadcaster.config
            cameraManager.previewEncoder.forceNextKeyframe()
            if isConnected {
                peerNode.activeSession?.sendControl(.updatePublicLANVidConfig(publicLANVidConfig))
            }
        } else {
            publicBroadcaster.stop()
            publicLANVidConfig = publicBroadcaster.config
            if isConnected {
                peerNode.activeSession?.sendControl(.updatePublicLANVidConfig(publicLANVidConfig))
            }
        }
    }

    public func setPublicLANVidPreset(_ preset: PreviewPreset) {
        userDefaults.set(preset.rawValue, forKey: Self.publicLANVidPresetDefaultsKey)
        publicBroadcaster.updatePreset(preset)
        publicLANVidConfig = publicBroadcaster.config
        cameraManager.previewEncoder.forceNextKeyframe()
        if isConnected {
            peerNode.activeSession?.sendControl(.updatePublicLANVidConfig(publicLANVidConfig))
        }
    }

    public func setPublicLANVidTarget(host: String, port: UInt16) {
        publicBroadcaster.setTargetReceiver(host: host, port: port)
        let updated = publicBroadcaster.config
        userDefaults.set(updated.targetHost, forKey: Self.publicLANVidHostDefaultsKey)
        userDefaults.set(Int(updated.targetPort), forKey: Self.publicLANVidPortDefaultsKey)
        publicLANVidConfig = updated
        if isConnected {
            peerNode.activeSession?.sendControl(.updatePublicLANVidConfig(updated))
        }
    }

    @discardableResult
    public func scanPublicLANVidReceivers(discoveryPort: UInt16? = nil) async -> [DiscoveredLANVidReceiverInfo] {
        let discovered = await publicBroadcaster.scanReceivers(discoveryPort: discoveryPort)
        publicLANVidConfig = publicBroadcaster.config
        if isConnected {
            peerNode.activeSession?.sendControl(.updatePublicLANVidConfig(publicLANVidConfig))
        }
        return discovered
    }

    @discardableResult
    public func copyPublicLANVidURLToPasteboard(_ explicitURL: String? = nil) -> String? {
        let fallbackURLs = LANVidPublicBroadcaster.discoverAdvertisedLANVidURLs(
            targetHost: publicLANVidConfig.targetHost,
            targetPort: publicLANVidConfig.targetPort,
            discoveredReceivers: publicLANVidConfig.discoveredReceivers
        )
        guard let url = explicitURL ?? publicLANVidConfig.advertisedURLs.first ?? fallbackURLs.first else {
            return nil
        }
        #if canImport(UIKit)
        UIPasteboard.general.string = url
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        #endif
        lastCopiedLANVidURL = url
        return url
    }

    // MARK: - Camera Parameters, Physical Lenses, Bitrate & Zoom (Section 2 & 4.1)

    public var activePhysicalLens: PhysicalLens {
        capabilityMatrix.capabilities(forLensID: captureParameters.lensID)?.lens
            ?? capabilityMatrix.lenses.first
            ?? .defaultIPhoneWide
    }

    public var availableResolutionsForActiveLens: [CaptureResolution] {
        capabilityMatrix.availableResolutions(forLensID: captureParameters.lensID)
    }

    public var availableFPSForActiveSelection: [Int] {
        capabilityMatrix.availableFPS(
            forLensID: captureParameters.lensID,
            resolution: captureParameters.resolution
        )
    }

    public var availableCodecsForActiveLens: [VideoCodecOption] {
        capabilityMatrix.availableCodecs(forLensID: captureParameters.lensID)
    }

    public var availableBitratesMbpsForActiveSelection: [Int] {
        BitrateTable.availableMbps(
            codec: captureParameters.codec,
            resolution: captureParameters.resolution,
            fps: captureParameters.fps
        )
    }

    public func selectLens(_ lensID: String) {
        var next = captureParameters
        next.lensID = lensID
        if let newLens = capabilityMatrix.capabilities(forLensID: lensID)?.lens {
            next.cameraZoomFactor = newLens.clampZoom(1.0)
        }
        applyCaptureParameters(next, broadcastToPeer: true)
    }

    public func selectResolution(_ resolution: CaptureResolution) {
        var next = captureParameters
        next.resolution = resolution
        next.targetBitrateMbps = BitrateTable.defaultMbps(
            codec: next.codec,
            resolution: resolution,
            fps: next.fps
        )
        applyCaptureParameters(next, broadcastToPeer: true)
    }

    public func selectFPS(_ fps: Int) {
        var next = captureParameters
        next.fps = fps
        next.targetBitrateMbps = BitrateTable.nearestValidMbps(
            requested: next.targetBitrateMbps,
            codec: next.codec,
            resolution: next.resolution,
            fps: fps
        )
        applyCaptureParameters(next, broadcastToPeer: true)
    }

    public func selectCodec(_ codec: VideoCodecOption) {
        var next = captureParameters
        next.codec = codec
        next.targetBitrateMbps = BitrateTable.defaultMbps(
            codec: codec,
            resolution: next.resolution,
            fps: next.fps
        )
        applyCaptureParameters(next, broadcastToPeer: true)
    }

    public func selectTargetBitrateMbps(_ mbps: Int) {
        var next = captureParameters
        next.targetBitrateMbps = mbps
        applyCaptureParameters(next, broadcastToPeer: true)
    }

    public func selectOrientation(_ orientation: CaptureOrientation) {
        var next = captureParameters
        next.orientation = orientation
        next.autoRotateOrientation = false
        pendingAutoRotatedOrientation = nil
        applyCaptureParameters(next, broadcastToPeer: true)
    }

    public func setAutoRotateOrientation(_ enabled: Bool) {
        var next = captureParameters
        next.autoRotateOrientation = enabled
        if !enabled {
            pendingAutoRotatedOrientation = nil
        }
        applyCaptureParameters(next, broadcastToPeer: true)
        #if os(iOS)
        if enabled {
            handleUIDeviceOrientationChanged(UIDevice.current.orientation)
        }
        #endif
    }

    #if os(iOS)
    private func handleUIDeviceOrientationChanged(_ deviceOrientation: UIDeviceOrientation) {
        guard captureParameters.autoRotateOrientation else { return }
        let angle: CGFloat
        switch deviceOrientation {
        case .portrait:
            angle = 90
        case .portraitUpsideDown:
            angle = 270
        case .landscapeLeft:
            angle = 0
        case .landscapeRight:
            angle = 180
        case .faceUp, .faceDown, .unknown:
            return
        @unknown default:
            return
        }
        if !lifecycleState.canStartRecording {
            let mappedOrient: CaptureOrientation = (angle == 90 || angle == 270) ? .portrait : .landscape
            pendingAutoRotatedOrientation = mappedOrient
        }
        cameraManager.applyPhysicalDeviceRotationAngle(angle)
    }
    #endif

    public func handleHardwareAutoRotatedOrientation(_ nextOrientation: CaptureOrientation) {
        guard captureParameters.autoRotateOrientation else { return }
        guard lifecycleState.canStartRecording else {
            pendingAutoRotatedOrientation = nextOrientation
            return
        }
        guard captureParameters.orientation != nextOrientation else { return }

        var updated = captureParameters
        updated.orientation = nextOrientation
        updated.sdrColorPipelineEnabled = true
        captureParameters = updated

        if cameraManager.captureParameters.orientation != nextOrientation {
            cameraManager.applyPhysicalDeviceRotationAngle(nextOrientation == .portrait ? 90 : 0)
        }
        syncActiveLANVidSenderProfile()

        if let encoded = try? JSONEncoder().encode(updated) {
            userDefaults.set(encoded, forKey: Self.captureParamsDefaultsKey)
        }
        if isConnected {
            peerNode.activeSession?.sendControl(.updateCaptureParameters(updated))
        }
    }

    private func applyPendingAutoRotatedOrientationIfNeeded() {
        guard let deferred = pendingAutoRotatedOrientation else { return }
        pendingAutoRotatedOrientation = nil
        handleHardwareAutoRotatedOrientation(deferred)
    }

    public var unifiedZoomState: UnifiedZoomState {
        UnifiedZoomState(
            lens: activePhysicalLens,
            opticalZoom: captureParameters.cameraZoomFactor,
            cropRect: cropRect
        )
    }

    public func setCameraZoomFactor(_ zoom: Double, broadcastToPeer: Bool = true) {
        let clamped = activePhysicalLens.clampZoom(zoom)
        guard abs(captureParameters.cameraZoomFactor - clamped) > 0.0005 else { return }
        captureParameters.cameraZoomFactor = clamped
        #if os(iOS)
        _ = cameraManager.setCameraZoomFactor(clamped)
        #endif
        if broadcastToPeer {
            peerNode.activeSession?.sendControl(.updateCameraZoom(clamped))
        }
    }

    /// Unified optical-first -> crop (+5.0x max) zoom setter for iOS pinch & slider.
    public func setUnifiedZoomFactor(_ requestedTotalZoom: Double, broadcastToPeer: Bool = true) {
        let (opticalZoom, cropMag) = UnifiedZoomState.decompose(totalZoom: requestedTotalZoom, for: activePhysicalLens)
        setCameraZoomFactor(opticalZoom, broadcastToPeer: broadcastToPeer)

        let nextCrop: NormalizedCropRect
        if cropMag <= 1.001 {
            nextCrop = .fullFrame
        } else {
            let targetSpan = max(1.0 / (1.0 + UnifiedZoomState.maxAddedCropZoom), min(1.0, 1.0 / cropMag))
            let center = cropRect.center
            nextCrop = NormalizedCropRect(
                x: center.x - targetSpan * 0.5,
                y: center.y - targetSpan * 0.5,
                width: targetSpan,
                height: targetSpan
            )
        }

        if nextCrop != cropRect {
            cropRect = nextCrop
            cropKeyframeRecorder.recordCropChange(nextCrop, atTakeTimeSeconds: recordingElapsedSeconds)
            if broadcastToPeer {
                peerNode.activeSession?.sendControl(.updateCropRect(nextCrop))
            }
        }
    }

    public func focusAndExpose(atDevicePoint point: CGPoint) {
        #if os(iOS)
        guard let device = (cameraManager.captureSession.inputs.compactMap { $0 as? AVCaptureDeviceInput }.first)?.device else {
            return
        }
        let clamped = CGPoint(
            x: min(max(0.0, point.x), 1.0),
            y: min(max(0.0, point.y), 1.0)
        )
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = clamped
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = clamped
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        } catch {}
        #else
        _ = point
        #endif
    }

    public func applyCaptureParameters(_ requested: CaptureParameters, broadcastToPeer: Bool = true) {
        let previousResolution = captureParameters.resolution
        var validated = capabilityMatrix.validatedParameters(requested)
        validated.sdrColorPipelineEnabled = true

        #if os(iOS)
        validated = cameraManager.applyCaptureParameters(validated)
        #else
        cameraManager.previewEncoder.orientation = validated.orientation
        #endif

        cameraManager.previewEncoder.codec = validated.codec
        captureParameters = validated
        if validated.resolution < previousResolution || pairedPreviewPreset > PreviewPreset.maxPreset(for: validated.resolution) {
            pairedPreviewPreset = pairedPreviewPreset.clamped(to: validated.resolution)
        }
        if !validated.autoRotateOrientation {
            pendingAutoRotatedOrientation = nil
        }

        publicBroadcaster.updateCodec(validated.codec)
        publicLANVidConfig = publicBroadcaster.config

        reconfigureActiveLANVidSenderIfNeeded(
            for: validated,
            preset: pairedPreviewPreset,
            matchRecording: previewMatchesRecordingQuality
        )

        if let encoded = try? JSONEncoder().encode(validated) {
            userDefaults.set(encoded, forKey: Self.captureParamsDefaultsKey)
        }

        if broadcastToPeer, isConnected {
            peerNode.activeSession?.sendControl(.updateCaptureParameters(validated))
        }
    }

    /// Feeds a synthetic or external `CVPixelBuffer` through the complete SDR dual-output pipeline
    /// (`LocalTakeVideoRecorder` + `LANVidPreviewVideoEncoder` + Warmup JPEG) on a dedicated background media queue
    /// so `@MainActor` / `DispatchQueue.main` stays 100% unblocked for VideoToolbox & AVAssetWriter XPC callbacks.
    public func ingestCaptureFrameForPipeline(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) async {
        let box = SendablePixelBufferBox(pixelBuffer)
        let rec = cameraManager.localRecorder
        let enc = cameraManager.previewEncoder
        let fps = captureParameters.fps

        let appendedSeconds: Double? = await withCheckedContinuation { continuation in
            frameIngestQueue.async {
                SDRRec709Pipeline.applyRec709Attachments(to: box.pixelBuffer)
                // Submit LANVid preview FIRST while `box.pixelBuffer` IOSurface is unlocked,
                // before handing `box.pixelBuffer` to AVAssetWriter's B-frame reorder queue!
                _ = enc.submitCapturedFrame(
                    box.pixelBuffer,
                    presentationTime: presentationTime,
                    captureFPS: fps
                )
                let recSec = try? rec.appendFrame(box.pixelBuffer, presentationTime: presentationTime)
                continuation.resume(returning: recSec)
            }
        }

        if let recSec = appendedSeconds {
            recordingElapsedSeconds = max(recordingElapsedSeconds, recSec)
            if case .recording(let takeID, _) = lifecycleState {
                lifecycleState = .recording(takeID: takeID, elapsedSeconds: recordingElapsedSeconds)
            }
        }
    }

    // MARK: - Save Destination & Options (Section 5.5)

    public func setSaveDestination(_ destination: SaveDestination) {
        saveOptions.destination = destination
        userDefaults.set(destination.rawValue, forKey: Self.saveDestinationDefaultsKey)
        if isConnected {
            peerNode.activeSession?.sendControl(.updateSaveOptions(saveOptions))
        }
    }

    public func setCustomFileNamePrefix(_ prefix: String) {
        saveOptions.customFileNamePrefix = RecordingSaveOptions.sanitizeFileNamePrefix(prefix)
        if isConnected {
            peerNode.activeSession?.sendControl(.updateSaveOptions(saveOptions))
        }
    }

    public func setCompactH264AACMode(_ enabled: Bool) {
        saveOptions.compactH264AACMode = enabled
        if enabled && captureParameters.codec == .hevc {
            selectCodec(.h264)
        }
        if isConnected {
            peerNode.activeSession?.sendControl(.updateSaveOptions(saveOptions))
        }
    }

    // MARK: - Recording Transport & All 3 Save Modes + Cancel Confirmation (Section 5)

    public func startRecording(originatedRemotely: Bool = false) {
        guard lifecycleState.canStartRecording else { return }

        let disk = diskSpaceMonitor.evaluateStatus(forDirectoryURL: recordingsStagingDirectoryURL)
        diskSpaceStatus = disk
        guard disk.canContinueRecording else {
            let formatted = DiskSpaceMonitor.formatByteCount(disk.availableBytes)
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: l10n.tr(.diskSpaceCriticalErrorFormat, formatted)
            )
            return
        }

        let takeID = UUID()
        lifecycleState = .preparing(takeID: takeID)
        activeRecordingTakeID = takeID
        recordingElapsedSeconds = 0.0
        recordingAccumulatedBeforePause = 0.0
        stagedEarlyMacMixAudioURL = nil
        pendingGalleryMixContext = nil
        awaitingMacGalleryMixTakeID = nil

        let prefix = saveOptions.customFileNamePrefix
        let videoURL = recordingsStagingDirectoryURL.appendingPathComponent("\(prefix)_\(takeID.uuidString).mov")
        let micURL = recordingsStagingDirectoryURL.appendingPathComponent("\(prefix)_\(takeID.uuidString)_iPhoneMic.wav")
        activeLocalVideoTempURL = videoURL
        activeLocalMicTempURL = micURL

        do {
            var recParams = captureParameters
            if saveOptions.compactH264AACMode && recParams.codec == .hevc {
                recParams.codec = .h264
            }
            cropKeyframeRecorder.start(initialCrop: cropRect)
            try cameraManager.localRecorder.startRecording(to: videoURL, parameters: recParams)
            try micStreamer.startLocalStemRecording(to: micURL)

            recordingWallStartMonotonic = ClockSyncEngine.monotonicSeconds()
            lifecycleState = .recording(takeID: takeID, elapsedSeconds: 0.0)
            startElapsedRecordingTicker()

            if !originatedRemotely, isConnected {
                peerNode.activeSession?.sendControl(.recordingCommand(.start))
                peerNode.activeSession?.sendControl(.recordingLifecycleChanged(lifecycleState))
            }
        } catch {
            cameraManager.localRecorder.cancelRecording()
            micStreamer.cancel()
            cropKeyframeRecorder.reset()
            activeRecordingTakeID = nil
            activeLocalVideoTempURL = nil
            activeLocalMicTempURL = nil
            lifecycleState = .idle
            statusBanner = IOSStatusBannerMessage(severity: .error, message: error.localizedDescription)
        }
    }

    /// Enters `.preparing(takeID:)` state explicitly (used when preparing hardware warm-up or verifying Section 5.2 cancel-during-preparing).
    public func beginPreparingTakeForPreview(takeID: UUID = UUID()) {
        guard lifecycleState.canStartRecording else { return }
        activeRecordingTakeID = takeID
        let prefix = saveOptions.customFileNamePrefix
        let videoURL = recordingsStagingDirectoryURL.appendingPathComponent("\(prefix)_\(takeID.uuidString).mov")
        FileManager.default.createFile(atPath: videoURL.path, contents: Data())
        activeLocalVideoTempURL = videoURL
        lifecycleState = .preparing(takeID: takeID)
    }

    public func pauseRecording(originatedRemotely: Bool = false) {
        guard lifecycleState.canPause, let takeID = lifecycleState.activeTakeID else { return }

        try? cameraManager.localRecorder.pauseRecording()
        micStreamer.pause()
        cropKeyframeRecorder.pause()

        if let started = recordingWallStartMonotonic {
            recordingAccumulatedBeforePause += max(0.0, ClockSyncEngine.monotonicSeconds() - started)
            recordingWallStartMonotonic = nil
        }
        recordingElapsedSeconds = max(recordingElapsedSeconds, recordingAccumulatedBeforePause)
        recordingElapsedTimerTask?.cancel()
        recordingElapsedTimerTask = nil

        lifecycleState = .paused(takeID: takeID, elapsedSeconds: recordingElapsedSeconds)

        if !originatedRemotely, isConnected {
            peerNode.activeSession?.sendControl(.recordingCommand(.pause))
            peerNode.activeSession?.sendControl(.recordingLifecycleChanged(lifecycleState))
        }
    }

    public func resumeRecording(originatedRemotely: Bool = false) {
        guard lifecycleState.canResume, let takeID = lifecycleState.activeTakeID else { return }

        try? cameraManager.localRecorder.resumeRecording()
        micStreamer.resume()
        cropKeyframeRecorder.resume(atTakeTimeSeconds: recordingElapsedSeconds)

        recordingWallStartMonotonic = ClockSyncEngine.monotonicSeconds()
        lifecycleState = .recording(takeID: takeID, elapsedSeconds: recordingElapsedSeconds)
        startElapsedRecordingTicker()

        if !originatedRemotely, isConnected {
            peerNode.activeSession?.sendControl(.recordingCommand(.resume))
            peerNode.activeSession?.sendControl(.recordingLifecycleChanged(lifecycleState))
        }
    }

    /// Requests cancellation during `.preparing`, `.recording`, or `.paused`, presenting the mandatory confirmation dialog FIRST!
    public func requestCancelRecording(originatedRemotely: Bool = false) {
        guard lifecycleState.canCancel, let takeID = lifecycleState.activeTakeID else { return }
        statePriorToCancelConfirmation = lifecycleState
        lifecycleState = .cancellingConfirmation(takeID: takeID)
        isShowingCancelTakeConfirmation = true

        if !originatedRemotely, isConnected {
            peerNode.activeSession?.sendControl(.recordingCommand(.requestCancel))
        }
    }

    public func dismissCancelConfirmation(originatedRemotely: Bool = false) {
        isShowingCancelTakeConfirmation = false
        if let prior = statePriorToCancelConfirmation {
            lifecycleState = prior
        } else if case .cancellingConfirmation = lifecycleState {
            lifecycleState = .idle
        }
        statePriorToCancelConfirmation = nil

        if !originatedRemotely, isConnected {
            peerNode.activeSession?.sendControl(.recordingCommand(.dismissCancel))
        }
    }

    public func confirmCancelRecording(originatedRemotely: Bool = false) {
        isShowingCancelTakeConfirmation = false
        statePriorToCancelConfirmation = nil
        recordingElapsedTimerTask?.cancel()
        recordingElapsedTimerTask = nil
        recordingWallStartMonotonic = nil
        recordingAccumulatedBeforePause = 0.0
        recordingElapsedSeconds = 0.0

        cameraManager.localRecorder.cancelRecording()
        micStreamer.cancel()
        cropKeyframeRecorder.reset()

        if let tempVideo = activeLocalVideoTempURL {
            try? FileManager.default.removeItem(at: tempVideo)
        }
        if let tempMic = activeLocalMicTempURL {
            try? FileManager.default.removeItem(at: tempMic)
        }

        activeRecordingTakeID = nil
        activeLocalVideoTempURL = nil
        activeLocalMicTempURL = nil
        awaitingMacGalleryMixTakeID = nil
        pendingGalleryMixContext = nil
        stagedEarlyMacMixAudioURL = nil

        lifecycleState = .idle

        if !originatedRemotely, isConnected {
            peerNode.activeSession?.sendControl(.recordingCommand(.confirmCancel))
            peerNode.activeSession?.sendControl(.recordingLifecycleChanged(.idle))
        }
    }

    public func stopRecording(originatedRemotely: Bool = false) async {
        // If cancel dialog was open when Stop arrived, restore prior state first
        if case .cancellingConfirmation = lifecycleState, let prior = statePriorToCancelConfirmation {
            isShowingCancelTakeConfirmation = false
            lifecycleState = prior
            statePriorToCancelConfirmation = nil
        }

        guard lifecycleState.canStop, let takeID = lifecycleState.activeTakeID else { return }

        recordingElapsedTimerTask?.cancel()
        recordingElapsedTimerTask = nil
        recordingWallStartMonotonic = nil

        let connectedAtStop = isConnected
        let effectiveDestination: SaveDestination = connectedAtStop ? saveOptions.destination : .iPhonePhotos

        if connectedAtStop && effectiveDestination == .iPhonePhotos {
            awaitingMacGalleryMixTakeID = takeID
        }

        if !originatedRemotely && connectedAtStop {
            peerNode.activeSession?.sendControl(.recordingCommand(.stop))
        }

        let hadRecordedMicSamples = micStreamer.recordedStemSampleCount > 0
        let localMicWAVURL: URL? = hadRecordedMicSamples ? (try? micStreamer.stop()) : {
            micStreamer.cancel()
            return nil
        }()
        let keyframes = cropKeyframeRecorder.stop()
        let takePrefix = saveOptions.customFileNamePrefix
        let capturedParams = captureParameters

        do {
            let videoSummary = try await cameraManager.localRecorder.stopRecording()
            activeRecordingTakeID = nil
            activeLocalVideoTempURL = nil
            activeLocalMicTempURL = nil

            if !connectedAtStop {
                // MODE 1: Standalone (Offline) -> Mux local video + local 48kHz/24-bit iPhone Mic WAV -> Save to Photos!
                lifecycleState = .processingAudioAndMuxing(takeID: takeID, progress: 0.5)
                let completed = try await photosService.finalizeAndSaveTakeToIPhonePhotos(
                    iPhoneVideoURL: videoSummary.outputURL,
                    macMixedAudioURL: localMicWAVURL,
                    workingDirectoryURL: finalizedGalleryDirectoryURL,
                    takePrefix: takePrefix,
                    captureParameters: capturedParams,
                    cropKeyframes: keyframes,
                    audioFormat: mixerState.masterAudioFormat,
                    sampleRate: mixerState.masterSampleRate,
                    compactH264AACMode: saveOptions.compactH264AACMode
                )
                try? FileManager.default.removeItem(at: videoSummary.outputURL)
                if let localMicWAVURL {
                    try? FileManager.default.removeItem(at: localMicWAVURL)
                }
                takesStore.recordCompletedTake(completed)
                latestCompletedTake = completed
                lifecycleState = .idle
                statusBanner = IOSStatusBannerMessage(
                    severity: .success,
                    message: "\(completed.displayName) → \(l10n.tr(.saveDestinationIPhonePhotos))"
                )
                return
            }

            switch effectiveDestination {
            case .iPhonePhotos:
                // MODE 2 (Section 5.6): Connected to Mac + Save Destination == .iPhonePhotos!
                // Send backup local iPhone mic stem if recorded, then await Mac's finished stereo mix audio file!
                let ctx = PendingGalleryMixContext(
                    takeID: takeID,
                    localVideoURL: videoSummary.outputURL,
                    fallbackLocalMicURL: localMicWAVURL,
                    captureParameters: capturedParams,
                    cropKeyframes: keyframes,
                    takePrefix: takePrefix
                )

                if let localMicWAVURL, FileManager.default.fileExists(atPath: localMicWAVURL.path) {
                    Task {
                        _ = try? await self.peerNode.sendFileWithResumablePipeline(
                            fileURL: localMicWAVURL,
                            takeName: takePrefix,
                            purpose: .backupAudioStemToMac
                        )
                    }
                }

                if let earlyAudioURL = stagedEarlyMacMixAudioURL {
                    stagedEarlyMacMixAudioURL = nil
                    awaitingMacGalleryMixTakeID = nil
                    await finalizeGalleryMixContext(ctx, macMixedAudioURL: earlyAudioURL)
                } else {
                    pendingGalleryMixContext = ctx
                    lifecycleState = .processingAudioAndMuxing(takeID: takeID, progress: 0.40)
                    peerNode.activeSession?.sendControl(.recordingLifecycleChanged(lifecycleState))
                }

            case .macFolder:
                // MODE 3 (Section 5.7): Connected to Mac + Save Destination == .macFolder!
                // Persist in IncompleteTakesJournal first, then pipeline-transfer lossless mic backup stem + original MOV!
                lifecycleState = .finalizingTransfer(takeID: takeID, progress: 0.15)
                peerNode.activeSession?.sendControl(.recordingLifecycleChanged(lifecycleState))

                let videoAttrs = try? FileManager.default.attributesOfItem(atPath: videoSummary.outputURL.path)
                let expectedBytes = (videoAttrs?[.size] as? NSNumber)?.int64Value ?? 0
                let shaHex = try? FileIntegrityHasher.sha256Hex(ofFileAt: videoSummary.outputURL)

                var stems: [TakeStemDescriptor] = []
                if let localMicWAVURL {
                    stems.append(
                        TakeStemDescriptor(
                            sourceName: l10n.tr(.mixerIPhoneMicrophoneName),
                            filePath: localMicWAVURL.path,
                            sampleRateHz: 48_000,
                            bitDepth: 24
                        )
                    )
                }

                let journalEntry = IncompleteTakeEntry(
                    id: takeID,
                    takeName: takePrefix,
                    sourceDeviceID: deviceID,
                    destination: .macFolder,
                    remoteTempVideoPath: videoSummary.outputURL.path,
                    expectedBytes: expectedBytes,
                    transferredBytes: 0,
                    expectedSHA256Hex: shaHex,
                    stemPaths: stems,
                    cropKeyframes: keyframes,
                    keepFullFrame: saveOptions.keepFullFrameWhenCropped,
                    status: .retrying
                )
                incompleteJournal.upsert(journalEntry)
                incompleteTakes = incompleteJournal.entries

                do {
                    if let localMicWAVURL, FileManager.default.fileExists(atPath: localMicWAVURL.path) {
                        _ = try await peerNode.sendFileWithResumablePipeline(
                            fileURL: localMicWAVURL,
                            takeName: takePrefix,
                            purpose: .backupAudioStemToMac
                        )
                    }

                    _ = try await peerNode.sendFileWithResumablePipeline(
                        fileURL: videoSummary.outputURL,
                        transferID: takeID,
                        takeName: takePrefix,
                        purpose: .originalTakeVideoToMac
                    )

                    incompleteJournal.markCompletedAndRemove(id: takeID)
                    incompleteTakes = incompleteJournal.entries
                    try? FileManager.default.removeItem(at: videoSummary.outputURL)
                    if let localMicWAVURL {
                        try? FileManager.default.removeItem(at: localMicWAVURL)
                    }
                    lifecycleState = .idle
                    peerNode.activeSession?.sendControl(.recordingLifecycleChanged(.idle))
                } catch {
                    incompleteJournal.markFailed(id: takeID, reason: error.localizedDescription)
                    incompleteTakes = incompleteJournal.entries
                    lifecycleState = .idle
                    statusBanner = IOSStatusBannerMessage(
                        severity: .error,
                        message: error.localizedDescription,
                        retryIncompleteTakeID: takeID
                    )
                }
            }
        } catch {
            lifecycleState = .idle
            awaitingMacGalleryMixTakeID = nil
            pendingGalleryMixContext = nil
            statusBanner = IOSStatusBannerMessage(severity: .error, message: error.localizedDescription)
        }
    }

    private func finalizeGalleryMixContext(_ ctx: PendingGalleryMixContext, macMixedAudioURL: URL?) async {
        lifecycleState = .processingAudioAndMuxing(takeID: ctx.takeID, progress: 0.75)
        do {
            let completed = try await photosService.finalizeAndSaveTakeToIPhonePhotos(
                iPhoneVideoURL: ctx.localVideoURL,
                macMixedAudioURL: macMixedAudioURL ?? ctx.fallbackLocalMicURL,
                workingDirectoryURL: finalizedGalleryDirectoryURL,
                takePrefix: ctx.takePrefix,
                captureParameters: ctx.captureParameters,
                cropKeyframes: ctx.cropKeyframes,
                audioFormat: mixerState.masterAudioFormat,
                sampleRate: mixerState.masterSampleRate,
                compactH264AACMode: saveOptions.compactH264AACMode
            )
            try? FileManager.default.removeItem(at: ctx.localVideoURL)
            if let fallback = ctx.fallbackLocalMicURL {
                try? FileManager.default.removeItem(at: fallback)
            }
            if let macMixedAudioURL {
                try? FileManager.default.removeItem(at: macMixedAudioURL)
            }
            takesStore.recordCompletedTake(completed)
            latestCompletedTake = completed
            pendingGalleryMixContext = nil
            awaitingMacGalleryMixTakeID = nil
            lifecycleState = .idle
            peerNode.activeSession?.sendControl(.recordingLifecycleChanged(.idle))
            statusBanner = IOSStatusBannerMessage(
                severity: .success,
                message: "\(completed.displayName) → \(l10n.tr(.saveDestinationIPhonePhotos))"
            )
        } catch {
            pendingGalleryMixContext = nil
            awaitingMacGalleryMixTakeID = nil
            lifecycleState = .idle
            statusBanner = IOSStatusBannerMessage(severity: .error, message: error.localizedDescription)
        }
    }

    private func startElapsedRecordingTicker() {
        recordingElapsedTimerTask?.cancel()
        recordingElapsedTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, let self else { break }
                guard case .recording(let takeID, _) = self.lifecycleState,
                      let started = self.recordingWallStartMonotonic else {
                    break
                }
                let wallElapsed = self.recordingAccumulatedBeforePause + max(0.0, ClockSyncEngine.monotonicSeconds() - started)
                self.recordingElapsedSeconds = max(self.recordingElapsedSeconds, wallElapsed)
                self.lifecycleState = .recording(takeID: takeID, elapsedSeconds: self.recordingElapsedSeconds)
            }
        }
    }

    public static func formatElapsedTime(_ seconds: Double) -> String {
        let clamped = max(0.0, seconds)
        let totalTenths = Int((clamped * 10.0).rounded(.down))
        let tenths = totalTenths % 10
        let totalWholeSeconds = totalTenths / 10
        let secs = totalWholeSeconds % 60
        let mins = (totalWholeSeconds / 60) % 60
        let hours = totalWholeSeconds / 3600
        return String(format: "%02d:%02d:%02d.%d", hours, mins, secs, tenths)
    }

    // MARK: - Incomplete Takes Journal Actions (Retry / Defer / Delete — Section 5.12)

    public func retryIncompleteTake(id: UUID) async {
        guard let entry = incompleteJournal.entry(forID: id),
              let videoPath = entry.remoteTempVideoPath,
              FileManager.default.fileExists(atPath: videoPath) else {
            return
        }

        incompleteJournal.markRetrying(id: id)
        incompleteTakes = incompleteJournal.entries
        let videoURL = URL(fileURLWithPath: videoPath)

        do {
            for stem in entry.stemPaths where FileManager.default.fileExists(atPath: stem.filePath) {
                _ = try await peerNode.sendFileWithResumablePipeline(
                    fileURL: URL(fileURLWithPath: stem.filePath),
                    takeName: entry.takeName,
                    purpose: .backupAudioStemToMac
                )
            }
            _ = try await peerNode.sendFileWithResumablePipeline(
                fileURL: videoURL,
                transferID: entry.id,
                takeName: entry.takeName,
                purpose: .originalTakeVideoToMac
            )
            incompleteJournal.markCompletedAndRemove(id: id)
            incompleteTakes = incompleteJournal.entries
            try? FileManager.default.removeItem(at: videoURL)
            for stem in entry.stemPaths {
                try? FileManager.default.removeItem(atPath: stem.filePath)
            }
            if statusBanner?.retryIncompleteTakeID == id {
                statusBanner = nil
            }
        } catch {
            incompleteJournal.markFailed(id: id, reason: error.localizedDescription)
            incompleteTakes = incompleteJournal.entries
            statusBanner = IOSStatusBannerMessage(
                severity: .error,
                message: error.localizedDescription,
                retryIncompleteTakeID: id
            )
        }
    }

    public func deferIncompleteTake(id: UUID) {
        incompleteJournal.markDeferred(id: id)
        incompleteTakes = incompleteJournal.entries
    }

    public func deleteIncompleteTake(id: UUID) {
        if let entry = incompleteJournal.entry(forID: id),
           let remoteTemp = entry.remoteTempVideoPath,
           FileManager.default.fileExists(atPath: remoteTemp) {
            try? FileManager.default.removeItem(atPath: remoteTemp)
        }
        incompleteJournal.deleteEntry(id: id, removePartialFiles: true)
        incompleteTakes = incompleteJournal.entries
    }

    // MARK: - Send Video from «Фото» to Mac Editor (Section 8.5 & 10.4)

    @discardableResult
    public func sendImportedVideoFileToMacEditor(
        fileURL: URL,
        displayTitle: String? = nil
    ) async throws -> FileTransferResultMetrics {
        isTransferringPhotosVideoToMac = true
        let cleanTitle = displayTitle ?? fileURL.deletingPathExtension().lastPathComponent
        photosVideoTransferMessage = "\(cleanTitle)…"
        defer {
            isTransferringPhotosVideoToMac = false
        }

        do {
            let result = try await peerNode.sendFileWithResumablePipeline(
                fileURL: fileURL,
                takeName: cleanTitle,
                purpose: .importedPhotosVideoForMacEditor
            )
            photosVideoTransferMessage = "\(cleanTitle) ✓"
            return result
        } catch {
            photosVideoTransferMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Remote Mac Mixer Control (Section 6.12 & 10.4)

    public func addRemoteMixerSource(preferredDeviceID: String? = nil) {
        let device: AudioDeviceDescriptor
        if let preferredDeviceID,
           let matched = mixerState.availableInputDevices.first(where: { $0.id == preferredDeviceID }) {
            device = matched
        } else if let firstDevice = mixerState.availableInputDevices.first {
            device = firstDevice
        } else {
            device = .defaultIPhoneMicrophone
        }

        let defaultInput = device.monoInputs.first
            ?? device.stereoInputs.first
            ?? .mono(channelIndex1Based: 1, systemName: "Channel 1")

        let newSource = MixerSourceChannel(
            deviceID: device.id,
            deviceName: device.name,
            inputSelection: defaultInput,
            volume: 1.0,
            panOrBalance: 0.0,
            delayMilliseconds: 0,
            isMuted: false,
            isSoloed: false,
            keepSpeechEnabled: false
        )
        mixerState.addSource(newSource)
        broadcastUpdatedMixerState()
    }

    public func removeRemoteMixerSource(sourceID: UUID) {
        mixerState.removeSource(id: sourceID)
        broadcastUpdatedMixerState()
    }

    public func refreshRemoteMixerAudioDevices() {
        if !isConnected && mixerState.availableInputDevices.isEmpty {
            mixerState.availableInputDevices = [.defaultIPhoneMicrophone]
        }
        guard isConnected else { return }
        peerNode.activeSession?.sendControl(.requestRefreshAudioDevices)
    }

    public func selectRemoteMixerSourceDevice(sourceID: UUID, deviceID: String) {
        guard let descriptor = mixerState.availableInputDevices.first(where: { $0.id == deviceID }) else {
            return
        }
        let defaultInput = descriptor.monoInputs.first
            ?? descriptor.stereoInputs.first
            ?? .mono(channelIndex1Based: 1, systemName: "Channel 1")

        mixerState.updateSource(id: sourceID) { channel in
            channel.deviceID = descriptor.id
            channel.deviceName = descriptor.name
            channel.inputSelection = defaultInput
        }
        broadcastUpdatedMixerState()
    }

    public func selectRemoteMixerSourceInput(sourceID: UUID, input: AudioInputChannelSelection) {
        mixerState.updateSource(id: sourceID) { channel in
            channel.inputSelection = input
        }
        broadcastUpdatedMixerState()
    }

    public func setRemoteMixerSourceVolume(sourceID: UUID, volume: Double) {
        let clamped = min(max(volume, MixerSourceChannel.minVolume), MixerSourceChannel.maxVolume)
        mixerState.updateSource(id: sourceID) { channel in
            channel.volume = clamped
        }
        broadcastUpdatedMixerState()
    }

    public func setRemoteMixerSourcePanOrBalance(sourceID: UUID, value: Double) {
        let clamped = min(max(value, -1.0), 1.0)
        mixerState.updateSource(id: sourceID) { channel in
            channel.panOrBalance = clamped
        }
        broadcastUpdatedMixerState()
    }

    public func resetRemoteMixerSourcePanToCenter(sourceID: UUID) {
        mixerState.updateSource(id: sourceID) { channel in
            channel.resetPanToCenter()
        }
        broadcastUpdatedMixerState()
    }

    public func setRemoteMixerSourceDelayMs(sourceID: UUID, delayMs: Int) {
        mixerState.updateSource(id: sourceID) { channel in
            channel.setDelayMilliseconds(delayMs)
        }
        broadcastUpdatedMixerState()
    }

    public func toggleRemoteMixerSourceMute(sourceID: UUID) {
        mixerState.updateSource(id: sourceID) { channel in
            channel.isMuted.toggle()
        }
        broadcastUpdatedMixerState()
    }

    public func toggleRemoteMixerSourceSolo(sourceID: UUID) {
        mixerState.updateSource(id: sourceID) { channel in
            channel.isSoloed.toggle()
        }
        broadcastUpdatedMixerState()
    }

    public func toggleRemoteMixerSourceKeepSpeech(sourceID: UUID) {
        mixerState.updateSource(id: sourceID) { channel in
            channel.keepSpeechEnabled.toggle()
        }
        broadcastUpdatedMixerState()
    }

    public func setRemoteMixerMasterVolume(_ volume: Double) {
        mixerState.masterVolume = min(max(volume, 0.0), 1.5)
        broadcastUpdatedMixerState()
    }

    public func setRemoteMixerMasterSampleRate(_ sampleRate: MasterSampleRate) {
        mixerState.masterSampleRate = sampleRate
        broadcastUpdatedMixerState()
    }

    public func setRemoteMixerMasterAudioFormat(_ format: MasterAudioFormat) {
        mixerState.masterAudioFormat = format
        broadcastUpdatedMixerState()
    }

    private func broadcastUpdatedMixerState() {
        guard isConnected else { return }
        peerNode.activeSession?.sendControl(.updateMixerState(mixerState))
    }

    // MARK: - Inbound Control Envelope & Completed File Handlers

    public func makeCurrentStateSnapshot() -> PeerDeviceStateSnapshot {
        PeerDeviceStateSnapshot(
            deviceID: deviceID,
            displayName: displayName,
            capabilityMatrix: capabilityMatrix,
            captureParameters: captureParameters,
            previewPreset: pairedPreviewPreset,
            previewMatchesRecordingQuality: previewMatchesRecordingQuality,
            previewLatencyConfig: previewLatencyConfig,
            publicLANVidConfig: publicLANVidConfig,
            cropRect: cropRect,
            saveOptions: saveOptions,
            mixerState: mixerState,
            metronomeConfig: metronomeConfig,
            lifecycleState: lifecycleState
        )
    }

    public func handleInboundControlEnvelope(_ envelope: ControlEnvelope) {
        switch envelope {
        case .stateSnapshot(let snapshot):
            // Note: StudioLanguage is NEVER touched here (Section 2.1 & 10.6), and iPhone preserves its own identity/lenses!
            mixerState = snapshot.mixerState
            metronomeConfig = snapshot.metronomeConfig
            saveOptions = snapshot.saveOptions
            userDefaults.set(snapshot.saveOptions.destination.rawValue, forKey: Self.saveDestinationDefaultsKey)
            cropRect = snapshot.cropRect
            previewMatchesRecordingQuality = snapshot.previewMatchesRecordingQuality
            previewLatencyConfig = snapshot.previewLatencyConfig
            if !snapshot.captureParameters.lensID.hasPrefix("mac.") {
                pairedPreviewPreset = snapshot.previewPreset.clamped(to: snapshot.captureParameters.resolution)
                applyCaptureParameters(snapshot.captureParameters, broadcastToPeer: false)
            } else {
                pairedPreviewPreset = snapshot.previewPreset.clamped(to: captureParameters.resolution)
                syncActiveLANVidSenderProfile()
            }

        case .updateCaptureParameters(let remoteParams):
            applyCaptureParameters(remoteParams, broadcastToPeer: false)

        case .updateCameraZoom(let zoom):
            setCameraZoomFactor(zoom, broadcastToPeer: false)

        case .updatePreviewPreset(let preset):
            let clampedPreset = preset.clamped(to: captureParameters.resolution)
            pairedPreviewPreset = clampedPreset
            reconfigureActiveLANVidSenderIfNeeded(
                for: captureParameters,
                preset: clampedPreset,
                matchRecording: previewMatchesRecordingQuality
            )
            pairedLANVidSender?.forceKeyframe()
            cameraManager.previewEncoder.forceNextKeyframe()
            if let sender = pairedLANVidSender {
                pairedLANVidTelemetry = sender.currentTelemetry(requestedPreset: clampedPreset)
            }

        case .updateEffectivePreviewPreset(let effectivePreset):
            if let sender = pairedLANVidSender {
                pairedLANVidTelemetry = sender.currentTelemetry(
                    requestedPreset: pairedPreviewPreset,
                    effectivePreset: effectivePreset
                )
            } else {
                pairedLANVidTelemetry.effectivePreset = effectivePreset
            }

        case .updatePreviewMatchRecording(let matchRecording):
            previewMatchesRecordingQuality = matchRecording
            reconfigureActiveLANVidSenderIfNeeded(
                for: captureParameters,
                preset: pairedPreviewPreset,
                matchRecording: matchRecording
            )
            pairedLANVidSender?.forceKeyframe()
            cameraManager.previewEncoder.forceNextKeyframe()

        case .updatePreviewLatencyConfig(let latencyConfig):
            previewLatencyConfig = latencyConfig

        case .updatePublicLANVidConfig(let cfg):
            if cfg.targetHost != publicLANVidConfig.targetHost || cfg.targetPort != publicLANVidConfig.targetPort {
                setPublicLANVidTarget(host: cfg.targetHost, port: cfg.targetPort)
            }
            if cfg.preset != publicLANVidConfig.preset {
                setPublicLANVidPreset(cfg.preset)
            }
            if cfg.isEnabled != publicLANVidConfig.isEnabled {
                setPublicLANVidEnabled(cfg.isEnabled)
            }

        case .updateCropRect(let newCrop):
            cropRect = newCrop
            cropKeyframeRecorder.recordCropChange(newCrop, atTakeTimeSeconds: recordingElapsedSeconds)

        case .updateSaveOptions(let opts):
            saveOptions = opts
            userDefaults.set(opts.destination.rawValue, forKey: Self.saveDestinationDefaultsKey)

        case .updateMixerState(let updatedMixer):
            mixerState = updatedMixer

        case .mixerMeterFrame(let meters):
            latestMixerMeters = meters

        case .updateMetronomeConfig(let metro):
            metronomeConfig = metro

        case .recordingCommand(let cmd):
            switch cmd {
            case .start:
                startRecording(originatedRemotely: true)
            case .pause:
                pauseRecording(originatedRemotely: true)
            case .resume:
                resumeRecording(originatedRemotely: true)
            case .stop:
                Task {
                    await stopRecording(originatedRemotely: true)
                }
            case .requestCancel:
                requestCancelRecording(originatedRemotely: true)
            case .confirmCancel:
                confirmCancelRecording(originatedRemotely: true)
            case .dismissCancel:
                dismissCancelConfirmation(originatedRemotely: true)
            }

        case .recordingLifecycleChanged(let remoteLifecycle):
            // Reflect Mac-side post-take assembly progress when idle locally
            if case .idle = lifecycleState {
                switch remoteLifecycle {
                case .processingAudioAndMuxing, .finalizingTransfer:
                    lifecycleState = remoteLifecycle
                case .idle:
                    lifecycleState = .idle
                default:
                    break
                }
            } else if case .processingAudioAndMuxing = lifecycleState, case .idle = remoteLifecycle, pendingGalleryMixContext == nil {
                lifecycleState = .idle
            }

        case .clockSyncPing(let ping):
            peerNode.activeSession?.sendControl(.clockSyncPong(ClockSyncEngine.makePong(for: ping)))

        case .requestKeyframePLI:
            pairedLANVidSender?.forceKeyframe()
            cameraManager.previewEncoder.forceNextKeyframe()

        case .negotiateLANVidSession(let neg):
            handleLANVidSessionNegotiationFromMac(neg)

        case .switchLANVidToRelay:
            switchPairedLANVidToLocalRelay()

        default:
            break
        }
    }

    private func handleCompletedInboundFile(
        offer: FileTransferOffer,
        fileURL: URL,
        sha256Hex: String
    ) async {
        _ = sha256Hex
        switch offer.purpose {
        case .macMixedStereoAudioToIPhone:
            if let ctx = pendingGalleryMixContext {
                await finalizeGalleryMixContext(ctx, macMixedAudioURL: fileURL)
            } else if awaitingMacGalleryMixTakeID != nil {
                stagedEarlyMacMixAudioURL = fileURL
            }

        case .originalTakeVideoToMac, .importedPhotosVideoForMacEditor, .backupAudioStemToMac:
            break
        }
    }
}

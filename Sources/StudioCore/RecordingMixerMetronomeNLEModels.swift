import Foundation

// MARK: - Save Destination, Master Audio & Recording Lifecycle Models

public enum SaveDestination: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case macFolder
    case iPhonePhotos

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .macFolder: return l10n.tr(.saveDestinationMacFolder)
        case .iPhonePhotos: return l10n.tr(.saveDestinationIPhonePhotos)
        }
    }
}

public enum MasterSampleRate: Int, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case hz44100 = 44100
    case hz48000 = 48000

    public var doubleValue: Double {
        Double(rawValue)
    }

    public var displayLabel: String {
        switch self {
        case .hz44100: return "44.1 kHz"
        case .hz48000: return "48 kHz"
        }
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .hz44100: return l10n.tr(.sampleRate44_1kHz)
        case .hz48000: return l10n.tr(.sampleRate48kHz)
        }
    }
}

public enum MasterAudioFormat: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case aac160k
    case pcm16
    case pcm24

    public var pcmBitDepth: Int? {
        switch self {
        case .aac160k: return nil
        case .pcm16: return 16
        case .pcm24: return 24
        }
    }

    public var displayLabel: String {
        switch self {
        case .aac160k: return "MPEG-4 AAC 160 kbps"
        case .pcm16: return "PCM 16-bit"
        case .pcm24: return "PCM 24-bit"
        }
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .aac160k: return l10n.tr(.audioFormatAAC160k)
        case .pcm16: return l10n.tr(.audioFormatPCM16)
        case .pcm24: return l10n.tr(.audioFormatPCM24)
        }
    }
}

public struct RecordingSaveOptions: Codable, Equatable, Sendable {
    public var destination: SaveDestination
    public var customFileNamePrefix: String
    public var macSaveFolderPath: String
    public var macSaveFolderBookmark: Data?
    public var compactH264AACMode: Bool
    public var saveSeparateSourceStems48k24bit: Bool
    public var keepFullFrameWhenCropped: Bool

    public init(
        destination: SaveDestination = .macFolder,
        customFileNamePrefix: String = "StudioTake",
        macSaveFolderPath: String = Self.defaultMoviesDirectoryPath(),
        macSaveFolderBookmark: Data? = nil,
        compactH264AACMode: Bool = false,
        saveSeparateSourceStems48k24bit: Bool = false,
        keepFullFrameWhenCropped: Bool = false
    ) {
        self.destination = destination
        self.customFileNamePrefix = Self.sanitizeFileNamePrefix(customFileNamePrefix)
        self.macSaveFolderPath = macSaveFolderPath
        self.macSaveFolderBookmark = macSaveFolderBookmark
        self.compactH264AACMode = compactH264AACMode
        self.saveSeparateSourceStems48k24bit = saveSeparateSourceStems48k24bit
        self.keepFullFrameWhenCropped = keepFullFrameWhenCropped
    }

    public var macSaveFolderDisplayName: String {
        let name = URL(fileURLWithPath: macSaveFolderPath).lastPathComponent
        return name.isEmpty ? "Movies" : name
    }

    public static func defaultMoviesDirectoryPath() -> String {
        if let url = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first {
            return url.appendingPathComponent("iPhoneStudio", isDirectory: true).path
        }
        return NSTemporaryDirectory()
    }

    public static func sanitizeFileNamePrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "StudioTake" }
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = trimmed.components(separatedBy: forbidden).joined(separator: "_")
        return cleaned.isEmpty ? "StudioTake" : cleaned
    }
}

public enum RecordingLifecycleState: Codable, Equatable, Sendable {
    case idle
    case preparing(takeID: UUID)
    case recording(takeID: UUID, elapsedSeconds: Double)
    case paused(takeID: UUID, elapsedSeconds: Double)
    case finalizingTransfer(takeID: UUID, progress: Double)
    case processingAudioAndMuxing(takeID: UUID, progress: Double)
    case cancellingConfirmation(takeID: UUID)

    public var activeTakeID: UUID? {
        switch self {
        case .idle:
            return nil
        case .preparing(let id),
             .recording(let id, _),
             .paused(let id, _),
             .finalizingTransfer(let id, _),
             .processingAudioAndMuxing(let id, _),
             .cancellingConfirmation(let id):
            return id
        }
    }

    public var canStartRecording: Bool {
        if case .idle = self { return true }
        return false
    }

    public var canPause: Bool {
        if case .recording = self { return true }
        return false
    }

    public var canResume: Bool {
        if case .paused = self { return true }
        return false
    }

    public var canStop: Bool {
        switch self {
        case .recording, .paused: return true
        default: return false
        }
    }

    public var canCancel: Bool {
        switch self {
        case .preparing, .recording, .paused: return true
        default: return false
        }
    }
}

// MARK: - Completed Takes & Incomplete Takes Journal Models

public struct TakeStemDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var sourceName: String
    public var filePath: String
    public var isMetronome: Bool
    public var sampleRateHz: Int
    public var bitDepth: Int

    public init(
        id: UUID = UUID(),
        sourceName: String,
        filePath: String,
        isMetronome: Bool = false,
        sampleRateHz: Int = 48_000,
        bitDepth: Int = 24
    ) {
        self.id = id
        self.sourceName = sourceName
        self.filePath = filePath
        self.isMetronome = isMetronome
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
    }
}

public struct CompletedTakeRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var displayName: String
    public var createdAt: Date
    public var outputFileURLPath: String
    public var fullFrameFileURLPath: String?
    public var stemFilePaths: [TakeStemDescriptor]
    public var resolutionWidth: Int
    public var resolutionHeight: Int
    public var fps: Double
    public var videoCodec: VideoCodecOption
    public var audioFormat: MasterAudioFormat
    public var sampleRate: MasterSampleRate
    public var durationSeconds: Double
    public var measuredVideoAverageBitrateMbps: Double
    public var savedToIPhonePhotosAssetID: String?

    public init(
        id: UUID = UUID(),
        displayName: String,
        createdAt: Date = Date(),
        outputFileURLPath: String,
        fullFrameFileURLPath: String? = nil,
        stemFilePaths: [TakeStemDescriptor] = [],
        resolutionWidth: Int,
        resolutionHeight: Int,
        fps: Double,
        videoCodec: VideoCodecOption,
        audioFormat: MasterAudioFormat,
        sampleRate: MasterSampleRate,
        durationSeconds: Double,
        measuredVideoAverageBitrateMbps: Double,
        savedToIPhonePhotosAssetID: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.createdAt = createdAt
        self.outputFileURLPath = outputFileURLPath
        self.fullFrameFileURLPath = fullFrameFileURLPath
        self.stemFilePaths = stemFilePaths
        self.resolutionWidth = resolutionWidth
        self.resolutionHeight = resolutionHeight
        self.fps = fps
        self.videoCodec = videoCodec
        self.audioFormat = audioFormat
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds
        self.measuredVideoAverageBitrateMbps = measuredVideoAverageBitrateMbps
        self.savedToIPhonePhotosAssetID = savedToIPhonePhotosAssetID
    }
}

public enum IncompleteTakeStatus: Codable, Equatable, Sendable {
    case interrupted
    case retrying
    case deferred
    case failed(reason: String)

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        switch self {
        case .interrupted:
            return l10n.tr(.incompleteTakeStatusInterrupted)
        case .retrying:
            return l10n.tr(.incompleteTakeStatusRetrying)
        case .deferred:
            return l10n.tr(.incompleteTakeStatusDeferred)
        case .failed(let reason):
            return l10n.tr(.incompleteTakeStatusFailedFormat, reason)
        }
    }
}

public struct IncompleteTakeEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var takeName: String
    public var startedAt: Date
    public var sourceDeviceID: String
    public var destination: SaveDestination
    public var remoteTempVideoPath: String?
    public var localPartialVideoPath: String?
    public var expectedBytes: Int64
    public var transferredBytes: Int64
    public var expectedSHA256Hex: String?
    public var localMasterAudioPath: String?
    public var stemPaths: [TakeStemDescriptor]
    public var cropKeyframes: [CropKeyframe]
    public var keepFullFrame: Bool
    public var status: IncompleteTakeStatus

    public init(
        id: UUID = UUID(),
        takeName: String,
        startedAt: Date = Date(),
        sourceDeviceID: String,
        destination: SaveDestination = .macFolder,
        remoteTempVideoPath: String? = nil,
        localPartialVideoPath: String? = nil,
        expectedBytes: Int64 = 0,
        transferredBytes: Int64 = 0,
        expectedSHA256Hex: String? = nil,
        localMasterAudioPath: String? = nil,
        stemPaths: [TakeStemDescriptor] = [],
        cropKeyframes: [CropKeyframe] = [],
        keepFullFrame: Bool = false,
        status: IncompleteTakeStatus = .interrupted
    ) {
        self.id = id
        self.takeName = takeName
        self.startedAt = startedAt
        self.sourceDeviceID = sourceDeviceID
        self.destination = destination
        self.remoteTempVideoPath = remoteTempVideoPath
        self.localPartialVideoPath = localPartialVideoPath
        self.expectedBytes = max(0, expectedBytes)
        self.transferredBytes = max(0, transferredBytes)
        self.expectedSHA256Hex = expectedSHA256Hex
        self.localMasterAudioPath = localMasterAudioPath
        self.stemPaths = stemPaths
        self.cropKeyframes = cropKeyframes
        self.keepFullFrame = keepFullFrame
        self.status = status
    }

    public var progressFraction: Double {
        guard expectedBytes > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(expectedBytes)))
    }
}

// MARK: - Audio Mixer & Overlapping Stereo Channel Models

public enum AudioInputChannelSelection: Codable, Equatable, Hashable, Sendable {
    case mono(channelIndex1Based: Int, systemName: String)
    case stereoOverlapPair(leftChannel1Based: Int, rightChannel1Based: Int, systemName: String)

    public var isStereo: Bool {
        if case .stereoOverlapPair = self { return true }
        return false
    }

    public var displayTitle: String {
        switch self {
        case .mono(let idx, let name):
            return name.isEmpty ? "Ch \(idx)" : name
        case .stereoOverlapPair(let left, let right, let name):
            return name.isEmpty ? "\(left)–\(right)" : name
        }
    }

    /// Generates both the separate Mono channel list `1...N` AND all adjacent Overlapping Stereo Pairs
    /// `(1, 2), (2, 3), (3, 4), ..., (N-1, N)` per Section 6.
    public static func buildInputs(
        channelCount: Int,
        systemChannelNames: [String] = []
    ) -> (mono: [AudioInputChannelSelection], stereoOverlapPairs: [AudioInputChannelSelection]) {
        guard channelCount >= 1 else {
            return ([], [])
        }

        func channelName(_ oneBased: Int) -> String {
            let zeroIdx = oneBased - 1
            if zeroIdx >= 0 && zeroIdx < systemChannelNames.count {
                let raw = systemChannelNames[zeroIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    return raw
                }
            }
            return "Channel \(oneBased)"
        }

        var monoList: [AudioInputChannelSelection] = []
        monoList.reserveCapacity(channelCount)
        for ch in 1...channelCount {
            monoList.append(.mono(channelIndex1Based: ch, systemName: channelName(ch)))
        }

        var stereoList: [AudioInputChannelSelection] = []
        if channelCount >= 2 {
            stereoList.reserveCapacity(channelCount - 1)
            for left in 1..<(channelCount) {
                let right = left + 1
                let leftLabel = channelName(left)
                let rightLabel = channelName(right)
                let pairLabel = "\(left)–\(right) (\(leftLabel) / \(rightLabel))"
                stereoList.append(
                    .stereoOverlapPair(
                        leftChannel1Based: left,
                        rightChannel1Based: right,
                        systemName: pairLabel
                    )
                )
            }
        }

        return (mono: monoList, stereoOverlapPairs: stereoList)
    }
}

public struct AudioDeviceDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var isIPhoneMicrophone: Bool
    public var monoInputs: [AudioInputChannelSelection]
    public var stereoInputs: [AudioInputChannelSelection]

    public init(
        id: String,
        name: String,
        isIPhoneMicrophone: Bool = false,
        monoInputs: [AudioInputChannelSelection],
        stereoInputs: [AudioInputChannelSelection]
    ) {
        self.id = id
        self.name = name
        self.isIPhoneMicrophone = isIPhoneMicrophone
        self.monoInputs = monoInputs
        self.stereoInputs = stereoInputs
    }

    public static func makeWithChannelCount(
        id: String,
        name: String,
        isIPhoneMicrophone: Bool = false,
        channelCount: Int,
        systemChannelNames: [String] = []
    ) -> AudioDeviceDescriptor {
        let built = AudioInputChannelSelection.buildInputs(
            channelCount: channelCount,
            systemChannelNames: systemChannelNames
        )
        return AudioDeviceDescriptor(
            id: id,
            name: name,
            isIPhoneMicrophone: isIPhoneMicrophone,
            monoInputs: built.mono,
            stereoInputs: built.stereoOverlapPairs
        )
    }

    public static let defaultIPhoneMicrophone = AudioDeviceDescriptor.makeWithChannelCount(
        id: "iphone.mic",
        name: "iPhone Microphone",
        isIPhoneMicrophone: true,
        channelCount: 1,
        systemChannelNames: ["iPhone Mic"]
    )
}

public struct AudioOutputDeviceDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var channelCount: Int

    public init(id: String, name: String, channelCount: Int = 2) {
        self.id = id
        self.name = name
        self.channelCount = max(1, channelCount)
    }
}

public struct MixerSourceChannel: Identifiable, Codable, Equatable, Sendable {
    public static let minDelayMs: Int = -150
    public static let maxDelayMs: Int = 150
    public static let minVolume: Double = 0.0
    public static let maxVolume: Double = 1.5

    public var id: UUID
    public var deviceID: String
    public var deviceName: String
    public var inputSelection: AudioInputChannelSelection
    public var volume: Double
    public var panOrBalance: Double
    public var delayMilliseconds: Int
    public var isMuted: Bool
    public var isSoloed: Bool
    public var keepSpeechEnabled: Bool
    public var isExpandedInInspector: Bool

    public init(
        id: UUID = UUID(),
        deviceID: String,
        deviceName: String,
        inputSelection: AudioInputChannelSelection,
        volume: Double = 1.0,
        panOrBalance: Double = 0.0,
        delayMilliseconds: Int = 0,
        isMuted: Bool = false,
        isSoloed: Bool = false,
        keepSpeechEnabled: Bool = false,
        isExpandedInInspector: Bool = false
    ) {
        self.id = id
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.inputSelection = inputSelection
        self.volume = min(max(volume, Self.minVolume), Self.maxVolume)
        self.panOrBalance = min(max(panOrBalance, -1.0), 1.0)
        self.delayMilliseconds = min(max(delayMilliseconds, Self.minDelayMs), Self.maxDelayMs)
        self.isMuted = isMuted
        self.isSoloed = isSoloed
        self.keepSpeechEnabled = keepSpeechEnabled
        self.isExpandedInInspector = isExpandedInInspector
    }

    public mutating func resetPanToCenter() {
        panOrBalance = 0.0
    }

    public mutating func setDelayMilliseconds(_ ms: Int) {
        delayMilliseconds = min(max(ms, Self.minDelayMs), Self.maxDelayMs)
    }

    public func isAudibleInMix(anyChannelSoloed: Bool) -> Bool {
        if isMuted { return false }
        if anyChannelSoloed { return isSoloed }
        return true
    }
}

public enum ChannelMeterReading: Codable, Equatable, Sendable {
    case mono(peak: Float, rms: Float)
    case stereo(leftPeak: Float, leftRMS: Float, rightPeak: Float, rightRMS: Float)
}

public struct MixerLevelMeterFrame: Codable, Equatable, Sendable {
    public var sourceMeters: [UUID: ChannelMeterReading]
    public var masterLeftPeak: Float
    public var masterLeftRMS: Float
    public var masterRightPeak: Float
    public var masterRightRMS: Float

    public init(
        sourceMeters: [UUID: ChannelMeterReading] = [:],
        masterLeftPeak: Float = 0,
        masterLeftRMS: Float = 0,
        masterRightPeak: Float = 0,
        masterRightRMS: Float = 0
    ) {
        self.sourceMeters = sourceMeters
        self.masterLeftPeak = masterLeftPeak
        self.masterLeftRMS = masterLeftRMS
        self.masterRightPeak = masterRightPeak
        self.masterRightRMS = masterRightRMS
    }
}

public struct MixerState: Codable, Equatable, Sendable {
    public var sources: [MixerSourceChannel]
    public var masterVolume: Double
    public var masterSampleRate: MasterSampleRate
    public var masterAudioFormat: MasterAudioFormat
    public var monitoringEnabled: Bool
    public var monitoringOutputDeviceID: String?
    public var availableInputDevices: [AudioDeviceDescriptor]
    public var availableOutputDevices: [AudioOutputDeviceDescriptor]

    public init(
        sources: [MixerSourceChannel] = [],
        masterVolume: Double = 1.0,
        masterSampleRate: MasterSampleRate = .hz48000,
        masterAudioFormat: MasterAudioFormat = .aac160k,
        monitoringEnabled: Bool = false,
        monitoringOutputDeviceID: String? = nil,
        availableInputDevices: [AudioDeviceDescriptor] = [],
        availableOutputDevices: [AudioOutputDeviceDescriptor] = []
    ) {
        self.sources = sources
        self.masterVolume = min(max(masterVolume, 0.0), 1.5)
        self.masterSampleRate = masterSampleRate
        self.masterAudioFormat = masterAudioFormat
        self.monitoringEnabled = monitoringEnabled
        self.monitoringOutputDeviceID = monitoringOutputDeviceID
        self.availableInputDevices = availableInputDevices
        self.availableOutputDevices = availableOutputDevices
    }

    public var hasAnySoloedChannel: Bool {
        sources.contains(where: \.isSoloed)
    }

    public mutating func addSource(_ channel: MixerSourceChannel) {
        sources.append(channel)
    }

    public mutating func removeSource(id: UUID) {
        sources.removeAll(where: { $0.id == id })
    }

    public mutating func updateSource(id: UUID, _ mutate: (inout MixerSourceChannel) -> Void) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sources[idx])
    }
}

// MARK: - Metronome Models (9 Sounds, 1–999 BPM, Enter-Only Commit, 1–8 Beats)

public enum MetronomeSound: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case wood
    case digital
    case soft
    case sharp
    case thin
    case wide
    case kick
    case snare
    case hiHat

    public var localizationKey: L10nKey {
        switch self {
        case .wood: return .metronomeSoundWood
        case .digital: return .metronomeSoundDigital
        case .soft: return .metronomeSoundSoft
        case .sharp: return .metronomeSoundSharp
        case .thin: return .metronomeSoundThin
        case .wide: return .metronomeSoundWide
        case .kick: return .metronomeSoundKick
        case .snare: return .metronomeSoundSnare
        case .hiHat: return .metronomeSoundHiHat
        }
    }

    public func localizedName(using l10n: LocalizationManager = .shared) -> String {
        l10n.tr(localizationKey)
    }
}

public struct MetronomeConfiguration: Codable, Equatable, Sendable {
    public static let minBPM: Int = 1
    public static let maxBPM: Int = 999
    public static let minBeats: Int = 1
    public static let maxBeats: Int = 8

    public var isRunning: Bool
    public var activeBPM: Int
    public var pendingBPMText: String
    public var beatsPerBar: Int
    public var accentedBeats: [Bool]
    public var sound: MetronomeSound
    public var volume: Double
    public var recordInMasterMix: Bool

    public init(
        isRunning: Bool = false,
        activeBPM: Int = 120,
        pendingBPMText: String? = nil,
        beatsPerBar: Int = 4,
        accentedBeats: [Bool]? = nil,
        sound: MetronomeSound = .wood,
        volume: Double = 0.8,
        recordInMasterMix: Bool = false
    ) {
        let clampedBPM = Self.clampBPM(activeBPM)
        let clampedBeats = Self.clampBeats(beatsPerBar)
        self.isRunning = isRunning
        self.activeBPM = clampedBPM
        self.pendingBPMText = pendingBPMText ?? "\(clampedBPM)"
        self.beatsPerBar = clampedBeats
        if let providedAccents = accentedBeats {
            self.accentedBeats = Self.normalizedAccents(providedAccents, beatsPerBar: clampedBeats)
        } else {
            var defaults = Array(repeating: false, count: clampedBeats)
            defaults[0] = true
            self.accentedBeats = defaults
        }
        self.sound = sound
        self.volume = min(max(volume, 0.0), 1.0)
        self.recordInMasterMix = recordInMasterMix
    }

    public static func clampBPM(_ value: Int) -> Int {
        min(max(value, minBPM), maxBPM)
    }

    public static func clampBeats(_ value: Int) -> Int {
        min(max(value, minBeats), maxBeats)
    }

    public static func normalizedAccents(_ raw: [Bool], beatsPerBar: Int) -> [Bool] {
        let count = clampBeats(beatsPerBar)
        if raw.count == count {
            return raw
        } else if raw.count > count {
            return Array(raw.prefix(count))
        } else {
            return raw + Array(repeating: false, count: count - raw.count)
        }
    }

    /// Commits manually typed `pendingBPMText` ONLY when the user presses Enter/Return.
    @discardableResult
    public mutating func commitPendingBPMOnEnter() -> Bool {
        let trimmed = pendingBPMText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed) else {
            pendingBPMText = "\(activeBPM)"
            return false
        }
        let clamped = Self.clampBPM(parsed)
        activeBPM = clamped
        pendingBPMText = "\(clamped)"
        return true
    }

    public mutating func setBeatsPerBar(_ beats: Int) {
        let clamped = Self.clampBeats(beats)
        beatsPerBar = clamped
        accentedBeats = Self.normalizedAccents(accentedBeats, beatsPerBar: clamped)
    }

    public mutating func toggleAccent(beatIndexZeroBased: Int) {
        guard beatIndexZeroBased >= 0 && beatIndexZeroBased < accentedBeats.count else { return }
        accentedBeats[beatIndexZeroBased].toggle()
    }

    public mutating func resetAllAccents() {
        accentedBeats = Array(repeating: false, count: beatsPerBar)
    }
}

public struct MetronomeActiveInterval: Codable, Equatable, Sendable {
    public var startTakeTimeSeconds: Double
    public var endTakeTimeSeconds: Double?
    public var bpm: Int
    public var beatsPerBar: Int
    public var accentedBeats: [Bool]
    public var sound: MetronomeSound
    public var volume: Double

    public init(
        startTakeTimeSeconds: Double,
        endTakeTimeSeconds: Double? = nil,
        bpm: Int,
        beatsPerBar: Int,
        accentedBeats: [Bool],
        sound: MetronomeSound,
        volume: Double
    ) {
        self.startTakeTimeSeconds = max(0, startTakeTimeSeconds)
        self.endTakeTimeSeconds = endTakeTimeSeconds
        self.bpm = MetronomeConfiguration.clampBPM(bpm)
        self.beatsPerBar = MetronomeConfiguration.clampBeats(beatsPerBar)
        self.accentedBeats = MetronomeConfiguration.normalizedAccents(accentedBeats, beatsPerBar: self.beatsPerBar)
        self.sound = sound
        self.volume = min(max(volume, 0.0), 1.0)
    }
}

// MARK: - Studio Setups & Ghost Frame Models

public struct StudioSetup: Identifiable, Codable, Equatable, Sendable {
    public static let minGhostOpacity: Double = 0.15
    public static let maxGhostOpacity: Double = 0.85
    public static let defaultGhostOpacity: Double = 0.40

    public var id: UUID
    public var name: String
    public var updatedAt: Date
    public var selectedSourceID: String?
    public var captureParameters: CaptureParameters
    public var cropRect: NormalizedCropRect
    public var previewPreset: PreviewPreset
    public var mixerState: MixerState
    public var saveOptions: RecordingSaveOptions
    public var referenceGhostImagePath: String?
    public var ghostOverlayEnabled: Bool
    public var ghostOverlayOpacity: Double

    public init(
        id: UUID = UUID(),
        name: String,
        updatedAt: Date = Date(),
        selectedSourceID: String? = nil,
        captureParameters: CaptureParameters = CaptureParameters(),
        cropRect: NormalizedCropRect = .fullFrame,
        previewPreset: PreviewPreset = .p1080Detailed,
        mixerState: MixerState = MixerState(),
        saveOptions: RecordingSaveOptions = RecordingSaveOptions(),
        referenceGhostImagePath: String? = nil,
        ghostOverlayEnabled: Bool = false,
        ghostOverlayOpacity: Double = Self.defaultGhostOpacity
    ) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.selectedSourceID = selectedSourceID
        self.captureParameters = captureParameters
        self.cropRect = cropRect
        self.previewPreset = previewPreset
        self.mixerState = mixerState
        self.saveOptions = saveOptions
        self.referenceGhostImagePath = referenceGhostImagePath
        self.ghostOverlayEnabled = ghostOverlayEnabled
        self.ghostOverlayOpacity = min(max(ghostOverlayOpacity, Self.minGhostOpacity), Self.maxGhostOpacity)
    }
}

// MARK: - Built-In Mac NLE Models & Non-Destructive Ripple Splice Engine

public struct TimeRangeSegment: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var startSeconds: Double
    public var endSeconds: Double

    public init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double) {
        let s = max(0.0, startSeconds)
        let e = max(s, endSeconds)
        self.id = id
        self.startSeconds = s
        self.endSeconds = e
    }

    public var durationSeconds: Double {
        max(0.0, endSeconds - startSeconds)
    }
}

public enum AudioPluginFormat: String, Codable, Equatable, Hashable, Sendable {
    case audioUnit
    case vst3
}

public struct AudioUnitEffectInstanceDescriptor: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var pluginFormat: AudioPluginFormat
    public var componentType: UInt32
    public var componentSubType: UInt32
    public var componentManufacturer: UInt32
    public var vst3BundlePath: String?
    public var vst3ClassIDHex: String?
    public var name: String
    public var isBypassed: Bool
    public var presetData: Data?
    public var parameterValues: [UInt64: Float]

    public init(
        id: UUID = UUID(),
        pluginFormat: AudioPluginFormat = .audioUnit,
        componentType: UInt32 = 0,
        componentSubType: UInt32 = 0,
        componentManufacturer: UInt32 = 0,
        vst3BundlePath: String? = nil,
        vst3ClassIDHex: String? = nil,
        name: String,
        isBypassed: Bool = false,
        presetData: Data? = nil,
        parameterValues: [UInt64: Float] = [:]
    ) {
        self.id = id
        self.pluginFormat = pluginFormat
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
        self.vst3BundlePath = vst3BundlePath
        self.vst3ClassIDHex = vst3ClassIDHex
        self.name = name
        self.isBypassed = isBypassed
        self.presetData = presetData
        self.parameterValues = parameterValues
    }

    enum CodingKeys: String, CodingKey {
        case id, pluginFormat, componentType, componentSubType, componentManufacturer
        case vst3BundlePath, vst3ClassIDHex, name, isBypassed, presetData, parameterValues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.pluginFormat = (try? c.decodeIfPresent(AudioPluginFormat.self, forKey: .pluginFormat)) ?? .audioUnit
        self.componentType = (try? c.decodeIfPresent(UInt32.self, forKey: .componentType)) ?? 0
        self.componentSubType = (try? c.decodeIfPresent(UInt32.self, forKey: .componentSubType)) ?? 0
        self.componentManufacturer = (try? c.decodeIfPresent(UInt32.self, forKey: .componentManufacturer)) ?? 0
        self.vst3BundlePath = try? c.decodeIfPresent(String.self, forKey: .vst3BundlePath)
        self.vst3ClassIDHex = try? c.decodeIfPresent(String.self, forKey: .vst3ClassIDHex)
        self.name = try c.decode(String.self, forKey: .name)
        self.isBypassed = (try? c.decodeIfPresent(Bool.self, forKey: .isBypassed)) ?? false
        self.presetData = try? c.decodeIfPresent(Data.self, forKey: .presetData)
        self.parameterValues = (try? c.decodeIfPresent([UInt64: Float].self, forKey: .parameterValues)) ?? [:]
    }
}

public struct NLEAudioTrackModel: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var filePath: String
    public var isEmbeddedVideoAudio: Bool
    public var volume: Float
    public var pan: Float
    public var isMuted: Bool
    public var effectChain: [AudioUnitEffectInstanceDescriptor]

    public init(
        id: UUID = UUID(),
        title: String,
        filePath: String,
        isEmbeddedVideoAudio: Bool = false,
        volume: Float = 1.0,
        pan: Float = 0.0,
        isMuted: Bool = false,
        effectChain: [AudioUnitEffectInstanceDescriptor] = []
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.isEmbeddedVideoAudio = isEmbeddedVideoAudio
        self.volume = min(max(volume, 0.0), 1.5)
        self.pan = min(max(pan, -1.0), 1.0)
        self.isMuted = isMuted
        self.effectChain = effectChain
    }

    public mutating func addEffect(_ effect: AudioUnitEffectInstanceDescriptor) {
        effectChain.append(effect)
    }

    public mutating func removeEffect(id: UUID) {
        effectChain.removeAll(where: { $0.id == id })
    }

    public mutating func setEffectParameter(effectID: UUID, address: UInt64, value: Float) {
        guard let idx = effectChain.firstIndex(where: { $0.id == effectID }) else { return }
        effectChain[idx].parameterValues[address] = value
    }
}

public struct NLEProjectModel: Codable, Equatable, Sendable {
    public static let minimumRemainingDurationSeconds: Double = 0.05
    public static let minimumCutSpanSeconds: Double = 0.01

    public var sourceVideoPath: String
    public var originalDurationSeconds: Double
    public var keptSegments: [TimeRangeSegment]
    public var undoStack: [[TimeRangeSegment]]
    public var inPointSeconds: Double?
    public var outPointSeconds: Double?
    public var audioTracks: [NLEAudioTrackModel]

    public init(
        sourceVideoPath: String,
        originalDurationSeconds: Double,
        keptSegments: [TimeRangeSegment]? = nil,
        undoStack: [[TimeRangeSegment]] = [],
        inPointSeconds: Double? = nil,
        outPointSeconds: Double? = nil,
        audioTracks: [NLEAudioTrackModel] = []
    ) {
        let safeDuration = max(Self.minimumRemainingDurationSeconds, originalDurationSeconds)
        self.sourceVideoPath = sourceVideoPath
        self.originalDurationSeconds = safeDuration
        if let provided = keptSegments, !provided.isEmpty {
            self.keptSegments = provided
        } else {
            self.keptSegments = [TimeRangeSegment(startSeconds: 0.0, endSeconds: safeDuration)]
        }
        self.undoStack = undoStack
        self.inPointSeconds = inPointSeconds
        self.outPointSeconds = outPointSeconds
        self.audioTracks = audioTracks
    }

    public var totalEditedDurationSeconds: Double {
        keptSegments.reduce(0.0) { $0 + $1.durationSeconds }
    }

    public var canUndoCut: Bool {
        !undoStack.isEmpty
    }

    public mutating func setInPoint(_ editedTimeSeconds: Double?) {
        guard let t = editedTimeSeconds else {
            inPointSeconds = nil
            return
        }
        let clamped = min(max(0.0, t), totalEditedDurationSeconds)
        inPointSeconds = clamped
        if let out = outPointSeconds, out < clamped {
            outPointSeconds = clamped
        }
    }

    public mutating func setOutPoint(_ editedTimeSeconds: Double?) {
        guard let t = editedTimeSeconds else {
            outPointSeconds = nil
            return
        }
        let clamped = min(max(0.0, t), totalEditedDurationSeconds)
        outPointSeconds = clamped
        if let inp = inPointSeconds, inp > clamped {
            inPointSeconds = clamped
        }
    }

    /// Maps an edited timeline timestamp in `[0, totalEditedDurationSeconds]` to the corresponding source media timestamp.
    public func editedTimeToSourceTime(_ editedTime: Double) -> Double {
        guard !keptSegments.isEmpty else { return 0.0 }
        let clamped = min(max(0.0, editedTime), totalEditedDurationSeconds)
        var cursor = 0.0
        for segment in keptSegments {
            let len = segment.durationSeconds
            if clamped <= cursor + len {
                return segment.startSeconds + (clamped - cursor)
            }
            cursor += len
        }
        return keptSegments.last?.endSeconds ?? 0.0
    }

    /// Trims everything before `editedTimeSeconds` (or `inPointSeconds` if nil).
    @discardableResult
    public mutating func trimStart(at editedTimeSeconds: Double? = nil) -> Bool {
        guard let target = editedTimeSeconds ?? inPointSeconds else { return false }
        return removeEditedRange(from: 0.0, to: target)
    }

    /// Trims everything after `editedTimeSeconds` (or `outPointSeconds` if nil).
    @discardableResult
    public mutating func trimEnd(at editedTimeSeconds: Double? = nil) -> Bool {
        guard let target = editedTimeSeconds ?? outPointSeconds else { return false }
        return removeEditedRange(from: target, to: totalEditedDurationSeconds)
    }

    /// Cuts `[from, to]` on the edited timeline and ripple-splices the remaining segments together seamlessly.
    @discardableResult
    public mutating func cutMiddle(from startEditedSeconds: Double? = nil, to endEditedSeconds: Double? = nil) -> Bool {
        guard let cutStart = startEditedSeconds ?? inPointSeconds,
              let cutEnd = endEditedSeconds ?? outPointSeconds else {
            return false
        }
        return removeEditedRange(from: cutStart, to: cutEnd)
    }

    @discardableResult
    private mutating func removeEditedRange(from rawStart: Double, to rawEnd: Double) -> Bool {
        let total = totalEditedDurationSeconds
        let cutStart = min(max(0.0, rawStart), total)
        let cutEnd = min(max(cutStart, rawEnd), total)
        let cutLength = cutEnd - cutStart

        guard cutLength >= Self.minimumCutSpanSeconds else {
            return false
        }
        guard (total - cutLength) >= Self.minimumRemainingDurationSeconds else {
            return false
        }

        var nextSegments: [TimeRangeSegment] = []
        var cursor = 0.0
        let epsilon = 1e-6

        for segment in keptSegments {
            let segLen = segment.durationSeconds
            let segEditStart = cursor
            let segEditEnd = cursor + segLen
            cursor = segEditEnd

            if segEditEnd <= cutStart + epsilon || segEditStart >= cutEnd - epsilon {
                // Disjoint from cut interval: keep entire segment
                nextSegments.append(segment)
                continue
            }

            // Left remainder before cutStart
            if cutStart > segEditStart + epsilon {
                let leftDuration = cutStart - segEditStart
                nextSegments.append(
                    TimeRangeSegment(
                        startSeconds: segment.startSeconds,
                        endSeconds: segment.startSeconds + leftDuration
                    )
                )
            }

            // Right remainder after cutEnd
            if cutEnd < segEditEnd - epsilon {
                let rightOffset = cutEnd - segEditStart
                nextSegments.append(
                    TimeRangeSegment(
                        startSeconds: segment.startSeconds + rightOffset,
                        endSeconds: segment.endSeconds
                    )
                )
            }
        }

        guard !nextSegments.isEmpty else {
            return false
        }

        undoStack.append(keptSegments)
        keptSegments = Self.coalesceAdjacentSourceSegments(nextSegments)
        inPointSeconds = nil
        outPointSeconds = nil
        return true
    }

    @discardableResult
    public mutating func undoCut() -> Bool {
        guard let previous = undoStack.popLast() else {
            return false
        }
        keptSegments = previous
        inPointSeconds = nil
        outPointSeconds = nil
        return true
    }

    public mutating func revertToOriginal() {
        undoStack.removeAll()
        keptSegments = [TimeRangeSegment(startSeconds: 0.0, endSeconds: originalDurationSeconds)]
        inPointSeconds = nil
        outPointSeconds = nil
    }

    private static func coalesceAdjacentSourceSegments(_ segments: [TimeRangeSegment]) -> [TimeRangeSegment] {
        guard var current = segments.first else { return [] }
        var merged: [TimeRangeSegment] = []
        for seg in segments.dropFirst() {
            if abs(seg.startSeconds - current.endSeconds) < 1e-5 {
                current.endSeconds = seg.endSeconds
            } else {
                merged.append(current)
                current = seg
            }
        }
        merged.append(current)
        return merged
    }
}

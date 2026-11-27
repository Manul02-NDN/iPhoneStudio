# Architecture & Module Contract: iPhone Studio (macOS) & iPhone Studio Camera (iOS)

> **Transport Mandate**: Throughout the entire suite, **LANVid (`LVSP v1` via `Vendor/LanVidCore.xcframework`)** powers all ultra-low-latency LAN video & audio streaming and public broadcasting.

---

## 1. Build Environment, Deployment Targets & Repository Layout

### 1.1 Environment & Targets
- **Swift Tools Version**: `6.0` with `swiftLanguageModes: [.v5]` (Swift 5 language mode under Xcode 27.2 / Swift 6.4 toolchain, enabling native `.macOS(.v15)` and `.iOS(.v18)` deployment targets alongside clean interoperability across `AVFoundation`, `CoreAudio`, `AudioToolbox`, `VideoToolbox`, and `Network`).
- **Minimum Deployment Targets**:
  - **macOS**: `15.0`
  - **iOS**: `18.0` (using `if #available(iOS 26.0, *)` with `.glassEffect(.regular, in: ...)` for native Liquid Glass on iOS 26.6+, and `.ultraThinMaterial` fallback on iOS 18–25).
- **Code Signing**:
  - `DEVELOPMENT_TEAM`: `9SN7V4SC2S`
  - macOS Bundle ID: `com.pashamac.iphonestudio.mac` (`iPhone Studio`)
  - iOS Bundle ID: `com.pashamac.iphonestudio.camera` (`iPhone Studio Camera`)

### 1.2 Directory Structure
```text
iPhoneStudio/
├── SPECIFICATION.md
├── ARCHITECTURE.md
├── SPEC_CHECKLIST.md
├── Package.swift
├── project.yml
├── Vendor/
│   └── LanVidCore.xcframework # Native C/C++ LVSP v1 ultra-low-latency SIMD/VideoToolbox AV engine
├── Sources/
│   ├── StudioCore/          # Platform-independent domain models, localization, Bonjour, pairing, encrypted control/transfer, clock sync, disk/journal
│   ├── StudioLANVid/        # Native LanVidCore (LVSP v1) zero-copy sender/receiver, LAN auto-discovery, public broadcaster, adaptive ABR, JPEG fallback & chaos proxy
│   ├── StudioMedia/         # Cross-platform camera capture, SDR Rec.709, VT codecs, crop/zoom renderer, Photos, CoreAudio/AVAudioEngine mixer, Keep Speech, Metronome
│   ├── StudioMacUI/         # macOS SwiftUI + AppKit Monitor, Inspector, Mixer, Metronome, Setups/Ghost Frame, Takes, Built-in NLE + AUv2/AUv3 Editor
│   └── StudioIOSUI/         # iOS Fullscreen Camera, Liquid Glass adaptive bottom bar, Settings, Public LANVid, Pairing/Disconnect, Remote Mixer
├── Tests/
│   ├── StudioCoreTests/
│   ├── StudioLANVidTests/
│   ├── StudioMediaTests/
│   ├── StudioMacTests/
│   └── StudioIOSTests/
└── Apps/
    ├── iPhoneStudioMac/
    │   ├── iPhoneStudioMacApp.swift
    │   ├── Info.plist
    │   └── iPhoneStudioMac.entitlements
    └── iPhoneStudioCamera/
        ├── iPhoneStudioCameraApp.swift
        ├── Info.plist
        └── iPhoneStudioCamera.entitlements
```

### 1.3 Module Dependency Graph
```mermaid
flowchart TD
    AppMac["Apps/iPhoneStudioMac"] --> StudioMacUI
    AppIOS["Apps/iPhoneStudioCamera"] --> StudioIOSUI
    StudioMacUI --> StudioMedia
    StudioIOSUI --> StudioMedia
    StudioMacUI --> StudioLANVid
    StudioIOSUI --> StudioLANVid
    StudioMacUI --> StudioCore
    StudioIOSUI --> StudioCore
    StudioMedia --> StudioLANVid
    StudioMedia --> StudioCore
    StudioLANVid --> LanVidCore
    StudioLANVid --> StudioCore
```

---

## 2. Module 1: `StudioCore`

`StudioCore` has **zero** UI framework dependencies (`Foundation`, `Network`, `CryptoKit`, `Security`, `Observation`). Everything is `Codable`, `Sendable`, and `Equatable` so state snapshots travel seamlessly over the encrypted Mac ↔ iPhone control channel and persist cleanly to disk.

### 2.1 Localization (`StudioLanguage` & `LocalizationManager`)
- **Supported Languages** (`StudioLanguage: String, CaseIterable, Codable, Sendable`):
  - `.en` — `"English"` (**Default**)
  - `.uk` — `"Українська"`
  - `.ru` — `"Русский"`
- **Per-Device Persistence**:
  - Stored in `UserDefaults.standard` under `"studio.selectedLanguage"` independently on Mac and iPhone.
  - Language selection is **never** overwritten by peer state sync messages (Section 10).
- **API**:
  ```swift
  @Observable
  public final class LocalizationManager: @unchecked Sendable {
      public static let shared: LocalizationManager
      public var language: StudioLanguage { get set }
      public func tr(_ key: L10nKey, _ args: CVarArg...) -> String
  }
  ```
  Every UI string across Mac and iPhone MUST resolve through `LocalizationManager` (`L10nKey`) with complete `en`, `uk`, and `ru` translations.

### 2.2 Camera, Lens, Resolution, FPS, Codec & Bitrate Domain Models
- **`VideoSourceDescriptor: Identifiable, Codable, Equatable, Sendable`**:
  - `id: String` (device unique ID or paired iPhone `deviceID`)
  - `kind: VideoSourceKind` (`.remoteIPhone`, `.macBuiltInFaceTime`, `.macExternalCamera`)
  - `displayName: String`
  - `isConnected: Bool`
  - `isPairedTrusted: Bool`
- **`PhysicalLens: Identifiable, Codable, Equatable, Hashable, Sendable`**:
  - `id: String` (`"back.ultrawide.0_5x"`, `"back.wide.1x"`, `"back.tele.2x"`, `"back.tele.3x"`, `"back.tele.5x"`, `"front.1x"`, `"mac.primary"`, etc.)
  - `kind: LensKind` (`.ultraWide0_5x`, `.wide1x`, `.telephoto2x`, `.telephoto3x`, `.telephoto5x`, `.front`, `.macCamera`, `.other(zoomLabel: String)`)
  - `minZoomFactor: Double`, `maxZoomFactor: Double`
- **`CaptureResolution: String, CaseIterable, Codable, Comparable, Sendable`**:
  - `.r480p` (`854×480` or sensor native `640×480`, labeled `"480p"`)
  - `.r720p` (`1280×720`, labeled `"720p HD"`)
  - `.r1080p` (`1920×1080`, labeled `"Full HD (1080p)"`)
  - `.r1440p` (`2560×1440`, labeled `"2K / 1440p"` — native sensor format if present, or hardware-scaled from `3840×2160` when camera supports 4K at target FPS)
  - `.r2160p` (`3840×2160`, labeled `"4K (2160p)"`)
- **`CaptureOrientation: String, CaseIterable, Codable, Sendable`**:
  - `.landscape` (16:9, e.g., `1920×1080`)
  - `.portrait` (9:16, e.g., `1080×1920`)
- **`VideoCodecOption: String, CaseIterable, Codable, Sendable`**:
  - `.h264` (`avc1`, High Profile)
  - `.h264Compatible` (`avc1`, Most Compatible Baseline/Main Profile + Rec.709 + AAC compatibility)
  - `.hevc` (`hvc1`, Main Profile SDR Rec.709)
- **`BitrateTable`**:
  - `public static func availableMbps(codec: VideoCodecOption, resolution: CaptureResolution, fps: Int) -> [Int]`
  - Returns realistic studio Mbps tiers tailored to `(codec, resolution, fps)`:
    - `480p`: H.264 `[2, 4, 6, 8]` (60fps: `[4, 6, 10, 12]`), HEVC `[1, 2, 4, 6]`
    - `720p`: H.264 `[6, 10, 15, 20]` (60fps: `[10, 16, 24, 30]`), HEVC `[4, 8, 12, 16]`
    - `1080p`: H.264 `[12, 20, 30, 45]` (60fps: `[20, 35, 50, 70]`, 120fps: `[35, 55, 80, 100]`), HEVC `[8, 15, 25, 35]` (60fps: `[15, 25, 40, 55]`, 120fps: `[25, 45, 65, 85]`)
    - `1440p`: H.264 `[20, 35, 50, 75]` (60fps: `[35, 55, 80, 110]`), HEVC `[14, 25, 40, 60]` (60fps: `[25, 40, 60, 85]`)
    - `2160p (4K)`: H.264 `[35, 55, 80, 120]` (60fps: `[55, 85, 120, 160]`, 120fps: `[90, 140, 200]`), HEVC `[25, 40, 60, 90]` (60fps: `[40, 65, 100, 140]`, 120fps: `[70, 110, 160]`)
- **`CameraCapabilityMatrix: Codable, Equatable, Sendable`**:
  - Maps each `PhysicalLens.id` to supported `[CaptureResolution: [Int]]` (e.g. `[30, 60, 120]` on iPhone, or exact queried FPS values `[15, 24, 25, 30, 60]` on Mac cameras), supported `[VideoCodecOption]`, and zoom bounds.
- **`CaptureParameters: Codable, Equatable, Sendable`**:
  - `lensID: String`
  - `resolution: CaptureResolution`
  - `fps: Int`
  - `codec: VideoCodecOption`
  - `targetBitrateMbps: Int`
  - `orientation: CaptureOrientation`
  - `cameraZoomFactor: Double`
  - `sdrColorPipelineEnabled: Bool` (always `true` for Rec.709 predictable SDR brightness)

### 2.3 Preview Presets & Telemetry Models
- **`PreviewPreset: String, CaseIterable, Codable, Comparable, Sendable`**:
  - `.p480Light` — `"480p Light"` (`854×480`, max `30` fps, target LANVid encode `2.5 Mbps`)
  - `.p720Smooth` — `"720p Smooth"` (`1280×720`, max `60` fps, target LANVid encode `6.0 Mbps`)
  - `.p1080Detailed` — `"1080p Detailed"` (`1920×1080`, max `60` fps, target LANVid encode `12.0 Mbps`)
  - `.p1440_2K` — `"1440p 2K"` (`2560×1440`, max `60` fps, target LANVid encode `20.0 Mbps`)
  - `.p2160_4K` — `"2160p 4K"` (`3840×2160`, max `60` fps, target LANVid encode `35.0 Mbps`)
- **`PreviewTransportMode: String, Codable, Equatable, Sendable`**:
  - `.lanvidPrivate`
  - `.jpegFallback`
  - `.localCameraDirect`
- **`NetworkBitrateDisplay: Codable, Equatable, Sendable`**:
  - `.measuredJpegBitsPerSecond(Double)` — computed strictly from received JPEG frame payload bytes over rolling 1-second window.
  - `.measuredLANVidMbps(Double)` — live stream bitrate reported by `LV_StreamStats` (`mbps > 0`).
  - `.unavailableForLANVid` — displayed as `"Unavailable"` / `"Недоступно"` when LANVid stream bitrate is not yet measured.
- **`PreviewTelemetry: Codable, Equatable, Sendable`**:
  - `transportMode: PreviewTransportMode`
  - `requestedPreset: PreviewPreset`
  - `effectivePreset: PreviewPreset` (reflects automatic bandwidth step-down)
  - `actualWidth: Int`, `actualHeight: Int`
  - `actualFPS: Double`
  - `networkBitrate: NetworkBitrateDisplay`
  - `rttMilliseconds: Double`
  - `droppedStaleFrames: UInt64`
- **`DiscoveredLANVidReceiverInfo: Codable, Equatable, Hashable, Identifiable, Sendable`**:
  - `ip: String`, `port: UInt16`, `rttMs: UInt32`, `name: String`, `os: String`, `simd: String` (`id == "\(ip):\(port)"`)
- **`PublicLANVidBroadcastConfig: Codable, Equatable, Sendable`**:
  - `isEnabled: Bool`
  - `preset: PreviewPreset`
  - `codec: VideoCodecOption` (default `.hevc`)
  - `targetHost: String` (`""` = auto-discover LAN receivers on UDP `5099`)
  - `targetPort: UInt16` (default `5000`)
  - `activeClientCount: Int`
  - `discoveredReceivers: [DiscoveredLANVidReceiverInfo]`
  - `advertisedURLs: [String]` (e.g. `lanvid://192.168.1.42:5000`)

### 2.4 Crop, Zoom & Minimap Models
- **`NormalizedCropRect: Codable, Equatable, Sendable`**:
  - `x: Double, y: Double, width: Double, height: Double` in `[0, 1]`, invariant: `width == height` in normalized space preserves source aspect ratio!
  - `public static let fullFrame = NormalizedCropRect(x: 0, y: 0, width: 1, height: 1)`
  - `public var isCropped: Bool { width < 0.999 || height < 0.999 }`
  - Helpers for aspect-locked marquee selection, double-click zoom (`zoomIn(around normalizedPoint: CGPoint, factor: Double = 2.0)`), pan clamping within `[0, 1]`, `+`/`-` zoom steps, and reset (`fullFrame`).
- **`CropKeyframe: Codable, Equatable, Sendable`**:
  - `timeSeconds: Double` (relative to take start excluding paused intervals)
  - `crop: NormalizedCropRect`
- **`MinimapCorner: String, CaseIterable, Codable, Sendable`**:
  - `.topLeading`, `.topTrailing`, `.bottomLeading`, `.bottomTrailing`
- **`MinimapLayoutState: Codable, Equatable, Sendable`**:
  - `pinnedCorner: MinimapCorner`
  - `widthPoints: Double` (clamped `140...360`, resizable by dragging edge/corner)

### 2.5 Recording, Destination, Takes & Incomplete Takes Journal
- **`SaveDestination: String, CaseIterable, Codable, Sendable`**:
  - `.macFolder`
  - `.iPhonePhotos`
- **`MasterSampleRate: Int, CaseIterable, Codable, Sendable`**:
  - `.hz44100 = 44100` (`"44.1 kHz"`)
  - `.hz48000 = 48000` (`"48 kHz"`)
- **`MasterAudioFormat: String, CaseIterable, Codable, Sendable`**:
  - `.aac160k` (`"MPEG-4 AAC 160 kbps"`)
  - `.pcm16` (`"PCM 16-bit"`)
  - `.pcm24` (`"PCM 24-bit"`)
- **`RecordingSaveOptions: Codable, Equatable, Sendable`**:
  - `destination: SaveDestination`
  - `customFileNamePrefix: String`
  - `macSaveFolderPath: String`
  - `macSaveFolderBookmark: Data?`
  - `compactH264AACMode: Bool` (convenience toggle locking H.264 + AAC 160 kbps)
  - `saveSeparateSourceStems48k24bit: Bool`
  - `keepFullFrameWhenCropped: Bool`
- **`RecordingLifecycleState: Codable, Equatable, Sendable`**:
  - `.idle`
  - `.preparing(takeID: UUID)`
  - `.recording(takeID: UUID, elapsedSeconds: Double)`
  - `.paused(takeID: UUID, elapsedSeconds: Double)`
  - `.finalizingTransfer(takeID: UUID, progress: Double)`
  - `.processingAudioAndMuxing(takeID: UUID, progress: Double)`
  - `.cancellingConfirmation(takeID: UUID)`
- **`CompletedTakeRecord: Identifiable, Codable, Equatable, Sendable`**:
  - `id: UUID`
  - `displayName: String`
  - `createdAt: Date`
  - `outputFileURLPath: String`
  - `fullFrameFileURLPath: String?`
  - `stemFilePaths: [TakeStemDescriptor]` (each with source name, `48 kHz / 24-bit` WAV/CAF path, including Metronome stem if enabled)
  - `resolutionWidth: Int`, `resolutionHeight: Int`
  - `fps: Double`
  - `videoCodec: VideoCodecOption`
  - `audioFormat: MasterAudioFormat`, `sampleRate: MasterSampleRate`
  - `durationSeconds: Double`
  - `measuredVideoAverageBitrateMbps: Double` (computed from actual `AVAssetTrack` sample bytes / duration)
  - `savedToIPhonePhotosAssetID: String?`
- **`IncompleteTakeEntry: Identifiable, Codable, Equatable, Sendable`**:
  - `id: UUID`
  - `takeName: String`
  - `startedAt: Date`
  - `sourceDeviceID: String`
  - `destination: SaveDestination`
  - `remoteTempVideoPath: String?`
  - `localPartialVideoPath: String?`
  - `expectedBytes: Int64`, `transferredBytes: Int64`
  - `expectedSHA256Hex: String?`
  - `localMasterAudioPath: String?`
  - `stemPaths: [TakeStemDescriptor]`
  - `cropKeyframes: [CropKeyframe]`
  - `keepFullFrame: Bool`
  - `status: IncompleteTakeStatus` (`.interrupted`, `.retrying`, `.deferred`, `.failed(reason: String)`)

### 2.6 Audio Mixer, Metronome, Setups & NLE Models
- **`AudioInputChannelSelection: Codable, Equatable, Hashable, Sendable`**:
  - `.mono(channelIndex1Based: Int, systemName: String)`
  - `.stereoOverlapPair(leftChannel1Based: Int, rightChannel1Based: Int, systemName: String)` — generated for every adjacent overlapping pair `(1,2), (2,3), (3,4), ..., (N-1,N)`!
- **`AudioDeviceDescriptor: Identifiable, Codable, Equatable, Sendable`**:
  - `id: String` (`"iphone.mic"` or CoreAudio `AudioDeviceUID`)
  - `name: String`
  - `isIPhoneMicrophone: Bool`
  - `monoInputs: [AudioInputChannelSelection]`
  - `stereoInputs: [AudioInputChannelSelection]` (overlapping pairs `1-2`, `2-3`, `3-4`, ...)
- **`MixerSourceChannel: Identifiable, Codable, Equatable, Sendable`**:
  - `id: UUID`
  - `deviceID: String`
  - `deviceName: String`
  - `inputSelection: AudioInputChannelSelection`
  - `volume: Double` (`0.0 ... 1.5`, `1.0` = 0 dB unity)
  - `panOrBalance: Double` (`-1.0 ... +1.0`, `0.0` = center; Pan for Mono, Balance for Stereo)
  - `delayMilliseconds: Int` (`-150 ... +150`, step `1` ms)
  - `isMuted: Bool` (Red indicator)
  - `isSoloed: Bool` (Yellow indicator)
  - `keepSpeechEnabled: Bool` («Оставить речь» post-recording speech recognition + smooth non-speech ducking)
  - `isExpandedInInspector: Bool`
- **`MixerLevelMeterFrame: Codable, Equatable, Sendable`**:
  - `sourceMeters: [UUID: ChannelMeterReading]` (`.mono(peak: Float, rms: Float)` or `.stereo(leftPeak: Float, leftRMS: Float, rightPeak: Float, rightRMS: Float)`)
  - `masterLeftPeak: Float`, `masterLeftRMS: Float`, `masterRightPeak: Float`, `masterRightRMS: Float`
- **`MixerState: Codable, Equatable, Sendable`**:
  - `sources: [MixerSourceChannel]`
  - `masterVolume: Double`
  - `masterSampleRate: MasterSampleRate`
  - `masterAudioFormat: MasterAudioFormat`
  - `monitoringEnabled: Bool`
  - `monitoringOutputDeviceID: String?`
  - `availableInputDevices: [AudioDeviceDescriptor]`
  - `availableOutputDevices: [AudioOutputDeviceDescriptor]`
- **`MetronomeSound: String, CaseIterable, Codable, Sendable`** (9 sounds per Section 7):
  1. `.wood` (Деревянный / Wood)
  2. `.digital` (Цифровой / Digital)
  3. `.soft` (Мягкий / Soft)
  4. `.sharp` (Резкий / Sharp)
  5. `.thin` (Тонкий / Thin)
  6. `.wide` (Широкий клик / Wide Click)
  7. `.kick` (Бочка / Kick)
  8. `.snare` (Малый барабан / Snare)
  9. `.hiHat` (Хай-хэт / Hi-Hat)
- **`MetronomeConfiguration: Codable, Equatable, Sendable`**:
  - `isRunning: Bool`
  - `activeBPM: Int` (`1 ... 999`, applied only on Enter when typed manually)
  - `beatsPerBar: Int` (`1 ... 8`)
  - `accentedBeats: [Bool]` (count == `beatsPerBar`; any combination allowed; `resetAllAccents()` sets all to `false`)
  - `sound: MetronomeSound`
  - `volume: Double` (`0.0 ... 1.0`)
  - `recordInMasterMix: Bool`
- **`MetronomeActiveInterval: Codable, Equatable, Sendable`**:
  - `startTakeTimeSeconds: Double`
  - `endTakeTimeSeconds: Double?`
  - `bpm: Int`, `beatsPerBar: Int`, `accentedBeats: [Bool]`, `sound: MetronomeSound`, `volume: Double`
- **`StudioSetup: Identifiable, Codable, Equatable, Sendable`**:
  - `id: UUID`, `name: String`, `updatedAt: Date`
  - `selectedSourceID: String?`
  - `captureParameters: CaptureParameters`
  - `cropRect: NormalizedCropRect`
  - `previewPreset: PreviewPreset`
  - `mixerState: MixerState`
  - `saveOptions: RecordingSaveOptions`
  - `referenceGhostImagePath: String?`
  - `ghostOverlayEnabled: Bool`
  - `ghostOverlayOpacity: Double` (`0.15 ... 0.85`, default `0.4`)
- **`NLEProjectModel: Codable, Equatable, Sendable`**:
  - `sourceVideoPath: String`
  - `keptSegments: [TimeRangeSegment]` (initially `[0 ..< totalDuration]`; supports Trim Start, Trim End, Cut Middle `[inPoint, outPoint]` with ripple splice, Undo stack `[ [TimeRangeSegment] ]`, and Revert to Original)
  - `inPointSeconds: Double?`, `outPointSeconds: Double?`
  - `audioTracks: [NLEAudioTrackModel]` (embedded video audio + any saved 48kHz/24-bit source stems)
    - Each `NLEAudioTrackModel` has `id`, `title`, `filePath`, `volume: Float`, `pan: Float`, `isMuted: Bool`, `effectChain: [AudioUnitEffectInstanceDescriptor]` (`componentType`, `componentSubType`, `componentManufacturer`, `name`, `presetData: Data?`, `parameterValues: [UInt64: Float]`)

### 2.7 Bonjour Discovery, Pairing, Encrypted Control & Resumable File Transfer
- **Bonjour Service**: `_iphonestudio._tcp.`
  - `NWParameters.tcp` configured with `includePeerToPeer = true` and **no** interface type prohibition so OS routes over **wired USB/Thunderbolt Ethernet bridge** (`enX` / `bridge`) OR **Wi-Fi** (`en0`). When multiple endpoints exist for a device, wired/lowest-latency IPv4/IPv6 endpoint is preferred.
  - TXT record keys: `deviceID`, `displayName`, `protocolVersion=1`, `pairedMacHint`.
  - Changing display name on iPhone immediately restarts/updates `NWListener.Service` TXT + service name.
- **Pairing & Trust Store (`PairingTrustStore`)**:
  - First-time pairing: iPhone generates a random 6-digit numeric PIN (`000000...999999`) displayed on iPhone confirmation sheet; Mac user enters PIN; peers execute SPAKE2+/HKDF-SHA256 over ephemeral X25519 key agreement (`CryptoKit.Curve25519.KeyAgreement` + PIN HMAC verification) to derive a persistent 256-bit `sharedPairingSecret` saved in Keychain (with file-backed encrypted fallback for CLI tests).
  - Trusted pair auto-reconnects via challenge-response HMAC using `sharedPairingSecret` + fresh ephemeral X25519 session key.
  - Supports **Manual Reconnect**, **Unpair / Reset Pairing** (clears trust on device and notifies peer), and **Disconnect from Mac** initiated directly on iPhone.
- **Encrypted Control & File Channel (`EncryptedPeerSession`) — Wi-Fi Hardened**:
  - Wire framing: `[4-byte big-endian payload length][1-byte frameKind][12-byte nonce][AES-256-GCM ciphertext + 16-byte tag]`.
  - **Dead-Peer Heartbeat & Auto-Reconnect**: Bidirectional keepalive probes every `1.0 s` with `3.0 s` dead-peer timeout so Wi-Fi roaming, AP handoff, or temporary signal blackouts are detected immediately and trigger automatic trusted-pair session recovery without losing recording state.
  - `frameKind`:
    - `0x01`: JSON `ControlEnvelope` (state sync, camera commands, mixer commands, recording start/pause/resume/stop/cancel, clock sync ping/pong, JPEG fallback frame, PLI/IDR request, LANVid/Wi-Fi transport port negotiation, incomplete take query).
    - `0x02`: **Pipelined Windowed `FileChunkFrame`** (`transferID: UUID`, `chunkIndex: UInt32`, `offset: Int64`, `chunkCRC32: UInt32`, `chunkBytes: Data`) — uses sliding-window pipelining (`4–8` in-flight `256 KB` chunks) to saturate high-BDP 802.11ax/ac Wi-Fi links without stop-and-wait stalls, per-chunk CRC/GCM integrity, and **exact byte-offset resume (`ResumeTransferRequest(transferID, fromOffset)`)** backed by the `IncompleteTakesJournal` when Wi-Fi drops mid-transfer!
    - `0x03`: `FileTransferCompleteFrame` (`transferID: UUID`, `totalBytes: Int64`, `sha256Hex: String`). Receiver computes streaming `CryptoKit.SHA256` over the full reassembled file and rejects/retries on any digest mismatch!
    - `0x04`: **Wi-Fi Resilient Live iPhone Microphone & Reverse Gallery Audio Stream**: sequence-numbered `10 ms` (`480`-sample @ `48 kHz`) PCM/AAC/Opus packets over Wi-Fi with monotonic capture timestamps, adaptive Wi-Fi jitter buffer (`20–60 ms`), packet-loss concealment (PLC crossfade/extrapolation on dropped Wi-Fi bursts) synchronized via `ClockSyncEngine`, plus local lossless `48 kHz / 24-bit` backup stem on iPhone and verified file-channel delivery for Mac Mixer → iPhone Gallery final audio assembly!
- **Wi-Fi Resilient Clock Synchronization (`ClockSyncEngine`)**:
  - Cristian's algorithm exchanging `(t1_macSend, t2_iosRecv, t3_iosSend, t4_macRecv)` monotonic Mach continuous timestamps bursts (`8` probes per burst at startup, then every `1.5 s`).
  - **Minimum-RTT Sliding-Window Outlier Filter**: Retains only samples in the bottom 15th percentile of RTT within a sliding window so asymmetric `±30–50 ms` CSMA/CA Wi-Fi queueing spikes are completely rejected, achieving `< 1 ms` offset accuracy over real Wi-Fi!
  - Runs weighted ordinary least-squares linear regression over filtered `(time, offset)` anchors to compute **clock skew / drift rate in ppm (`driftPPM: Double`)** used by `StudioMedia` to resample audio and keep long recordings sample-locked.

---

## 3. Module 2: `StudioLANVid` — Native `LanVidCore` (`LVSP v1`) Zero-Copy Engine & Wi-Fi Chaos Suite

### 3.1 Runtime, Discovery & Codec Introspection (`LANVidRuntime` & `LANVidDiscovery`)
- **`LANVidRuntime`**: Initializes `LanVidCore` (`lv_init()`), validates ABI compatibility (`lv_check_abi_compatibility`), and exposes NEON/AVX2 CPU SIMD info (`lv_get_cpu_simd_info`) and hardware/software codec descriptors (`lv_get_supported_codecs`: `LV_CODEC_LANVID_DCT`, `LV_CODEC_H264`, `LV_CODEC_H265`).
- **`LANVidDiscovery`**: Performs non-blocking and synchronous UDP `5099` (or custom port) LAN scans via `lv_discovery_scan_peers`, returning typed `[DiscoveredLANVidReceiverInfo]` with peer IP, port, RTT, friendly name, OS, and SIMD backend.

### 3.2 Zero-Copy Paired & Public `LVSP v1` Engines (`LANVidSenderEngine` & `LANVidReceiverEngine`)
- **`LANVidSenderEngine`**:
  - Wraps `LvSenderHandle` (`lv_sender_create`, `lv_sdk_sender_start`, `lv_sender_stop`, `lv_sender_destroy`) supporting `.dct`, `.h264`, and `.h265` codecs, XOR parity FEC (`lv_sender_set_fec_group`), live bitrate adaptation (`lv_sender_set_bitrate`), and instant PLI/IDR keyframes (`lv_sender_force_keyframe`).
  - Zero-copy `pushPixelBufferSync` via `lv_sender_push_cvpixelbuffer_planes` for bi-planar NV12 (`420v`/`420f`) and packed `32BGRA` `CVPixelBuffer`s, plus MasterClock audio chunk submission (`lv_sender_push_audio_chunk`).
  - Non-blocking `submitPixelBuffer` with FPS decimation (`<= min(captureFPS, min(preset.maxFPS, 60))`) and a **1-slot latest-frame coalescing mailbox** on a dedicated `.userInteractive` queue (incrementing `droppedStaleFrames` when an unencoded frame is superseded so the camera capture callback never blocks).
- **`LANVidReceiverEngine`**:
  - Wraps `LvReceiverHandle` (`lv_receiver_create`, `lv_sdk_receiver_start`, `lv_receiver_get_local_port`, `lv_receiver_set_adaptive_jitter`, `lv_receiver_get_effective_latency_ms`) with optional LAN discovery responder (`enable_discovery`).
  - Zero-copy C video callback into a pooled Metal + IOSurface `32BGRA` `CVPixelBufferPool` tagged with ITU-R BT.709 color attachments, plus `F32`/`PCM16` audio callback conversion.
  - **`JPEGFallbackCoordinator`** (Section 3.7): Accepts warmup JPEG frames before the first LANVid frame arrives and during prolonged (`> 1.5 s`) LANVid signal blackouts, strictly rejecting JPEGs while live LANVid frames flow.
  - **`LANVidAdaptiveController`** (Section 3.5): Steps `effectivePreset` down/up across `2160p 4K` ↔ `1440p 2K` ↔ `1080p Detailed` ↔ `720p Smooth` ↔ `480p Light` based on `packetLossPct` and `latencyP99Ms`.

### 3.3 Public LANVid Broadcaster & Bidirectional Wi-Fi Chaos Proxy
- **`LANVidPublicBroadcaster`** (Section 3.6): Streams standalone or simultaneous public `LVSP v1` video from iPhone either to an explicit `targetHost:targetPort` or automatically to all LAN receivers discovered via `lv_discovery_scan_peers`.
- **`LANVidUDPChaosProxy`**: Bidirectional localhost BSD UDP socket proxy forwarding `sender -> proxy -> receiver` and return `receiver -> proxy -> sender` (`kPing`/`kPong`, `kFeedback`/PLI) with configurable Gilbert-Elliott Markov burst loss %, random loss %, jitter ms, and packet reordering %.

---

## 4. Module 3: `StudioMedia`

`StudioMedia` implements all real hardware capture, VideoToolbox compression/decompression, SDR Rec.709 color management, crop/zoom video composition, Photos integration, multi-device CoreAudio/AVAudioEngine mixing, "Keep Speech" processing, clock-drift resampling, and the 9-sound Studio Metronome.

### 4.1 Camera Engine & SDR Rec.709 Pipeline (`CameraCaptureManager`)
- **Device & Lens Discovery**:
  - On iOS: discovers `builtInUltraWideCamera` (`0.5×`), `builtInWideAngleCamera` (`1×`), `builtInTelephotoCamera` (`2×`/`3×`/`5×`), front `builtInWideAngleCamera` (`Front`), building `CameraCapabilityMatrix` across `480p`, `720p`, `1080p`, `1440p` (native or scaled from 4K format), and `4K`, at `30`, `60`, and `120` fps.
  - On macOS: discovers built-in FaceTime HD Camera and external USB/Continuity cameras, enumerating exact supported resolutions and FPS ranges per `AVCaptureDevice.Format`.
- **Dedicated SDR Rec.709 Color Pipeline**:
  - Forces `device.activeColorSpace = .sRGB`, disables `automaticallyAdjustsVideoHDREnabled` / sets `isVideoHDREnabled = false` on iOS, configures `AVCaptureVideoDataOutput` pixel format `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (`420v`) with explicit Rec.709 color attachments (`kCVImageBufferColorPrimaries_ITU_R_709_2`, `kCVImageBufferTransferFunction_ITU_R_709_2`, `kCVImageBufferYCbCrMatrix_ITU_R_709_2`), and writes matching `AVVideoColorPropertiesKey` into `AVAssetWriter` and `VTCompressionSession` so preview and recorded MOV have identical predictable SDR luminance.
- **Dual Independent Output Pipelines**:
  1. **Local High-Quality Recording Writer (`LocalTakeVideoRecorder`)**:
     - Records full-resolution original video (`H.264`, `H.264 Compatible`, or `HEVC` at `targetBitrateMbps * 1_000_000` bps) at `30/60/120` fps locally on iPhone (or Mac for local camera), supporting seamless **Pause / Resume** via accumulated `CMTime` pause-offset adjustment!
  2. **Independent LANVid Preview Pipeline (`LANVidSenderEngine` + `LANVidPublicBroadcaster`)**:
     - Scales `CVPixelBuffer` via hardware `VTPixelTransferSession` to `effectivePreset` resolution, throttles FPS to `min(captureFPS, effectivePreset.maxFPS, 60)` (always `<= 60 fps`), and feeds zero-copy planes directly into `StudioLANVid` (`LanVidCore`).
     - If Public LANVid Broadcast is simultaneously active, fans frames out to `LANVidPublicBroadcaster` at its independent preset and codec.

### 4.2 Animated Crop/Zoom Renderer & Post-Take Assembly (`TakeAssembler`)
- Records initial `NormalizedCropRect` plus every user crop/pan/zoom change during active recording as `[CropKeyframe]` with pause-compensated presentation timestamps.
- When finalizing a take on Mac:
  - If `cropKeyframes` contains any cropped state (`isCropped == true`), renders cropped MOV at target resolution/codec/bitrate by interpolating `CropKeyframe` smoothly at each frame's `PTS` using Metal-backed `CIContext` (`CICrop` + Lanczos/Bicubic scale).
  - If `keepFullFrameWhenCropped == true`, preserves and exports the uncropped full-frame MOV alongside `<TakeName>_FullFrame.mov`!
- When saving to **iPhone Photos** with **Mac Mixer connected**:
  - Mac renders the final Stereo Out audio file (including Keep Speech processing, delays, drift compensation, and optional Metronome mix), transfers it over `EncryptedPeerSession` to iPhone, and iPhone's `TakeAssembler` muxes the original local iPhone video track + Mac stereo audio into a final MOV and saves it into `PHPhotoLibrary`!
- Measures **actual video track average bitrate** (`measuredVideoAverageBitrateMbps`) by opening the finalized MOV with `AVURLAsset`, summing video track `totalSampleDataLength` bits divided by `duration.seconds / 1_000_000`.

### 4.3 Multi-Device Audio Mixer (`StudioAudioMixerEngine`)
- **Simultaneous Inputs**:
  - **iPhone Microphone**: captured on iPhone at `48 kHz` mono/stereo PCM, timestamped and streamed live to Mac (plus local backup stem on iPhone for lossless post-take drift-compensated alignment if network jitter occurs).
  - **Mac Connected Audio Devices**: enumerated via CoreAudio HAL (`AudioObjectGetPropertyData` for `kAudioHardwarePropertyDevices`, `kAudioDevicePropertyStreamConfiguration`, `kAudioObjectPropertyElementName` for **exact system channel names**).
  - Exposes **separate Mono list** (`Ch 1`, `Ch 2`, ..., `Ch N`) and **Overlapping Stereo Pair list** (`1–2`, `2–3`, `3–4`, ..., `(N-1)–N`).
- **Per-Source DSP Strip**:
  - **Delay Compensation (`−150 ms ... +150 ms`, 1 ms step)**:
    - Live monitoring & realtime mix maintain a `150 ms` baseline reference offset so every source $i$ applies an exact sample delay of $(150 + \text{delayMs}_i) \times \frac{f_s}{1000}$ samples in a lock-free circular delay line (`AudioDelayRingBuffer`), making negative delays (`-150..-1 ms`) genuinely advance relative to `0 ms` sources! In stem/post-mix rendering, exact sample offsets align against video PTS `0`.
  - **Gain, Mono Pan (equal-power $\cos/\sin$ law) & Stereo Balance**, with one-tap `resetPanToCenter()`.
  - **Mute (Red) & Solo (Yellow)** logic: if *any* channel has `isSoloed == true`, only soloed (and non-muted) channels feed Master Stereo Out; muted channels are silenced.
  - **Metering**: computes Peak and RMS every `33 ms` (~30 Hz) — **1 meter** for Mono sources, **separate L & R meters** for Stereo sources, plus **L & R meters** for Master Stereo Out.
- **Master Stereo Out & Stem Recording**:
  - Sample rate: `44.1 kHz` or `48 kHz`.
  - Output encoding in final MOV: `MPEG-4 AAC 160 kbps`, `Linear PCM 16-bit`, or `Linear PCM 24-bit`.
  - **Separate Source Stems**: when `saveSeparateSourceStems48k24bit` is enabled, writes each active source channel (pre-fader/post-sync) AND the Metronome (if active during take) to dedicated **48 kHz / 24-bit PCM `.wav`** files in `<TakeFolder>/<TakeName>_Stems/`.
- **Clock Drift Compensation (`AudioDriftResampler`)**:
  - Uses `ClockSyncEngine.driftPPM` (and exact start/stop timestamp ratio between iPhone video duration and Mac audio duration) to apply high-precision cubic/Sinc fractional resampling so iPhone mic / Mac audio stays frame-accurate over multi-hour takes.
- **Mac Monitoring Routing**:
  - Selects specific CoreAudio output `AudioDeviceID` on the monitoring `AVAudioEngine.outputNode.auAudioUnit.setDeviceID(...)` when monitoring is toggled ON.

### 4.4 Post-Recording "Keep Speech" («Оставить речь») Processor (`KeepSpeechProcessor`)
- Runs automatically after recording stops on every source channel with `keepSpeechEnabled == true`:
  1. Analyzes recorded source audio using `SFSpeechRecognizer` (on-device word/segment timestamps when available for current locale) fused with a high-resolution **Voice Activity Detector (VAD)** (short-time log-energy + 85 Hz–3.4 kHz vocal formant band ratio + zero-crossing rate in 20 ms frames) so speech intervals are reliably detected offline in any language or environment.
  2. Merges speech intervals with `120 ms` pre-roll attack pad and `280 ms` post-speech hold pad.
  3. Generates a smooth raised-cosine gain envelope (`attack = 45 ms`, `release = 180 ms`, non-speech attenuation `-24 dB` soft ducking — never harsh gate clicks!) and renders the processed source buffer before final Master Stereo Out mixdown.

### 4.5 9-Sound Sample-Accurate Studio Metronome (`StudioMetronomeEngine`)
- Sample-accurate audio generator running at `48 kHz`:
  - Tempo `1 ... 999 BPM`, `1 ... 8` beats per bar, arbitrary per-beat accent bitmask `[Bool]`.
  - **9 Distinct Synthesized Studio Sounds** (`MetronomeSoundSynthesizer`):
    1. `wood`: pitched resonant bandpass impulse (`880 Hz` unaccented / `1320 Hz` accented, wooden body decay `35 ms`)
    2. `digital`: crisp sine-triangle crystal ping (`1000 Hz` / `1500 Hz`, `28 ms`)
    3. `soft`: warm low-passed rounded pulse (`620 Hz` / `880 Hz`, soft `8 ms` attack, `45 ms` decay)
    4. `sharp`: transient high-definition studio click (`2200 Hz` / `3100 Hz` + impulse transient, `18 ms`)
    5. `thin`: narrow high-Q needle tick (`2800 Hz` / `3800 Hz`, `12 ms`)
    6. `wide`: dual-detuned stereo-compatible broadband studio click (`950+1420 Hz` / `1350+2050 Hz`, `32 ms`)
    7. `kick`: punchy studio bass drum (`130 Hz -> 48 Hz` pitch sweep + beater click, `110 ms`)
    8. `snare`: drum body (`185 Hz`) + bandpass snare wire noise burst (`1.2–5 kHz`, `95 ms`)
    9. `hiHat`: 6-oscillator metallic square-wave ratio matrix high-passed at `6.5 kHz` (`45 ms` closed / `85 ms` accented)
- **Live Interval Tracking**: toggling the metronome ON/OFF (or changing BPM/sound/accents) mid-take records exact `[MetronomeActiveInterval]` timestamps, renders live click to monitoring (and Master Mix if `recordInMasterMix == true`), and writes a sample-exact `48 kHz / 24-bit` `<TakeName>_Metronome.wav` stem when `saveSeparateSourceStems48k24bit == true`.

---

## 5. Module 4: `StudioMacUI` & `Apps/iPhoneStudioMac`

Implements **Sections 8 & 9** completely in native macOS SwiftUI + AppKit bridges (`NSOpenPanel`, `NSWorkspace`, fullscreen controller, `AUViewController` host).

### 5.1 Main Window Layout (Section 9)
- **Top Toolbar**:
  1. **Language Picker** (`EN` / `UK` / `RU`)
  2. **Setups Menu**: select/create/update/delete named `StudioSetup`; active setup includes **Ghost Frame («Призрак кадра») submenu** (`Capture Reference Frame`, `Show Ghost Frame` toggle, `Opacity` slider, `Clear Reference Frame`).
  3. **Takes Popover/Sheet**: list of Recent Takes (`Open`, `Open in Editor`, `Move to Trash` with confirmation) + Incomplete Takes Journal (`Retry`, `Defer`, `Delete` with confirmation) + `Import Video from iPhone / Photos` for editing.
  4. **Metronome Popover**: ON/OFF toggle, manual BPM text field (**applies only on `Enter`**) + distinct **Active Tempo** readout (`Active: 120 BPM`), `1–8` beats selector, interactive `1..N` accent buttons + `Reset Accents`, 9-sound picker, volume slider, `Record in Mix` checkbox.
  5. **Video Source / Device Picker**: paired/discovered Bonjour iPhones (with 6-digit PIN pairing sheet, manual reconnect, unpair), FaceTime HD Camera, external Mac cameras.
  6. **Inspector Toggle Button** (shows/hides right Inspector).
- **Left Pane: Live Video Monitor**:
  - Renders live `CVPixelBuffer` / `CGImage` (LANVid, JPEG fallback, or local camera) + optional semi-transparent **Ghost Frame** overlay.
  - Telemetry HUD pill: actual preview resolution, actual FPS, transport badge (`LANVid Private` / `JPEG Fallback` / `Local`), and bitrate (measured `X.XX Mbps` or `Unavailable`).
  - **Interactive Crop & Composition**:
    - Aspect-locked mouse drag marquee selection.
    - Double-click at point for instant zoom-in; Reset button & `Escape` shortcut.
    - **Minimap** (visible **ONLY when `cropRect.isCropped == true`**): full-frame thumbnail + draggable semi-transparent crop rectangle, `+` / `−` zoom buttons, draggable minimap with visual corner snap-zone highlight snapping to any of the 4 corners, and edge/corner drag resize handle.
  - Dedicated **Full Screen** button.
- **Right Pane: Collapsible Inspector**:
  - Segmented switcher at top: **`Camera`** | **`Mixer`**.
  - **`Camera` Tab** — 4 distinct grouped panels:
    1. **Capture (Съёмка)**: Physical Lens menu (human-readable names), Orientation (`Landscape` / `Portrait`), Resolution, FPS, Codec (`H.264`, `H.264 Compatible`, `HEVC`), numeric Target Bitrate (Mbps) menu filtered to valid camera combinations.
    2. **Preview (Предпросмотр)**: 5 presets (`480p Light` .. `2160p 4K`), adaptive downgrade status, live preview stats.
    3. **Zoom (Зум)**: Hardware optical/digital camera zoom slider within lens limits, crop status & Reset Crop button.
    4. **Save (Сохранение)**: Destination (`Mac Folder` / `iPhone Photos`), custom filename field, `Compact H.264 + AAC 160 kbps` toggle, `Save Separate Source Tracks (48 kHz / 24-bit)`, `Keep Full Frame Video` (when saving on Mac).
  - **`Mixer` Tab**:
    - Header with `+` Add Source button + Monitoring toggle & Mac Output Device picker.
    - Scrollable stack of **Audio Source Cards**:
      - Device selector, Mono vs Overlapping Stereo (`1–2`, `2–3`, `3–4`...) input selector with system channel names, `×` remove button.
      - Live level meter (**1 bar for Mono**, **L & R bars for Stereo**).
      - Volume slider, **Red `M` (Mute)** button, **Yellow `S` (Solo)** button, **"Keep Speech" («Оставить речь»)** toggle.
      - Disclosure section inside card: **Pan / Balance** slider + **Center** reset button, and **Delay (−150 ms ... +150 ms, 1 ms step)** stepper/slider.
    - **Pinned Bottom Master `Stereo Out` Section**: L/R master meter, Master volume, Sample Rate (`44.1` / `48 kHz`), Output Format (`AAC`, `PCM 16-bit`, `PCM 24-bit`).
- **Above Bottom Recording Bar**:
  - **Latest Take Card** (shown when a take completes): filename, status, format parameters, **measured average video bitrate (Mbps)**, `Open`, `Reveal in Finder`, `Edit`, and `Close`.
  - **Status / Error Banner** (when active): clear message, `Retry` button (when recoverable), `Dismiss` button.
- **Bottom Recording Bar**:
  - `REC` (`⌘R`), `Pause`/`Resume`, `Stop` (`⌘.`), `Cancel` (with confirmation alert), live `00:00:00.0` timer, format summary string, explicit **`Save Folder`** label + folder name button (`NSOpenPanel`).

### 5.2 Built-in Mac NLE Editor (`StudioNLEEditorView` & `NLEEngine`, Section 8)
- Opens from Latest Take Card, Recent Takes List, or Imported iPhone / Photos video.
- **Timeline & Transport**:
  - Video preview monitor, Play/Pause, scrubbing playhead, timecode readout.
  - Video track + separate waveform/lane rows for every saved `48 kHz / 24-bit` source stem (or embedded audio).
  - **In (`I`) and Out (`O`) points**, **Trim Start**, **Trim End**, **Cut Middle (Ripple Splice)**, **Undo Cut** (`undoCut()`), and **Revert to Original**.
- **Per-Track Audio Mixing & Audio Units (`AUv2`/`AUv3`) Chain**:
  - Per-track Volume, Pan, and Mute controls.
  - Per-track **Audio Units Effect Chain**:
    - `+ Add Effect` lists all system-installed `kAudioUnitType_Effect` / `kAudioUnitType_MusicEffect` components via `AVAudioUnitComponentManager`.
    - Live playback graph routes each audio track `AVAudioPlayerNode -> [AVAudioUnitEffect chain] -> TrackMixer -> mainMixerNode` synchronized with `AVPlayer` video composition!
    - Clicking an effect opens its native `AUAudioUnit.requestViewController` UI (with automatic `AUParameterTree` parameter sliders sheet when an AU provides no custom Cocoa/SwiftUI view, guaranteeing 100% parameter editability!), plus `Remove Effect` button.
- **MOV Export (`NLEExporter`)**:
  - Renders spliced `AVMutableComposition` video track + offline-rendered (`AVAudioEngine.enableManualRenderingMode(.offline, ...)` running every track's exact `AVAudioUnitEffect` chain, volume, pan, and mute!) stereo audio into a finished `.mov` file.

---

## 6. Module 5: `StudioIOSUI` & `Apps/iPhoneStudioCamera`

Implements **Section 10** completely for iOS 18.0+ with native Liquid Glass on iOS 26.0+.

### 6.1 Fullscreen Camera & Adaptive Liquid Glass Bottom Panel
- **Fullscreen Preview**: `AVCaptureVideoPreviewLayer` (configured in SDR color space matching recording) fills edge-to-edge screen (`ignoresSafeArea()`).
- **Liquid Glass Bottom Panel (`LiquidGlassBottomPanel`)**:
  - Styling wrapper:
    ```swift
    if #available(iOS 26.0, *) {
        content.glassEffect(.regular, in: .rect(cornerRadius: 28))
    } else {
        content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
    ```
  - **Constant Width / Dynamic Height Rule**: Horizontal width is locked to `geometry.size.width - 24` regardless of whether Mac is disconnected, pairing, or connected; vertical height animates smoothly to fit active rows (`connection status`, `capture summary`, `LANVid broadcast pill`, `record/pause/stop/cancel controls`).
  - **Bottom Panel Controls**:
    1. **Connection Status Pill**: Disconnected / Pairing / Connected to `<MacName>` (tap to manage pairing or disconnect).
    2. **Quick Capture Bar**: Physical Lens selector (`0.5×`, `1×`, `2×`/`3×`, `Front`), Resolution, FPS, Codec, Orientation indicator.
    3. **Public LANVid Broadcast Indicator**: live badge (`LANVID PUBLIC · 1080p` / `OFF`) showing broadcast status & receiver count.
    4. **Recording Transport**: `REC`, `Pause`/`Resume`, `Stop`, `Cancel` (with confirmation alert), live recording timer.
    5. **Settings Button (`gearshape.fill`)**: opens full Settings navigation sheet.
    6. **Language Globe Button (`globe`)**: instant menu selecting `English` (default), `Українська`, or `Русский` (saved locally on iPhone).

### 6.2 Dedicated iPhone Settings & Remote Mixer Screen (`IOSSettingsSheet`)
Organized into clear tabs/sections:
1. **Device & Mac Connection**:
   - Editable **iPhone Display Name** (persisted & immediately re-advertised on Bonjour).
   - **First-Time Pairing PIN Confirmation** view, trusted Mac status, **Disconnect from Mac** button, and **Reset Pairing (Unpair)** button.
2. **Camera Parameters**:
   - Full lens, resolution, FPS, codec (`H.264`, `H.264 Compatible`, `HEVC`), numeric bitrate (Mbps), camera zoom slider, SDR lock indicator.
3. **Public LANVid Broadcast**:
   - Independent ON/OFF toggle for third-party LANVid receivers.
   - Public LANVid Quality Preset selector (`480p Light` .. `2160p 4K`), LANVid receiver target (`IP:Port`) or UDP `5099` LAN receiver scanner, and copyable `lanvid://<ip>:<port>` URLs.
4. **Save Location & Media Transfer**:
   - Destination selector (`Mac Folder` vs `iPhone Photos`, plus standalone Photos mode when offline).
   - **Send Video from Photos to Mac for Editing**: `PhotosPicker` allowing user to pick any video from «Фото» and transfer it over the encrypted channel directly into Mac's Takes / NLE Editor, plus Incomplete Takes retry/delete controls.
5. **Remote Mac Mixer**:
   - Live bidirectional control of the connected Mac Mixer: add (`+`) / remove (`×`) sources, select device & Mono / Overlapping Stereo input (`1–2`, `2–3`, ...), adjust Volume, Pan/Balance (+ Center reset), Mute (Red), Solo (Yellow), toggle **"Keep Speech" («Оставить речь»)**, and set Master `Stereo Out` Sample Rate (`44.1`/`48 kHz`) and Bit Depth / Format (`AAC`, `PCM 16-bit`, `PCM 24-bit`), with live streamed meter bars.

---

## 7. Quality, Wi-Fi Chaos & Harsh Realistic Verification Mandates (Zero Stubs Policy)

1. **Zero Stubs / Zero Fakes**: Every button, menu item, codec option, Wi-Fi/LANVid engine wrapper, FEC/PLI controller, AES-GCM cipher, SHA-256 verifier, CoreAudio device query, Keep Speech processor, 9-sound metronome voice, NLE splice/undo, and AUv2/AUv3 host MUST be genuinely implemented. `TODO`, `fatalError("Not implemented")`, hardcoded fake bitrates, or no-op toggles are automatic QA failures (`ACTION_REQUIRED`).
2. **Harsh, Realistic Stress & Wi-Fi Chaos Tests at Every Stage (No Toy Happy-Path-Only Tests)**:
   - **Stage 2 (`StudioCore` + `StudioLANVid`)**:
     - Live `LANVidSenderEngine -> LANVidUDPChaosProxy -> LANVidReceiverEngine` streaming across `.dct`, `.h264`, and `.h265` under Gilbert-Elliott burst packet loss, jitter, and reordering proving XOR FEC recovery, PLI recovery, and adaptive preset step-down/step-up.
     - Mid-transfer TCP/Wi-Fi socket kills during multi-megabyte file transfer proving automatic reconnect + exact byte-offset resume from `IncompleteTakesJournal` + SHA-256 verification, plus bit-flip/corrupt-byte injection proving deterministic rejection and retry.
     - Clock sync accuracy test under `±30 ms` asymmetric Wi-Fi jitter proving `< 1 ms` offset accuracy and accurate ppm drift estimation.
     - Live UDP `5099` LAN auto-discovery (`lv_discovery_scan_peers`) and `LANVidPublicBroadcaster` third-party receiver verification.
   - **Stage 3 (`StudioMedia`)**:
     - Real hardware `VTCompressionSession` / `LanVidCore` encode → impaired Wi-Fi link (`LANVidUDPChaosProxy`) → `LANVidReceiverEngine` decode verifying zero decoder crashes/corruption, automatic resolution downgrade, and instant PLI/IDR recovery.
     - Multi-minute simulated clock drift (`+50 ppm` / `-75 ppm`) audio resampler verification proving sample-accurate AV sync.
     - Multi-channel mixer DSP accuracy tests (overlapping stereo pairs `1–2`, `2–3`, `3–4`, `±150 ms` 1-ms step sample-exact delay buffers, Mute/Solo matrix, Keep Speech non-speech ducking attenuation in dB, 9 distinct metronome voices & mid-take interval stems, animated crop keyframe MOV export + measured video bitrate).
   - **Stages 4 & 5 (`StudioMacUI` + `StudioIOSUI` + Full Suite)**:
     - End-to-end NLE ripple-cut/trim/undo + real installed `AUv2`/`AUv3` Audio Unit effect chain offline MOV export verification.
     - Bidirectional Mac ↔ iPhone state sync, remote mixer control, reverse Mac-mixer-to-iPhone-Gallery audio assembly, and full `xcodebuild` builds for `macosx`, `iphonesimulator`, and physical iPhone `00008110-000C18E82EEB801E` (`iphoneos`).
3. **Automated Verification Gates**:
   - `swift test` must pass 100% of unit, chaos, and integration tests across `StudioCoreTests`, `StudioLANVidTests`, `StudioMediaTests`, `StudioMacTests`, and `StudioIOSTests`.
   - `xcodebuild` must compile and sign both `iPhone Studio` (`macosx`) and `iPhone Studio Camera` (`iphoneos` + `iphonesimulator`) cleanly.

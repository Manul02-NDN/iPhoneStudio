import Foundation
import Network
import CryptoKit

// MARK: - Control Envelope & Wire Payloads (Frame Kind 0x01, 0x02, 0x03, 0x04, 0x05)

public enum EncryptedFrameKind: UInt8, Codable, Equatable, Sendable {
    case preAuthHandshake = 0x00
    case controlJSON = 0x01
    case fileChunk = 0x02
    case fileTransferComplete = 0x03
    case liveAudioStream = 0x04
    case lanvidDatagram = 0x05
}

public enum RecordingRemoteCommand: String, Codable, Equatable, Sendable {
    case start
    case pause
    case resume
    case stop
    case requestCancel
    case confirmCancel
    case dismissCancel
}

public struct PeerDeviceStateSnapshot: Codable, Equatable, Sendable {
    /// Note: `StudioLanguage` is intentionally NEVER included here per Section 2.1 & 10.6!
    public var deviceID: String
    public var displayName: String
    public var capabilityMatrix: CameraCapabilityMatrix?
    public var captureParameters: CaptureParameters
    public var previewPreset: PreviewPreset
    public var previewMatchesRecordingQuality: Bool
    public var previewLatencyConfig: PreviewLatencyConfig
    public var publicLANVidConfig: PublicLANVidBroadcastConfig
    public var cropRect: NormalizedCropRect
    public var saveOptions: RecordingSaveOptions
    public var mixerState: MixerState
    public var metronomeConfig: MetronomeConfiguration
    public var lifecycleState: RecordingLifecycleState

    public init(
        deviceID: String,
        displayName: String,
        capabilityMatrix: CameraCapabilityMatrix? = nil,
        captureParameters: CaptureParameters = CaptureParameters(),
        previewPreset: PreviewPreset = .p1080Detailed,
        previewMatchesRecordingQuality: Bool = false,
        previewLatencyConfig: PreviewLatencyConfig = PreviewLatencyConfig(),
        publicLANVidConfig: PublicLANVidBroadcastConfig = PublicLANVidBroadcastConfig(),
        cropRect: NormalizedCropRect = .fullFrame,
        saveOptions: RecordingSaveOptions = RecordingSaveOptions(),
        mixerState: MixerState = MixerState(),
        metronomeConfig: MetronomeConfiguration = MetronomeConfiguration(),
        lifecycleState: RecordingLifecycleState = .idle
    ) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.capabilityMatrix = capabilityMatrix
        self.captureParameters = captureParameters
        self.previewPreset = previewPreset
        self.previewMatchesRecordingQuality = previewMatchesRecordingQuality
        self.previewLatencyConfig = previewLatencyConfig
        self.publicLANVidConfig = publicLANVidConfig
        self.cropRect = cropRect
        self.saveOptions = saveOptions
        self.mixerState = mixerState
        self.metronomeConfig = metronomeConfig
        self.lifecycleState = lifecycleState
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID, displayName, capabilityMatrix, captureParameters, previewPreset
        case previewMatchesRecordingQuality, previewLatencyConfig, publicLANVidConfig
        case cropRect, saveOptions, mixerState, metronomeConfig, lifecycleState
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceID = try c.decode(String.self, forKey: .deviceID)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.capabilityMatrix = try? c.decode(CameraCapabilityMatrix.self, forKey: .capabilityMatrix)
        self.captureParameters = (try? c.decode(CaptureParameters.self, forKey: .captureParameters)) ?? CaptureParameters()
        self.previewPreset = (try? c.decode(PreviewPreset.self, forKey: .previewPreset)) ?? .p1080Detailed
        self.previewMatchesRecordingQuality = (try? c.decode(Bool.self, forKey: .previewMatchesRecordingQuality)) ?? false
        self.previewLatencyConfig = (try? c.decode(PreviewLatencyConfig.self, forKey: .previewLatencyConfig)) ?? PreviewLatencyConfig()
        self.publicLANVidConfig = (try? c.decode(PublicLANVidBroadcastConfig.self, forKey: .publicLANVidConfig)) ?? PublicLANVidBroadcastConfig()
        self.cropRect = (try? c.decode(NormalizedCropRect.self, forKey: .cropRect)) ?? .fullFrame
        self.saveOptions = (try? c.decode(RecordingSaveOptions.self, forKey: .saveOptions)) ?? RecordingSaveOptions()
        self.mixerState = (try? c.decode(MixerState.self, forKey: .mixerState)) ?? MixerState()
        self.metronomeConfig = (try? c.decode(MetronomeConfiguration.self, forKey: .metronomeConfig)) ?? MetronomeConfiguration()
        self.lifecycleState = (try? c.decode(RecordingLifecycleState.self, forKey: .lifecycleState)) ?? .idle
    }
}

public struct JPEGFallbackFramePacket: Codable, Equatable, Sendable {
    public var frameSequence: UInt64
    public var width: Int
    public var height: Int
    public var captureTimestampSeconds: Double
    public var jpegBytes: Data

    public init(
        frameSequence: UInt64,
        width: Int,
        height: Int,
        captureTimestampSeconds: Double,
        jpegBytes: Data
    ) {
        self.frameSequence = frameSequence
        self.width = width
        self.height = height
        self.captureTimestampSeconds = captureTimestampSeconds
        self.jpegBytes = jpegBytes
    }
}

public struct LANVidSessionNegotiation: Codable, Equatable, Sendable {
    public var streamID: String
    public var senderUDPPort: UInt16
    public var receiverUDPPort: UInt16
    public var preset: PreviewPreset
    public var codec: VideoCodecOption
    public var candidateHosts: [String]
    public var adaptiveWiFiJitter: Bool
    public var previewMatchesRecordingQuality: Bool
    public var recordingResolution: CaptureResolution
    public var recordingFPS: Int
    public var recordingBitrateMbps: Int
    public var latencyConfig: PreviewLatencyConfig

    public init(
        streamID: String = "paired.primary",
        senderUDPPort: UInt16 = 0,
        receiverUDPPort: UInt16,
        preset: PreviewPreset,
        codec: VideoCodecOption = .hevc,
        candidateHosts: [String] = [],
        adaptiveWiFiJitter: Bool = true,
        previewMatchesRecordingQuality: Bool = false,
        recordingResolution: CaptureResolution = .r1080p,
        recordingFPS: Int = 60,
        recordingBitrateMbps: Int = 12,
        latencyConfig: PreviewLatencyConfig = PreviewLatencyConfig()
    ) {
        self.streamID = streamID
        self.senderUDPPort = senderUDPPort
        self.receiverUDPPort = receiverUDPPort
        self.preset = preset
        self.codec = codec
        self.candidateHosts = candidateHosts
        self.adaptiveWiFiJitter = adaptiveWiFiJitter
        self.previewMatchesRecordingQuality = previewMatchesRecordingQuality
        self.recordingResolution = recordingResolution
        self.recordingFPS = recordingFPS
        self.recordingBitrateMbps = recordingBitrateMbps
        self.latencyConfig = latencyConfig
    }

    private enum CodingKeys: String, CodingKey {
        case streamID, senderUDPPort, receiverUDPPort, preset, codec, candidateHosts, adaptiveWiFiJitter
        case previewMatchesRecordingQuality, recordingResolution, recordingFPS, recordingBitrateMbps, latencyConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.streamID = (try? c.decode(String.self, forKey: .streamID)) ?? "paired.primary"
        self.senderUDPPort = (try? c.decode(UInt16.self, forKey: .senderUDPPort)) ?? 0
        self.receiverUDPPort = try c.decode(UInt16.self, forKey: .receiverUDPPort)
        self.preset = try c.decode(PreviewPreset.self, forKey: .preset)
        self.codec = (try? c.decode(VideoCodecOption.self, forKey: .codec)) ?? .hevc
        self.candidateHosts = (try? c.decode([String].self, forKey: .candidateHosts)) ?? []
        self.adaptiveWiFiJitter = (try? c.decode(Bool.self, forKey: .adaptiveWiFiJitter)) ?? true
        self.previewMatchesRecordingQuality = (try? c.decode(Bool.self, forKey: .previewMatchesRecordingQuality)) ?? false
        self.recordingResolution = (try? c.decode(CaptureResolution.self, forKey: .recordingResolution)) ?? .r1080p
        self.recordingFPS = (try? c.decode(Int.self, forKey: .recordingFPS)) ?? 60
        self.recordingBitrateMbps = (try? c.decode(Int.self, forKey: .recordingBitrateMbps)) ?? 12
        self.latencyConfig = (try? c.decode(PreviewLatencyConfig.self, forKey: .latencyConfig)) ?? PreviewLatencyConfig()
    }
}

public enum FileTransferPurpose: String, Codable, Equatable, Sendable {
    case originalTakeVideoToMac
    case macMixedStereoAudioToIPhone
    case importedPhotosVideoForMacEditor
    case backupAudioStemToMac
}

public struct FileTransferOffer: Codable, Equatable, Sendable {
    public var transferID: UUID
    public var takeName: String
    public var fileName: String
    public var purpose: FileTransferPurpose
    public var totalBytes: Int64
    public var sha256Hex: String
    public var chunkSizeBytes: Int

    public init(
        transferID: UUID,
        takeName: String,
        fileName: String,
        purpose: FileTransferPurpose = .originalTakeVideoToMac,
        totalBytes: Int64,
        sha256Hex: String,
        chunkSizeBytes: Int = 262_144
    ) {
        self.transferID = transferID
        self.takeName = takeName
        self.fileName = fileName
        self.purpose = purpose
        self.totalBytes = totalBytes
        self.sha256Hex = sha256Hex
        self.chunkSizeBytes = chunkSizeBytes
    }
}

public struct ResumeTransferRequest: Codable, Equatable, Sendable {
    public var transferID: UUID
    public var fromOffset: Int64

    public init(transferID: UUID, fromOffset: Int64) {
        self.transferID = transferID
        self.fromOffset = max(0, fromOffset)
    }
}

public enum ControlEnvelope: Codable, Equatable, Sendable {
    case stateSnapshot(PeerDeviceStateSnapshot)
    case updateCaptureParameters(CaptureParameters)
    case updateCameraZoom(Double)
    case updatePreviewPreset(PreviewPreset)
    case updateEffectivePreviewPreset(PreviewPreset)
    case updatePreviewMatchRecording(Bool)
    case updatePreviewLatencyConfig(PreviewLatencyConfig)
    case updatePublicLANVidConfig(PublicLANVidBroadcastConfig)
    case updateCropRect(NormalizedCropRect)
    case updateSaveOptions(RecordingSaveOptions)
    case updateMixerState(MixerState)
    case mixerMeterFrame(MixerLevelMeterFrame)
    case requestRefreshAudioDevices
    case updateMetronomeConfig(MetronomeConfiguration)
    case recordingCommand(RecordingRemoteCommand)
    case recordingLifecycleChanged(RecordingLifecycleState)
    case clockSyncPing(ClockSyncPing)
    case clockSyncPong(ClockSyncPong)
    case jpegFallbackFrame(JPEGFallbackFramePacket)
    case requestKeyframePLI(streamID: String, failedFrameSeq: UInt32)
    case negotiateLANVidSession(LANVidSessionNegotiation)
    case switchLANVidToRelay(streamID: String)
    case heartbeatPing(sentUptimeSeconds: Double)
    case heartbeatPong(echoedSentUptimeSeconds: Double)
    case fileTransferOffer(FileTransferOffer)
    case fileTransferAccept(transferID: UUID, resumeFromOffset: Int64)
    case fileChunkWindowAck(transferID: UUID, highestContiguousOffset: Int64, ackedChunkIndex: UInt32)
    case fileChunkCorruptReject(transferID: UUID, chunkIndex: UInt32, resumeFromOffset: Int64, reason: String)
    case resumeTransferRequest(ResumeTransferRequest)
    case fileTransferVerified(transferID: UUID, sha256Hex: String)
    case fileTransferIntegrityFailure(transferID: UUID, expectedSHA256: String, actualSHA256: String)
    case userInitiatedDisconnect(reason: String)
    case unpairAndRevokeTrust(initiatorDeviceID: String)
}

// MARK: - Binary File Chunk & Completion Wire Frames (0x02 & 0x03)

public struct FileChunkFrame: Equatable, Sendable {
    public var transferID: UUID
    public var chunkIndex: UInt32
    public var offset: Int64
    public var chunkCRC32: UInt32
    public var chunkBytes: Data

    public init(
        transferID: UUID,
        chunkIndex: UInt32,
        offset: Int64,
        chunkCRC32: UInt32? = nil,
        chunkBytes: Data
    ) {
        self.transferID = transferID
        self.chunkIndex = chunkIndex
        self.offset = offset
        self.chunkCRC32 = chunkCRC32 ?? FileIntegrityHasher.crc32(chunkBytes)
        self.chunkBytes = chunkBytes
    }

    public func encodeBinary() -> Data {
        var data = Data()
        data.reserveCapacity(32 + chunkBytes.count)
        withUnsafeBytes(of: transferID.uuid) { data.append(contentsOf: $0) }
        data.appendUInt32BE(chunkIndex)
        data.appendUInt64BE(UInt64(bitPattern: offset))
        data.appendUInt32BE(chunkCRC32)
        data.append(chunkBytes)
        return data
    }

    public static func decodeBinary(_ raw: Data) throws -> FileChunkFrame {
        guard raw.count >= 32 else {
            throw URLError(.cannotDecodeContentData)
        }
        var uuidTuple: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        _ = withUnsafeMutableBytes(of: &uuidTuple) { dest in
            raw.copyBytes(to: dest, from: 0..<16)
        }
        let id = UUID(uuid: uuidTuple)
        let chunkIdx = raw.readUInt32BE(at: 16)
        let offsetVal = Int64(bitPattern: raw.readUInt64BE(at: 20))
        let crc = raw.readUInt32BE(at: 28)
        let payload = raw.subdata(in: 32..<raw.count)
        return FileChunkFrame(
            transferID: id,
            chunkIndex: chunkIdx,
            offset: offsetVal,
            chunkCRC32: crc,
            chunkBytes: payload
        )
    }
}

public struct FileTransferCompleteFrame: Codable, Equatable, Sendable {
    public var transferID: UUID
    public var totalBytes: Int64
    public var sha256Hex: String

    public init(transferID: UUID, totalBytes: Int64, sha256Hex: String) {
        self.transferID = transferID
        self.totalBytes = totalBytes
        self.sha256Hex = sha256Hex.lowercased()
    }
}

// MARK: - Internal Pre-Auth Handshake Wire Wrapper

private enum HandshakeWirePacket: Codable, Sendable {
    case requestPINPrompt(clientDeviceID: String, clientDisplayName: String)
    case pinPromptAck(serverDeviceID: String)
    case clientHello(PairingClientHello)
    case serverHello(PairingServerHello)
    case clientConfirm(PairingClientConfirm)
    case serverResult(PairingServerResult)
}

// MARK: - EncryptedPeerSession (AES-256-GCM Framed TCP Session)

public enum EncryptedSessionError: Error, LocalizedError, Equatable, Sendable {
    case sessionClosed
    case unauthenticatedFrameRejected
    case aesGCMAuthenticationFailed
    case fileIntegrityMismatch(expected: String, actual: String)
    case deadPeerTimeout
    case fileReadFailure

    public var errorDescription: String? {
        switch self {
        case .sessionClosed:
            return "Encrypted peer session is closed."
        case .unauthenticatedFrameRejected:
            return "Rejected unencrypted frame on authenticated session."
        case .aesGCMAuthenticationFailed:
            return "AES-256-GCM authentication tag verification failed (tampered ciphertext)."
        case .fileIntegrityMismatch(let expected, let actual):
            return "SHA-256 mismatch: expected \(expected), got \(actual)."
        case .deadPeerTimeout:
            return "Peer failed to respond to keepalive heartbeats within timeout."
        case .fileReadFailure:
            return "Unable to read local source file for transfer."
        }
    }
}

public final class EncryptedPeerSession: @unchecked Sendable {
    public enum Role: Sendable {
        case clientInitiator
        case serverResponder
    }

    private let connection: NWConnection
    public let role: Role
    public let sessionKeys: DerivedPeerSessionKeys

    private let ioQueue: DispatchQueue
    private let lock = NSLock()

    private var sendPacketCounter: UInt64 = 0
    private var expectedRecvCounter: UInt64 = 0
    private var isClosedFlag: Bool = false
    private var receiveBuffer = Data()

    private var heartbeatTimer: DispatchSourceTimer?
    private let heartbeatIntervalSeconds: Double
    private let deadPeerTimeoutSeconds: Double
    private var lastInboundActivitySeconds: Double

    // Chaos / fault injection hooks for automated harsh testing
    private var corruptNextOutboundCiphertextByte: Bool = false
    private static let maxInFlightLANVidDatagrams: Int = 1024
    private var inFlightLANVidDatagrams: Int = 0
    private var onLANVidDatagramReceivedValue: (@Sendable (Data) -> Void)?

    public private(set) var gcmAuthenticationFailures: UInt64 = 0
    public private(set) var bytesEncryptedSent: UInt64 = 0
    public private(set) var bytesDecryptedReceived: UInt64 = 0

    public var onControlEnvelope: (@Sendable (ControlEnvelope) -> Void)?
    public var onFileChunkFrame: (@Sendable (FileChunkFrame) -> Void)?
    public var onFileCompleteFrame: (@Sendable (FileTransferCompleteFrame) -> Void)?
    public var onLiveAudioFrame: (@Sendable (LiveAudioPacketFrame) -> Void)?
    public var onLANVidDatagramReceived: (@Sendable (Data) -> Void)? {
        get { lock.withLock { onLANVidDatagramReceivedValue } }
        set { lock.withLock { onLANVidDatagramReceivedValue = newValue } }
    }
    public var onSessionDisconnected: (@Sendable (Error?) -> Void)?

    public init(
        connection: NWConnection,
        role: Role,
        sessionKeys: DerivedPeerSessionKeys,
        ioQueue: DispatchQueue,
        initialBuffer: Data = Data(),
        heartbeatIntervalSeconds: Double = 1.0,
        deadPeerTimeoutSeconds: Double = 3.0
    ) {
        self.connection = connection
        self.role = role
        self.sessionKeys = sessionKeys
        self.ioQueue = ioQueue
        self.receiveBuffer = initialBuffer
        self.heartbeatIntervalSeconds = max(0.1, heartbeatIntervalSeconds)
        self.deadPeerTimeoutSeconds = max(self.heartbeatIntervalSeconds * 2.2, deadPeerTimeoutSeconds)
        self.lastInboundActivitySeconds = ClockSyncEngine.monotonicSeconds()
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosedFlag
    }

    /// Resolved remote IP/host string from `connection.currentPath?.remoteEndpoint` (or `connection.endpoint`),
    /// stripping IPv4-mapped `::ffff:` prefixes and preserving `%interface` scope IDs on link-local IPv6.
    public var remoteHostAddress: String? {
        if let pathEndpoint = connection.currentPath?.remoteEndpoint,
           let extracted = Self.extractHostString(from: pathEndpoint) {
            return extracted
        }
        return Self.extractHostString(from: connection.endpoint)
    }

    internal static func extractHostString(from endpoint: NWEndpoint) -> String? {
        guard case let .hostPort(host, _) = endpoint else {
            return nil
        }
        switch host {
        case .ipv4(let v4):
            let bytes = Array(v4.rawValue)
            guard bytes.count == 4 else { return v4.debugDescription }
            return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"

        case .ipv6(let v6):
            let bytes = Array(v6.rawValue)
            if bytes.count == 16,
               bytes[0..<10].allSatisfy({ $0 == 0 }),
               bytes[10] == 0xFF,
               bytes[11] == 0xFF {
                return "\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"
            }
            var raw = v6.debugDescription
            if raw.hasPrefix("[") && raw.hasSuffix("]") {
                raw = String(raw.dropFirst().dropLast())
            }
            if raw.lowercased().hasPrefix("::ffff:") {
                let tail = String(raw.dropFirst(7))
                if let pct = tail.firstIndex(of: "%") {
                    return String(tail[..<pct])
                }
                return tail
            }
            return raw

        case .name(let hostname, _):
            if hostname.lowercased().hasPrefix("::ffff:") {
                return String(hostname.dropFirst(7))
            }
            return hostname

        @unknown default:
            return nil
        }
    }

    public func start() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.processBufferedFrames()
            self.scheduleNextReceive()
            self.startHeartbeatMonitor()
        }
    }

    /// Chaos test hook: flips a bit inside the next outbound AES-GCM ciphertext so the peer's GCM verifier is tested.
    public func armNextOutboundCiphertextBitFlipForTest() {
        lock.lock()
        corruptNextOutboundCiphertextByte = true
        lock.unlock()
    }

    /// Chaos test hook: immediately aborts the underlying TCP socket mid-flight.
    public func forceKillSocketImmediatelyForTest() {
        close(withError: URLError(.networkConnectionLost))
    }

    public func close(withError error: Error? = nil) {
        lock.lock()
        if isClosedFlag {
            lock.unlock()
            return
        }
        isClosedFlag = true
        inFlightLANVidDatagrams = 0
        let timer = heartbeatTimer
        heartbeatTimer = nil
        let disconnectCallback = onSessionDisconnected
        lock.unlock()

        timer?.cancel()
        connection.forceCancel()
        disconnectCallback?(error)
    }

    // MARK: - Outbound Encrypted Frame Transmission

    public func sendControl(_ envelope: ControlEnvelope, completion: (@Sendable (Error?) -> Void)? = nil) {
        do {
            let payload = try JSONEncoder().encode(envelope)
            sendEncryptedFrame(kind: .controlJSON, plaintext: payload, completion: completion)
        } catch {
            completion?(error)
        }
    }

    public func sendFileChunk(_ chunk: FileChunkFrame, completion: (@Sendable (Error?) -> Void)? = nil) {
        let payload = chunk.encodeBinary()
        sendEncryptedFrame(kind: .fileChunk, plaintext: payload, completion: completion)
    }

    public func sendFileTransferComplete(_ complete: FileTransferCompleteFrame, completion: (@Sendable (Error?) -> Void)? = nil) {
        do {
            let payload = try JSONEncoder().encode(complete)
            sendEncryptedFrame(kind: .fileTransferComplete, plaintext: payload, completion: completion)
        } catch {
            completion?(error)
        }
    }

    public func sendLiveAudioPacket(_ packet: LiveAudioPacketFrame, completion: (@Sendable (Error?) -> Void)? = nil) {
        let payload = packet.encodeBinary()
        sendEncryptedFrame(kind: .liveAudioStream, plaintext: payload, completion: completion)
    }

    public func sendLANVidDatagram(_ datagram: Data) {
        guard !datagram.isEmpty && datagram.count <= 65535 else { return }
        lock.lock()
        if isClosedFlag || inFlightLANVidDatagrams >= Self.maxInFlightLANVidDatagrams {
            lock.unlock()
            return
        }
        inFlightLANVidDatagrams += 1
        lock.unlock()

        sendEncryptedFrame(kind: .lanvidDatagram, plaintext: datagram) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.inFlightLANVidDatagrams = max(0, self.inFlightLANVidDatagrams - 1)
            self.lock.unlock()
        }
    }

    private func sendEncryptedFrame(
        kind: EncryptedFrameKind,
        plaintext: Data,
        completion: (@Sendable (Error?) -> Void)?
    ) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion?(EncryptedSessionError.sessionClosed)
                return
            }

            self.lock.lock()
            if self.isClosedFlag {
                self.lock.unlock()
                completion?(EncryptedSessionError.sessionClosed)
                return
            }
            let counter = self.sendPacketCounter
            self.sendPacketCounter &+= 1
            let shouldCorrupt = self.corruptNextOutboundCiphertextByte
            if shouldCorrupt {
                self.corruptNextOutboundCiphertextByte = false
            }
            self.lock.unlock()

            do {
                let nonceBytes = Self.makeNonceData(role: self.role, isSending: true, counter: counter)
                let nonce = try AES.GCM.Nonce(data: nonceBytes)
                let bodyLength = UInt32(1 + 12 + plaintext.count + 16)

                var aad = Data(capacity: 17)
                aad.appendUInt32BE(bodyLength)
                aad.append(kind.rawValue)
                aad.append(nonceBytes)

                let sealed = try AES.GCM.seal(
                    plaintext,
                    using: self.sessionKeys.controlSessionKey,
                    nonce: nonce,
                    authenticating: aad
                )

                var wire = Data(capacity: 4 + Int(bodyLength))
                wire.appendUInt32BE(bodyLength)
                wire.append(kind.rawValue)
                wire.append(nonceBytes)
                var cipherAndTag = Data(sealed.ciphertext)
                cipherAndTag.append(sealed.tag)
                if shouldCorrupt, !cipherAndTag.isEmpty {
                    cipherAndTag[0] ^= 0xFF
                }
                wire.append(cipherAndTag)

                self.lock.lock()
                self.bytesEncryptedSent &+= UInt64(wire.count)
                self.lock.unlock()

                self.connection.send(content: wire, completion: .contentProcessed { sendErr in
                    if let sendErr {
                        self.close(withError: sendErr)
                    }
                    completion?(sendErr)
                })
            } catch {
                completion?(error)
            }
        }
    }

    // MARK: - Inbound Framing & AES-256-GCM Decryption Loop

    private func scheduleNextReceive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 524_288) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if self.isClosed { return }

            if let data = content, !data.isEmpty {
                self.lock.lock()
                self.lastInboundActivitySeconds = ClockSyncEngine.monotonicSeconds()
                self.lock.unlock()

                self.receiveBuffer.append(data)
                self.processBufferedFrames()
            }

            if let error {
                self.close(withError: error)
                return
            }

            if isComplete {
                self.close(withError: nil)
                return
            }

            if !self.isClosed {
                self.scheduleNextReceive()
            }
        }
    }

    private func processBufferedFrames() {
        while receiveBuffer.count >= 4 {
            let bodyLength = Int(receiveBuffer.readUInt32BE(at: 0))
            // Sanity cap: max 8 MB single frame
            guard bodyLength >= (1 + 12 + 16), bodyLength <= 8_388_608 else {
                close(withError: EncryptedSessionError.aesGCMAuthenticationFailed)
                return
            }

            let totalFrameBytes = 4 + bodyLength
            guard receiveBuffer.count >= totalFrameBytes else {
                return
            }

            let frameSlice = receiveBuffer.subdata(in: 0..<totalFrameBytes)
            receiveBuffer.removeSubrange(0..<totalFrameBytes)

            let rawKind = frameSlice[4]
            guard let kind = EncryptedFrameKind(rawValue: rawKind), kind != .preAuthHandshake else {
                close(withError: EncryptedSessionError.unauthenticatedFrameRejected)
                return
            }

            let nonceData = frameSlice.subdata(in: 5..<17)
            let cipherPlusTag = frameSlice.subdata(in: 17..<totalFrameBytes)
            let cipherCount = cipherPlusTag.count - 16
            let ciphertext = cipherPlusTag.subdata(in: 0..<cipherCount)
            let tag = cipherPlusTag.subdata(in: cipherCount..<cipherPlusTag.count)

            lock.lock()
            let expectedCounter = expectedRecvCounter
            expectedRecvCounter &+= 1
            lock.unlock()

            let expectedNonceData = Self.makeNonceData(role: role, isSending: false, counter: expectedCounter)
            guard nonceData == expectedNonceData else {
                lock.lock()
                gcmAuthenticationFailures &+= 1
                lock.unlock()
                close(withError: EncryptedSessionError.aesGCMAuthenticationFailed)
                return
            }

            let aad = frameSlice.subdata(in: 0..<17)
            do {
                let nonce = try AES.GCM.Nonce(data: nonceData)
                let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
                let plaintext = try AES.GCM.open(box, using: sessionKeys.controlSessionKey, authenticating: aad)

                lock.lock()
                bytesDecryptedReceived &+= UInt64(plaintext.count)
                lock.unlock()

                dispatchDecryptedFrame(kind: kind, plaintext: plaintext)
            } catch {
                lock.lock()
                gcmAuthenticationFailures &+= 1
                lock.unlock()
                close(withError: EncryptedSessionError.aesGCMAuthenticationFailed)
                return
            }
        }
    }

    private func dispatchDecryptedFrame(kind: EncryptedFrameKind, plaintext: Data) {
        switch kind {
        case .preAuthHandshake:
            close(withError: EncryptedSessionError.unauthenticatedFrameRejected)

        case .controlJSON:
            guard let env = try? JSONDecoder().decode(ControlEnvelope.self, from: plaintext) else { return }
            if case .heartbeatPing(let sentTs) = env {
                sendControl(.heartbeatPong(echoedSentUptimeSeconds: sentTs))
                return
            }
            if case .heartbeatPong = env {
                return
            }
            lock.lock()
            let cb = onControlEnvelope
            lock.unlock()
            cb?(env)

        case .fileChunk:
            guard let chunk = try? FileChunkFrame.decodeBinary(plaintext) else { return }
            lock.lock()
            let cb = onFileChunkFrame
            lock.unlock()
            cb?(chunk)

        case .fileTransferComplete:
            guard let complete = try? JSONDecoder().decode(FileTransferCompleteFrame.self, from: plaintext) else { return }
            lock.lock()
            let cb = onFileCompleteFrame
            lock.unlock()
            cb?(complete)

        case .liveAudioStream:
            guard let pkt = try? LiveAudioPacketFrame.decodeBinary(plaintext) else { return }
            lock.lock()
            let cb = onLiveAudioFrame
            lock.unlock()
            cb?(pkt)

        case .lanvidDatagram:
            let cb = onLANVidDatagramReceived
            cb?(plaintext)
        }
    }

    // MARK: - Bidirectional Heartbeat & Dead-Peer Detection

    private func startHeartbeatMonitor() {
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(
            deadline: .now() + heartbeatIntervalSeconds,
            repeating: heartbeatIntervalSeconds
        )
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed else { return }
            let now = ClockSyncEngine.monotonicSeconds()
            self.lock.lock()
            let idle = now - self.lastInboundActivitySeconds
            self.lock.unlock()

            if idle > self.deadPeerTimeoutSeconds {
                self.close(withError: EncryptedSessionError.deadPeerTimeout)
                return
            }

            self.sendControl(.heartbeatPing(sentUptimeSeconds: now))
        }
        lock.lock()
        if !isClosedFlag {
            heartbeatTimer = timer
            timer.resume()
        }
        lock.unlock()
    }

    private static func makeNonceData(role: Role, isSending: Bool, counter: UInt64) -> Data {
        let clientToServer: Bool
        switch (role, isSending) {
        case (.clientInitiator, true), (.serverResponder, false):
            clientToServer = true
        case (.clientInitiator, false), (.serverResponder, true):
            clientToServer = false
        }
        var nonce = Data(capacity: 12)
        if clientToServer {
            nonce.append(contentsOf: [0x43, 0x32, 0x53, 0x31]) // "C2S1"
        } else {
            nonce.append(contentsOf: [0x53, 0x32, 0x43, 0x31]) // "S2C1"
        }
        nonce.appendUInt64BE(counter)
        return nonce
    }
}

// MARK: - TCP Handshake Negotiator & Resumable Sliding-Window File Transfer Coordinator

public struct FileTransferResultMetrics: Equatable, Sendable {
    public var transferID: UUID
    public var outputFileURL: URL
    public var verifiedSHA256Hex: String
    public var totalFileBytes: Int64
    public var totalPayloadBytesTransmittedOverWire: Int64
    public var resumeCount: Int
    public var rejectedCorruptChunks: Int

    public init(
        transferID: UUID,
        outputFileURL: URL,
        verifiedSHA256Hex: String,
        totalFileBytes: Int64,
        totalPayloadBytesTransmittedOverWire: Int64,
        resumeCount: Int,
        rejectedCorruptChunks: Int
    ) {
        self.transferID = transferID
        self.outputFileURL = outputFileURL
        self.verifiedSHA256Hex = verifiedSHA256Hex
        self.totalFileBytes = totalFileBytes
        self.totalPayloadBytesTransmittedOverWire = totalPayloadBytesTransmittedOverWire
        self.resumeCount = resumeCount
        self.rejectedCorruptChunks = rejectedCorruptChunks
    }
}

public final class StudioPeerNode: @unchecked Sendable {
    public enum ConnectionStatus: Equatable, Sendable {
        case disconnected
        case connecting
        case awaitingPIN
        case connected(peerDeviceID: String, peerDisplayName: String)
    }

    public let deviceID: String
    private var localDisplayNameValue: String
    public let trustStore: PairingTrustStore
    public let incompleteJournal: IncompleteTakesJournal
    public let destinationDirectoryURL: URL
    public let clockSyncEngine = ClockSyncEngine()
    public let liveAudioJitterBuffer = AdaptiveAudioJitterBuffer()

    private let queue: DispatchQueue
    private let lock = NSLock()

    private var tcpListener: NWListener?
    private var boundPort: UInt16?
    private var activeSessionValue: EncryptedPeerSession?
    private var statusValue: ConnectionStatus = .disconnected

    // Auto-reconnect configuration
    private var autoReconnectTargetEndpoint: NWEndpoint?
    private var autoReconnectTargetDeviceID: String?
    private var autoReconnectSuppressedByUser: Bool = false
    private var isStopped: Bool = false
    private let heartbeatIntervalSeconds: Double
    private let deadPeerTimeoutSeconds: Double
    private let reconnectDelaySeconds: Double

    // Server PIN state
    private var activeGeneratedPIN: String?
    private var onLANVidDatagramReceivedValue: (@Sendable (Data) -> Void)?
    public var onPINDisplayRequested: (@Sendable (String, String) -> Void)?
    public var onConnectionStatusChanged: (@Sendable (ConnectionStatus) -> Void)?
    public var onControlMessageReceived: (@Sendable (ControlEnvelope) -> Void)?
    public var onCompletedFileReceived: (@Sendable (FileTransferOffer, URL, String) -> Void)?
    public var onLANVidDatagramReceived: (@Sendable (Data) -> Void)? {
        get { lock.withLock { onLANVidDatagramReceivedValue } }
        set { lock.withLock { onLANVidDatagramReceivedValue = newValue } }
    }

    // Sliding-window outbound file transfer state
    private final class OutboundTransferContext {
        let offer: FileTransferOffer
        let sourceFileURL: URL
        let chunkSizeBytes: Int
        let windowSizeChunks: Int
        var nextSendOffset: Int64 = 0
        var highestAckedOffset: Int64 = 0
        var nextChunkIndex: UInt32 = 0
        var inFlightChunks: Int = 0
        var sentCompletionFrame: Bool = false
        var isPausedWaitingReconnect: Bool = false
        var totalPayloadBytesSent: Int64 = 0
        var resumeCount: Int = 0
        var corruptChunkRejectionsSeen: Int = 0
        var corruptSingleChunkCRCOnce: Bool = false
        var completion: (@Sendable (Result<FileTransferResultMetrics, Error>) -> Void)?

        init(
            offer: FileTransferOffer,
            sourceFileURL: URL,
            chunkSizeBytes: Int,
            windowSizeChunks: Int,
            corruptSingleChunkCRCOnce: Bool,
            completion: (@Sendable (Result<FileTransferResultMetrics, Error>) -> Void)?
        ) {
            self.offer = offer
            self.sourceFileURL = sourceFileURL
            self.chunkSizeBytes = chunkSizeBytes
            self.windowSizeChunks = max(1, min(8, windowSizeChunks))
            self.corruptSingleChunkCRCOnce = corruptSingleChunkCRCOnce
            self.completion = completion
        }
    }

    // Inbound partial file state
    private final class InboundTransferContext {
        let offer: FileTransferOffer
        let partialFileURL: URL
        let finalFileURL: URL
        var receivedContiguousBytes: Int64
        var rejectedCorruptChunks: Int = 0
        var awaitingRewindToOffset: Int64?

        init(
            offer: FileTransferOffer,
            partialFileURL: URL,
            finalFileURL: URL,
            receivedContiguousBytes: Int64
        ) {
            self.offer = offer
            self.partialFileURL = partialFileURL
            self.finalFileURL = finalFileURL
            self.receivedContiguousBytes = receivedContiguousBytes
        }
    }

    private static let clientConnectTimeoutSeconds: TimeInterval = 3.5

    private var resolveLatestEndpointForPeerValue: (@Sendable (String) -> NWEndpoint?)?
    public var resolveLatestEndpointForPeer: (@Sendable (String) -> NWEndpoint?)? {
        get { lock.withLock { resolveLatestEndpointForPeerValue } }
        set { lock.withLock { resolveLatestEndpointForPeerValue = newValue } }
    }

    private var outboundTransfers: [UUID: OutboundTransferContext] = [:]
    private var inboundTransfers: [UUID: InboundTransferContext] = [:]

    public init(
        deviceID: String,
        displayName: String,
        trustStore: PairingTrustStore,
        incompleteJournal: IncompleteTakesJournal,
        destinationDirectoryURL: URL,
        heartbeatIntervalSeconds: Double = 1.0,
        deadPeerTimeoutSeconds: Double = 3.0,
        reconnectDelaySeconds: Double = 0.20
    ) {
        self.deviceID = deviceID
        self.localDisplayNameValue = displayName
        self.trustStore = trustStore
        self.incompleteJournal = incompleteJournal
        self.destinationDirectoryURL = destinationDirectoryURL
        self.heartbeatIntervalSeconds = heartbeatIntervalSeconds
        self.deadPeerTimeoutSeconds = deadPeerTimeoutSeconds
        self.reconnectDelaySeconds = reconnectDelaySeconds
        self.queue = DispatchQueue(label: "com.pashamac.iphonestudio.peernode.\(deviceID)")
        try? FileManager.default.createDirectory(at: destinationDirectoryURL, withIntermediateDirectories: true)
    }

    public var displayName: String {
        lock.lock()
        defer { lock.unlock() }
        return localDisplayNameValue
    }

    public func setDisplayName(_ name: String) {
        lock.lock()
        localDisplayNameValue = name
        lock.unlock()
    }

    public var status: ConnectionStatus {
        lock.lock()
        defer { lock.unlock() }
        return statusValue
    }

    public var activeSession: EncryptedPeerSession? {
        lock.lock()
        defer { lock.unlock() }
        return activeSessionValue
    }

    public var activeRemoteHostAddress: String? {
        activeSession?.remoteHostAddress
    }

    public var isAutoReconnectSuppressedByUser: Bool {
        lock.withLock { autoReconnectSuppressedByUser }
    }

    public func clearAutoReconnectSuppression() {
        lock.withLock { autoReconnectSuppressedByUser = false }
    }

    /// Routes an unstarted (or active) incoming `NWConnection` from `BonjourAdvertiserService.onIncomingConnection`
    /// directly into this node's authenticated handshake & encrypted session pipeline.
    public func acceptIncomingConnection(_ connection: NWConnection) {
        queue.async { [weak self] in
            self?.handleIncomingServerConnection(connection)
        }
    }

    public var currentPINOnServer: String? {
        lock.lock()
        defer { lock.unlock() }
        return activeGeneratedPIN
    }

    public func generateFreshServerPIN() -> String {
        let pin = PairingCryptoHandshake.generateSixDigitPIN()
        lock.lock()
        activeGeneratedPIN = pin
        lock.unlock()
        return pin
    }

    // MARK: - Server Listener Startup

    public func startListening(onPort port: UInt16 = 0) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    let params = NetworkRoutePolicy.makeTCPParameters()
                    let listener: NWListener
                    if port == 0 {
                        listener = try NWListener(using: params)
                    } else {
                        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                            throw URLError(.badURL)
                        }
                        listener = try NWListener(using: params, on: nwPort)
                    }

                    final class ResumeOnceBox: @unchecked Sendable {
                        var resumed = false
                    }
                    let once = ResumeOnceBox()

                    listener.stateUpdateHandler = { [weak weakSelf = self] state in
                        guard let strongSelf = weakSelf else { return }
                        switch state {
                        case .ready:
                            let assigned = listener.port?.rawValue ?? port
                            strongSelf.lock.withLock {
                                strongSelf.boundPort = assigned
                            }
                            if !once.resumed {
                                once.resumed = true
                                continuation.resume(returning: assigned)
                            }
                        case .failed(let err):
                            if !once.resumed {
                                once.resumed = true
                                continuation.resume(throwing: err)
                            }
                        default:
                            break
                        }
                    }

                    listener.newConnectionHandler = { [weak weakSelf = self] conn in
                        weakSelf?.handleIncomingServerConnection(conn)
                    }

                    self.lock.withLock {
                        self.tcpListener = listener
                    }
                    listener.start(queue: self.queue)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func stopAll() {
        lock.lock()
        isStopped = true
        autoReconnectSuppressedByUser = true
        let listener = tcpListener
        tcpListener = nil
        let session = activeSessionValue
        activeSessionValue = nil
        lock.unlock()

        listener?.cancel()
        session?.close()
        updateStatus(.disconnected)
    }

    // MARK: - Client Connection (First-Time PIN Pairing & Trusted Auto-Reconnect)

    public func connectWithPIN(
        host: String,
        port: UInt16,
        expectedPeerDeviceID: String? = nil,
        sixDigitPIN: String
    ) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw URLError(.badURL)
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        try await connectWithPIN(
            endpoint: endpoint,
            expectedPeerDeviceID: expectedPeerDeviceID,
            sixDigitPIN: sixDigitPIN
        )
    }

    public func connectWithPIN(
        endpoint: NWEndpoint,
        expectedPeerDeviceID: String? = nil,
        sixDigitPIN: String
    ) async throws {
        lock.withLock {
            autoReconnectSuppressedByUser = false
            autoReconnectTargetEndpoint = endpoint
            autoReconnectTargetDeviceID = expectedPeerDeviceID
        }

        try await performClientConnect(
            endpoint: endpoint,
            mode: .firstTimePIN,
            pinOrSecret: PairingCryptoHandshake.pinAuthenticationMaterial(fromSixDigitPIN: sixDigitPIN)
        )
    }

    public func connectTrustedPeer(
        host: String,
        port: UInt16,
        peerDeviceID: String
    ) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw URLError(.badURL)
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        try await connectTrustedPeer(endpoint: endpoint, peerDeviceID: peerDeviceID)
    }

    public func connectTrustedPeer(
        endpoint: NWEndpoint,
        peerDeviceID: String
    ) async throws {
        guard let trust = trustStore.trustedPeer(forDeviceID: peerDeviceID) else {
            throw PairingError.untrustedPeer
        }

        lock.withLock {
            autoReconnectSuppressedByUser = false
            autoReconnectTargetEndpoint = endpoint
            autoReconnectTargetDeviceID = peerDeviceID
        }

        try await performClientConnect(
            endpoint: endpoint,
            mode: .trustedReconnect,
            pinOrSecret: trust.sharedSecretData
        )
    }

    public func manualReconnect() async throws {
        let (endpointOpt, peerIDOpt, resolver) = lock.withLock { () -> (NWEndpoint?, String?, (@Sendable (String) -> NWEndpoint?)?) in
            autoReconnectSuppressedByUser = false
            return (autoReconnectTargetEndpoint, autoReconnectTargetDeviceID, resolveLatestEndpointForPeerValue)
        }

        guard let peerID = peerIDOpt,
              let endpoint = resolver?(peerID) ?? endpointOpt else {
            throw PairingError.untrustedPeer
        }
        try await connectTrustedPeer(endpoint: endpoint, peerDeviceID: peerID)
    }

    /// Triggers the 6-digit pairing PIN confirmation sheet on the remote untrusted iPhone before the Mac user enters the PIN.
    public func requestRemotePINDisplay(host: String, port: UInt16) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw URLError(.badURL)
        }
        try await requestRemotePINDisplay(endpoint: .hostPort(host: NWEndpoint.Host(host), port: nwPort))
    }

    public func requestRemotePINDisplay(endpoint: NWEndpoint) async throws {
        let conn = NWConnection(to: endpoint, using: NetworkRoutePolicy.makeTCPParameters())
        let myDeviceID = deviceID
        let myDisplayName = displayName

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class PromptStateBox: @unchecked Sendable {
                var finished = false
                var rxBuffer = Data()
                var timeoutWorkItem: DispatchWorkItem?
            }
            let st = PromptStateBox()

            @Sendable func completeOnce(_ result: Result<Void, Error>) {
                guard !st.finished else { return }
                st.finished = true
                st.timeoutWorkItem?.cancel()
                st.timeoutWorkItem = nil
                conn.stateUpdateHandler = nil
                conn.forceCancel()
                continuation.resume(with: result)
            }

            let timeoutWorkItem = DispatchWorkItem {
                completeOnce(.failure(URLError(.timedOut)))
            }
            st.timeoutWorkItem = timeoutWorkItem
            self.queue.asyncAfter(deadline: .now() + Self.clientConnectTimeoutSeconds, execute: timeoutWorkItem)

            @Sendable func readPromptAck() {
                func tryParse() -> Bool {
                    guard st.rxBuffer.count >= 5 else { return false }
                    let bodyLen = Int(st.rxBuffer.readUInt32BE(at: 0))
                    guard bodyLen >= 1, bodyLen <= 65_536 else {
                        completeOnce(.failure(PairingError.malformedHandshakeFrame))
                        return true
                    }
                    guard st.rxBuffer.count >= 4 + bodyLen else { return false }
                    guard st.rxBuffer[4] == EncryptedFrameKind.preAuthHandshake.rawValue else {
                        completeOnce(.failure(PairingError.malformedHandshakeFrame))
                        return true
                    }
                    let json = st.rxBuffer.subdata(in: 5..<(4 + bodyLen))
                    st.rxBuffer.removeSubrange(0..<(4 + bodyLen))
                    guard let pkt = try? JSONDecoder().decode(HandshakeWirePacket.self, from: json),
                          case .pinPromptAck = pkt else {
                        completeOnce(.failure(PairingError.malformedHandshakeFrame))
                        return true
                    }
                    completeOnce(.success(()))
                    return true
                }

                if tryParse() { return }
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isEOF, err in
                    if let err {
                        completeOnce(.failure(err))
                        return
                    }
                    if let data, !data.isEmpty {
                        st.rxBuffer.append(data)
                        if tryParse() { return }
                    }
                    if isEOF {
                        completeOnce(.failure(PairingError.connectionClosedDuringHandshake))
                        return
                    }
                    readPromptAck()
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    Self.sendPreAuthPacket(
                        .requestPINPrompt(clientDeviceID: myDeviceID, clientDisplayName: myDisplayName),
                        over: conn
                    ) { sendErr in
                        if let sendErr {
                            completeOnce(.failure(sendErr))
                            return
                        }
                        readPromptAck()
                    }
                case .failed(let err):
                    completeOnce(.failure(err))
                case .cancelled:
                    completeOnce(.failure(URLError(.cancelled)))
                default:
                    break
                }
            }

            conn.start(queue: self.queue)
        }
    }

    /// Initiates clean user-requested disconnect (e.g., "Disconnect Mac" tapped directly on iPhone)
    /// suppressing automatic background reconnection until manually reconnected.
    public func disconnectInitiatedByUser(reason: String = "User disconnected") {
        lock.lock()
        autoReconnectSuppressedByUser = true
        let session = activeSessionValue
        activeSessionValue = nil
        lock.unlock()

        if let session {
            session.sendControl(.userInitiatedDisconnect(reason: reason)) { _ in
                session.close()
            }
        }
        updateStatus(.disconnected)
    }

    /// Resets pairing trust locally AND notifies the connected peer so neither side auto-reconnects without a new 6-digit PIN.
    public func resetPairingAndUnpair(peerDeviceID: String? = nil) {
        lock.lock()
        autoReconnectSuppressedByUser = true
        let targetID = peerDeviceID ?? autoReconnectTargetDeviceID ?? activeSessionValue?.sessionKeys.peerDeviceID
        let session = activeSessionValue
        activeSessionValue = nil
        let myID = deviceID
        lock.unlock()

        if let targetID {
            trustStore.removeTrustedPeer(deviceID: targetID)
        } else {
            trustStore.resetAllPairings()
        }

        if let session {
            session.sendControl(.unpairAndRevokeTrust(initiatorDeviceID: myID)) { _ in
                session.close()
            }
        }
        updateStatus(.disconnected)
    }

    // MARK: - Client Pre-Auth Handshake Driver

    private func performClientConnect(
        endpoint: NWEndpoint,
        mode: PairingHandshakeMode,
        pinOrSecret: Data
    ) async throws {
        updateStatus(.connecting)
        let conn = NWConnection(to: endpoint, using: NetworkRoutePolicy.makeTCPParameters())

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class HandshakeStateBox: @unchecked Sendable {
                var completed = false
                var rxBuffer = Data()
                let clientPrivKey = Curve25519.KeyAgreement.PrivateKey()
                var clientHello: PairingClientHello?
                var expectedServerTag: Data?
                var derivedKeys: DerivedPeerSessionKeys?
                var timeoutWorkItem: DispatchWorkItem?
            }
            let hs = HandshakeStateBox()

            @Sendable func failHandshake(_ err: Error) {
                guard !hs.completed else { return }
                hs.completed = true
                hs.timeoutWorkItem?.cancel()
                hs.timeoutWorkItem = nil
                conn.stateUpdateHandler = nil
                conn.forceCancel()
                if mode == .firstTimePIN {
                    self.lock.withLock {
                        if self.activeSessionValue == nil {
                            self.autoReconnectTargetEndpoint = nil
                            self.autoReconnectTargetDeviceID = nil
                        }
                    }
                }
                self.updateStatus(.disconnected)
                continuation.resume(throwing: err)
            }

            let timeoutWorkItem = DispatchWorkItem {
                failHandshake(URLError(.timedOut))
            }
            hs.timeoutWorkItem = timeoutWorkItem
            self.queue.asyncAfter(deadline: .now() + Self.clientConnectTimeoutSeconds, execute: timeoutWorkItem)

            @Sendable func readNextPreAuthPacket(_ handler: @escaping @Sendable (HandshakeWirePacket) -> Void) {
                func tryParse() -> Bool {
                    guard hs.rxBuffer.count >= 5 else { return false }
                    let bodyLen = Int(hs.rxBuffer.readUInt32BE(at: 0))
                    guard bodyLen >= 1, bodyLen <= 65_536 else {
                        failHandshake(PairingError.malformedHandshakeFrame)
                        return true
                    }
                    guard hs.rxBuffer.count >= 4 + bodyLen else { return false }
                    let kindByte = hs.rxBuffer[4]
                    guard kindByte == EncryptedFrameKind.preAuthHandshake.rawValue else {
                        failHandshake(PairingError.malformedHandshakeFrame)
                        return true
                    }
                    let jsonBytes = hs.rxBuffer.subdata(in: 5..<(4 + bodyLen))
                    hs.rxBuffer.removeSubrange(0..<(4 + bodyLen))
                    guard let pkt = try? JSONDecoder().decode(HandshakeWirePacket.self, from: jsonBytes) else {
                        failHandshake(PairingError.malformedHandshakeFrame)
                        return true
                    }
                    handler(pkt)
                    return true
                }

                if tryParse() { return }
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isEOF, err in
                    if let err {
                        failHandshake(err)
                        return
                    }
                    if let data, !data.isEmpty {
                        hs.rxBuffer.append(data)
                        if tryParse() { return }
                    }
                    if isEOF {
                        failHandshake(PairingError.connectionClosedDuringHandshake)
                        return
                    }
                    readNextPreAuthPacket(handler)
                }
            }

            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let hello = PairingClientHello(
                        clientDeviceID: self.deviceID,
                        clientDisplayName: self.displayName,
                        mode: mode,
                        clientEphemeralPublicKey: Data(hs.clientPrivKey.publicKey.rawRepresentation),
                        clientNonce: PairingCryptoHandshake.randomNonce()
                    )
                    hs.clientHello = hello
                    Self.sendPreAuthPacket(.clientHello(hello), over: conn) { sendErr in
                        if let sendErr { failHandshake(sendErr); return }
                    }

                    readNextPreAuthPacket { pkt1 in
                        guard case .serverHello(let serverHello) = pkt1,
                              let cHello = hs.clientHello else {
                            failHandshake(PairingError.malformedHandshakeFrame)
                            return
                        }
                        do {
                            let computed = try PairingCryptoHandshake.computeClientHandshake(
                                clientHello: cHello,
                                clientPrivateKey: hs.clientPrivKey,
                                serverHello: serverHello,
                                pinOrSharedSecret: pinOrSecret
                            )
                            hs.expectedServerTag = computed.expectedServerTag
                            hs.derivedKeys = computed.sessionKeys

                            Self.sendPreAuthPacket(.clientConfirm(computed.confirm), over: conn) { sendErr in
                                if let sendErr { failHandshake(sendErr); return }
                            }

                            readNextPreAuthPacket { pkt2 in
                                guard case .serverResult(let result) = pkt2,
                                      let keys = hs.derivedKeys,
                                      let expectedTag = hs.expectedServerTag else {
                                    failHandshake(PairingError.malformedHandshakeFrame)
                                    return
                                }
                                guard result.accepted,
                                      let serverTag = result.serverConfirmationTag,
                                      PairingCryptoHandshake.constantTimeEquals(serverTag, expectedTag) else {
                                    failHandshake(PairingError.invalidPINOrAuthenticationFailed)
                                    return
                                }

                                // Mutual authentication succeeded: persist trust & promote to EncryptedPeerSession!
                                self.trustStore.saveTrustedPeer(
                                    TrustedPeerRecord(
                                        peerDeviceID: keys.peerDeviceID,
                                        peerDisplayName: keys.peerDisplayName,
                                        sharedSecretData: keys.persistentPairingSecret
                                    )
                                )
                                self.lock.lock()
                                self.autoReconnectTargetDeviceID = keys.peerDeviceID
                                self.lock.unlock()

                                hs.timeoutWorkItem?.cancel()
                                hs.timeoutWorkItem = nil
                                conn.stateUpdateHandler = nil
                                hs.completed = true
                                self.installEstablishedSession(
                                    connection: conn,
                                    role: .clientInitiator,
                                    keys: keys,
                                    leftoverBuffer: hs.rxBuffer
                                )
                                continuation.resume(returning: ())
                            }
                        } catch {
                            failHandshake(error)
                        }
                    }

                case .failed(let err):
                    failHandshake(err)
                case .cancelled:
                    failHandshake(URLError(.cancelled))
                default:
                    break
                }
            }

            conn.start(queue: self.queue)
        }
    }

    // MARK: - Server Pre-Auth Handshake Responder

    private func handleIncomingServerConnection(_ conn: NWConnection) {
        final class ServerHSBox: @unchecked Sendable {
            var rxBuffer = Data()
            var finished = false
            let serverPrivKey = Curve25519.KeyAgreement.PrivateKey()
        }
        let hs = ServerHSBox()

        @Sendable func abortServerHS() {
            guard !hs.finished else { return }
            hs.finished = true
            conn.forceCancel()
        }

        @Sendable func readPacket(_ handler: @escaping @Sendable (HandshakeWirePacket) -> Void) {
            func tryParse() -> Bool {
                guard hs.rxBuffer.count >= 5 else { return false }
                let bodyLen = Int(hs.rxBuffer.readUInt32BE(at: 0))
                guard bodyLen >= 1, bodyLen <= 65_536 else {
                    abortServerHS()
                    return true
                }
                guard hs.rxBuffer.count >= 4 + bodyLen else { return false }
                guard hs.rxBuffer[4] == EncryptedFrameKind.preAuthHandshake.rawValue else {
                    abortServerHS()
                    return true
                }
                let json = hs.rxBuffer.subdata(in: 5..<(4 + bodyLen))
                hs.rxBuffer.removeSubrange(0..<(4 + bodyLen))
                guard let pkt = try? JSONDecoder().decode(HandshakeWirePacket.self, from: json) else {
                    abortServerHS()
                    return true
                }
                handler(pkt)
                return true
            }

            if tryParse() { return }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isEOF, err in
                if err != nil { abortServerHS(); return }
                if let data, !data.isEmpty {
                    hs.rxBuffer.append(data)
                    if tryParse() { return }
                }
                if isEOF { abortServerHS(); return }
                readPacket(handler)
            }
        }

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                readPacket { pkt1 in
                    if case let .requestPINPrompt(_, clientDisplayName) = pkt1 {
                        let pin: String
                        self.lock.lock()
                        if let existing = self.activeGeneratedPIN {
                            pin = existing
                        } else {
                            let generated = PairingCryptoHandshake.generateSixDigitPIN()
                            self.activeGeneratedPIN = generated
                            pin = generated
                        }
                        let pinCallback = self.onPINDisplayRequested
                        self.lock.unlock()
                        pinCallback?(pin, clientDisplayName)

                        Self.sendPreAuthPacket(.pinPromptAck(serverDeviceID: self.deviceID), over: conn) { _ in
                            hs.finished = true
                            conn.cancel()
                        }
                        return
                    }

                    guard case .clientHello(let clientHello) = pkt1 else {
                        abortServerHS()
                        return
                    }

                    let authMaterial: Data
                    switch clientHello.mode {
                    case .firstTimePIN:
                        let pin: String
                        self.lock.lock()
                        if let existing = self.activeGeneratedPIN {
                            pin = existing
                        } else {
                            let generated = PairingCryptoHandshake.generateSixDigitPIN()
                            self.activeGeneratedPIN = generated
                            pin = generated
                        }
                        let pinCallback = self.onPINDisplayRequested
                        self.lock.unlock()
                        pinCallback?(pin, clientHello.clientDisplayName)
                        authMaterial = PairingCryptoHandshake.pinAuthenticationMaterial(fromSixDigitPIN: pin)

                    case .trustedReconnect:
                        guard let trust = self.trustStore.trustedPeer(forDeviceID: clientHello.clientDeviceID) else {
                            let rejectHello = PairingServerHello(
                                serverDeviceID: self.deviceID,
                                serverDisplayName: self.displayName,
                                canProceed: false,
                                rejectionReason: PairingError.untrustedPeer.localizedDescription,
                                serverEphemeralPublicKey: Data(),
                                serverNonce: Data()
                            )
                            Self.sendPreAuthPacket(.serverHello(rejectHello), over: conn) { _ in
                                abortServerHS()
                            }
                            return
                        }
                        authMaterial = trust.sharedSecretData
                    }

                    let serverHello = PairingServerHello(
                        serverDeviceID: self.deviceID,
                        serverDisplayName: self.displayName,
                        canProceed: true,
                        serverEphemeralPublicKey: Data(hs.serverPrivKey.publicKey.rawRepresentation),
                        serverNonce: PairingCryptoHandshake.randomNonce()
                    )

                    Self.sendPreAuthPacket(.serverHello(serverHello), over: conn) { sendErr in
                        if sendErr != nil { abortServerHS(); return }
                    }

                    readPacket { pkt2 in
                        guard case .clientConfirm(let clientConfirm) = pkt2 else {
                            abortServerHS()
                            return
                        }
                        do {
                            let verified = try PairingCryptoHandshake.verifyClientAndProduceServerResult(
                                clientHello: clientHello,
                                serverHello: serverHello,
                                serverPrivateKey: hs.serverPrivKey,
                                clientConfirm: clientConfirm,
                                pinOrSharedSecret: authMaterial
                            )

                            Self.sendPreAuthPacket(.serverResult(verified.serverResult), over: conn) { sendErr in
                                if sendErr != nil || !verified.serverResult.accepted {
                                    abortServerHS()
                                    return
                                }

                                if clientHello.mode == .firstTimePIN {
                                    self.lock.lock()
                                    self.activeGeneratedPIN = nil
                                    self.lock.unlock()
                                }

                                let stoppedNow = self.lock.withLock { self.isStopped }
                                guard !stoppedNow else {
                                    abortServerHS()
                                    return
                                }
                                self.trustStore.saveTrustedPeer(
                                    TrustedPeerRecord(
                                        peerDeviceID: verified.sessionKeys.peerDeviceID,
                                        peerDisplayName: verified.sessionKeys.peerDisplayName,
                                        sharedSecretData: verified.sessionKeys.persistentPairingSecret
                                    )
                                )
                                conn.stateUpdateHandler = nil
                                hs.finished = true
                                self.installEstablishedSession(
                                    connection: conn,
                                    role: .serverResponder,
                                    keys: verified.sessionKeys,
                                    leftoverBuffer: hs.rxBuffer
                                )
                            }
                        } catch {
                            abortServerHS()
                        }
                    }
                }
            } else if case .failed = state {
                abortServerHS()
            }
        }

        if conn.state == .setup {
            conn.start(queue: queue)
        } else if conn.state == .ready {
            conn.stateUpdateHandler?(.ready)
        }
    }

    private static func sendPreAuthPacket(
        _ packet: HandshakeWirePacket,
        over conn: NWConnection,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard let json = try? JSONEncoder().encode(packet) else {
            completion(PairingError.malformedHandshakeFrame)
            return
        }
        let bodyLen = UInt32(1 + json.count)
        var wire = Data(capacity: 4 + Int(bodyLen))
        wire.appendUInt32BE(bodyLen)
        wire.append(EncryptedFrameKind.preAuthHandshake.rawValue)
        wire.append(json)
        conn.send(content: wire, completion: .contentProcessed { err in
            completion(err)
        })
    }

    // MARK: - Active Session Installation, Clock Sync, File Transfer & Auto-Reconnect

    private func installEstablishedSession(
        connection: NWConnection,
        role: EncryptedPeerSession.Role,
        keys: DerivedPeerSessionKeys,
        leftoverBuffer: Data
    ) {
        let session = EncryptedPeerSession(
            connection: connection,
            role: role,
            sessionKeys: keys,
            ioQueue: queue,
            initialBuffer: leftoverBuffer,
            heartbeatIntervalSeconds: heartbeatIntervalSeconds,
            deadPeerTimeoutSeconds: deadPeerTimeoutSeconds
        )

        session.onControlEnvelope = { [weak self] env in
            self?.handleInboundControl(env, from: session)
        }
        session.onFileChunkFrame = { [weak self] chunk in
            self?.handleInboundFileChunk(chunk, from: session)
        }
        session.onFileCompleteFrame = { [weak self] complete in
            self?.handleInboundFileComplete(complete, from: session)
        }
        session.onLiveAudioFrame = { [weak self] audioFrame in
            self?.liveAudioJitterBuffer.push(audioFrame)
        }
        session.onLANVidDatagramReceived = { [weak self] datagram in
            self?.onLANVidDatagramReceived?(datagram)
        }
        session.onSessionDisconnected = { [weak self] disconnectErr in
            self?.handleSessionDisconnected(session, error: disconnectErr)
        }

        lock.lock()
        let previous = activeSessionValue
        activeSessionValue = session
        lock.unlock()

        previous?.close()
        session.start()
        updateStatus(.connected(peerDeviceID: keys.peerDeviceID, peerDisplayName: keys.peerDisplayName))

        // Kick off startup clock sync probe burst + resume any interrupted outbound/inbound file transfers!
        queue.async { [weak self] in
            guard let self else { return }
            if role == .clientInitiator {
                for _ in 0..<ClockSyncEngine.startupBurstCount {
                    let ping = self.clockSyncEngine.makePing()
                    session.sendControl(.clockSyncPing(ping))
                }
            }
            self.resumeInterruptedTransfersOnSessionReady(session: session)
        }
    }

    private func handleSessionDisconnected(_ disconnectedSession: EncryptedPeerSession, error: Error?) {
        lock.lock()
        guard activeSessionValue === disconnectedSession else {
            lock.unlock()
            return
        }
        activeSessionValue = nil
        let shouldReconnect = !isStopped
            && !autoReconnectSuppressedByUser
            && autoReconnectTargetEndpoint != nil
            && autoReconnectTargetDeviceID != nil
        let endpoint = autoReconnectTargetEndpoint
        let peerID = autoReconnectTargetDeviceID

        // Mark any active inbound journal entries as interrupted and pause outbound contexts
        for (_, ctx) in outboundTransfers {
            ctx.isPausedWaitingReconnect = true
            ctx.inFlightChunks = 0
        }
        let activeInboundIDs = Array(inboundTransfers.keys)
        lock.unlock()

        for id in activeInboundIDs {
            incompleteJournal.markInterrupted(id: id)
        }

        updateStatus(.disconnected)

        guard shouldReconnect, let endpoint, let peerID, trustStore.isTrusted(deviceID: peerID) else {
            return
        }

        scheduleAutomaticReconnect(endpoint: endpoint, peerDeviceID: peerID, attempt: 1)
    }

    private func scheduleAutomaticReconnect(
        endpoint: NWEndpoint,
        peerDeviceID: String,
        attempt: Int
    ) {
        let backoff = min(2.0, reconnectDelaySeconds * pow(1.3, Double(min(attempt - 1, 5))))
        queue.asyncAfter(deadline: .now() + backoff) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let cancelled = self.isStopped
                || self.autoReconnectSuppressedByUser
                || self.activeSessionValue != nil
                || !self.trustStore.isTrusted(deviceID: peerDeviceID)
            let resolver = self.resolveLatestEndpointForPeerValue
            self.lock.unlock()
            if cancelled { return }

            let latestEndpoint = resolver?(peerDeviceID) ?? endpoint
            Task {
                do {
                    try await self.connectTrustedPeer(endpoint: latestEndpoint, peerDeviceID: peerDeviceID)
                } catch {
                    self.scheduleAutomaticReconnect(
                        endpoint: latestEndpoint,
                        peerDeviceID: peerDeviceID,
                        attempt: attempt + 1
                    )
                }
            }
        }
    }

    // MARK: - Inbound Control Dispatch

    private func handleInboundControl(_ env: ControlEnvelope, from session: EncryptedPeerSession) {
        switch env {
        case .clockSyncPing(let ping):
            let now = ClockSyncEngine.monotonicSeconds()
            let pong = ClockSyncEngine.makePong(for: ping, serverRecvSeconds: now, serverSendSeconds: ClockSyncEngine.monotonicSeconds())
            session.sendControl(.clockSyncPong(pong))

        case .clockSyncPong(let pong):
            _ = clockSyncEngine.ingestPong(pong)

        case .userInitiatedDisconnect:
            lock.lock()
            autoReconnectSuppressedByUser = true
            lock.unlock()
            session.close()

        case .unpairAndRevokeTrust(let initiatorID):
            lock.lock()
            autoReconnectSuppressedByUser = true
            lock.unlock()
            trustStore.removeTrustedPeer(deviceID: initiatorID)
            trustStore.removeTrustedPeer(deviceID: session.sessionKeys.peerDeviceID)
            session.close()

        case .fileTransferOffer(let offer):
            handleFileTransferOffer(offer, from: session)

        case .fileTransferAccept(let transferID, let resumeOffset):
            handleFileTransferAccept(transferID: transferID, resumeFromOffset: resumeOffset, over: session)

        case .fileChunkWindowAck(let transferID, let highestOffset, _):
            handleFileChunkWindowAck(transferID: transferID, highestOffset: highestOffset, over: session)

        case .fileChunkCorruptReject(let transferID, _, let resumeFromOffset, _):
            handleFileChunkCorruptReject(transferID: transferID, resumeFromOffset: resumeFromOffset, over: session)

        case .resumeTransferRequest(let req):
            if let ctx = inboundTransfers[req.transferID] {
                session.sendControl(.fileTransferAccept(transferID: req.transferID, resumeFromOffset: ctx.receivedContiguousBytes))
            }

        case .fileTransferVerified(let transferID, let sha256Hex):
            completeOutboundTransferSuccess(transferID: transferID, verifiedSHA256Hex: sha256Hex)

        case .fileTransferIntegrityFailure(let transferID, let expected, let actual):
            completeOutboundTransferFailure(
                transferID: transferID,
                error: EncryptedSessionError.fileIntegrityMismatch(expected: expected, actual: actual)
            )

        default:
            lock.lock()
            let cb = onControlMessageReceived
            lock.unlock()
            cb?(env)
        }
    }

    // MARK: - Pipelined Resumable File Transfer Engine

    public func sendFileWithResumablePipeline(
        fileURL: URL,
        transferID: UUID = UUID(),
        takeName: String,
        purpose: FileTransferPurpose = .originalTakeVideoToMac,
        chunkSizeBytes: Int = 262_144, // 256 KB chunks
        windowSizeChunks: Int = 6,      // 6 in-flight chunks sliding window
        overrideReportedSHA256ForTamperTest: String? = nil,
        corruptSingleChunkCRCOnceForTest: Bool = false
    ) async throws -> FileTransferResultMetrics {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let computedSHA256 = try FileIntegrityHasher.sha256Hex(ofFileAt: fileURL)
        let reportedSHA = overrideReportedSHA256ForTamperTest ?? computedSHA256

        let offer = FileTransferOffer(
            transferID: transferID,
            takeName: takeName,
            fileName: fileURL.lastPathComponent,
            purpose: purpose,
            totalBytes: totalBytes,
            sha256Hex: reportedSHA,
            chunkSizeBytes: max(16_384, chunkSizeBytes)
        )

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let ctx = OutboundTransferContext(
                    offer: offer,
                    sourceFileURL: fileURL,
                    chunkSizeBytes: offer.chunkSizeBytes,
                    windowSizeChunks: windowSizeChunks,
                    corruptSingleChunkCRCOnce: corruptSingleChunkCRCOnceForTest,
                    completion: { result in
                        continuation.resume(with: result)
                    }
                )
                self.lock.lock()
                self.outboundTransfers[transferID] = ctx
                let session = self.activeSessionValue
                self.lock.unlock()

                if let session {
                    session.sendControl(.fileTransferOffer(offer))
                } else {
                    ctx.isPausedWaitingReconnect = true
                }
            }
        }
    }

    private func resumeInterruptedTransfersOnSessionReady(session: EncryptedPeerSession) {
        lock.lock()
        let pausedOutbound = Array(outboundTransfers.values)
        lock.unlock()

        for ctx in pausedOutbound {
            ctx.isPausedWaitingReconnect = false
            ctx.inFlightChunks = 0
            ctx.sentCompletionFrame = false
            ctx.resumeCount += 1
            session.sendControl(.fileTransferOffer(ctx.offer))
        }

        // Also check IncompleteTakesJournal for receiver-initiated retryable entries
        let retryable = incompleteJournal.retryableEntries(forPeerDeviceID: session.sessionKeys.peerDeviceID)
        for item in retryable {
            incompleteJournal.markRetrying(id: item.id)
            session.sendControl(.resumeTransferRequest(ResumeTransferRequest(transferID: item.id, fromOffset: item.transferredBytes)))
        }
    }

    private func handleFileTransferOffer(_ offer: FileTransferOffer, from session: EncryptedPeerSession) {
        try? FileManager.default.createDirectory(at: destinationDirectoryURL, withIntermediateDirectories: true)
        let safeName = RecordingSaveOptions.sanitizeFileNamePrefix(offer.fileName)
        let finalURL = destinationDirectoryURL.appendingPathComponent(safeName)
        let partialURL = destinationDirectoryURL.appendingPathComponent("\(offer.transferID.uuidString).part")

        var resumeOffset: Int64 = 0
        if FileManager.default.fileExists(atPath: partialURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: partialURL.path),
           let existingBytes = (attrs[.size] as? NSNumber)?.int64Value,
           existingBytes > 0,
           existingBytes <= offer.totalBytes {
            resumeOffset = existingBytes
        } else {
            FileManager.default.createFile(atPath: partialURL.path, contents: nil)
            resumeOffset = 0
        }

        let inboundCtx = InboundTransferContext(
            offer: offer,
            partialFileURL: partialURL,
            finalFileURL: finalURL,
            receivedContiguousBytes: resumeOffset
        )

        lock.lock()
        if let prev = inboundTransfers[offer.transferID] {
            inboundCtx.rejectedCorruptChunks = prev.rejectedCorruptChunks
        }
        inboundTransfers[offer.transferID] = inboundCtx
        lock.unlock()

        // Record / update persistent IncompleteTakesJournal immediately!
        let journalEntry = IncompleteTakeEntry(
            id: offer.transferID,
            takeName: offer.takeName,
            sourceDeviceID: session.sessionKeys.peerDeviceID,
            destination: .macFolder,
            localPartialVideoPath: partialURL.path,
            expectedBytes: offer.totalBytes,
            transferredBytes: resumeOffset,
            expectedSHA256Hex: offer.sha256Hex,
            status: resumeOffset > 0 ? .retrying : .interrupted
        )
        incompleteJournal.upsert(journalEntry)

        session.sendControl(.fileTransferAccept(transferID: offer.transferID, resumeFromOffset: resumeOffset))
    }

    private func handleFileTransferAccept(
        transferID: UUID,
        resumeFromOffset: Int64,
        over session: EncryptedPeerSession
    ) {
        lock.lock()
        guard let ctx = outboundTransfers[transferID] else {
            lock.unlock()
            return
        }
        ctx.isPausedWaitingReconnect = false
        ctx.highestAckedOffset = max(0, min(resumeFromOffset, ctx.offer.totalBytes))
        ctx.nextSendOffset = ctx.highestAckedOffset
        ctx.inFlightChunks = 0
        ctx.sentCompletionFrame = false
        ctx.nextChunkIndex = UInt32(ctx.nextSendOffset / Int64(max(1, ctx.chunkSizeBytes)))
        lock.unlock()

        pumpSlidingWindowChunks(for: ctx, over: session)
    }

    private func handleFileChunkWindowAck(
        transferID: UUID,
        highestOffset: Int64,
        over session: EncryptedPeerSession
    ) {
        lock.lock()
        guard let ctx = outboundTransfers[transferID] else {
            lock.unlock()
            return
        }
        if highestOffset > ctx.highestAckedOffset {
            ctx.highestAckedOffset = highestOffset
        }
        ctx.inFlightChunks = max(0, ctx.inFlightChunks - 1)
        lock.unlock()

        pumpSlidingWindowChunks(for: ctx, over: session)
    }

    private func handleFileChunkCorruptReject(
        transferID: UUID,
        resumeFromOffset: Int64,
        over session: EncryptedPeerSession
    ) {
        lock.lock()
        guard let ctx = outboundTransfers[transferID] else {
            lock.unlock()
            return
        }
        ctx.corruptChunkRejectionsSeen += 1
        ctx.highestAckedOffset = max(0, resumeFromOffset)
        ctx.nextSendOffset = ctx.highestAckedOffset
        ctx.inFlightChunks = 0
        ctx.sentCompletionFrame = false
        ctx.nextChunkIndex = UInt32(ctx.nextSendOffset / Int64(max(1, ctx.chunkSizeBytes)))
        lock.unlock()

        pumpSlidingWindowChunks(for: ctx, over: session)
    }

    private func pumpSlidingWindowChunks(for ctx: OutboundTransferContext, over session: EncryptedPeerSession) {
        queue.async { [weak self] in
            guard let self else { return }
            if session.isClosed { return }

            self.lock.lock()
            if ctx.isPausedWaitingReconnect {
                self.lock.unlock()
                return
            }

            if ctx.highestAckedOffset >= ctx.offer.totalBytes {
                if !ctx.sentCompletionFrame {
                    ctx.sentCompletionFrame = true
                    self.lock.unlock()
                    session.sendFileTransferComplete(
                        FileTransferCompleteFrame(
                            transferID: ctx.offer.transferID,
                            totalBytes: ctx.offer.totalBytes,
                            sha256Hex: ctx.offer.sha256Hex
                        )
                    )
                } else {
                    self.lock.unlock()
                }
                return
            }

            guard let handle = try? FileHandle(forReadingFrom: ctx.sourceFileURL) else {
                self.lock.unlock()
                self.completeOutboundTransferFailure(transferID: ctx.offer.transferID, error: EncryptedSessionError.fileReadFailure)
                return
            }
            defer { try? handle.close() }

            var framesToSend: [FileChunkFrame] = []
            while ctx.inFlightChunks < ctx.windowSizeChunks && ctx.nextSendOffset < ctx.offer.totalBytes {
                let offset = ctx.nextSendOffset
                let remaining = Int(min(Int64(ctx.chunkSizeBytes), ctx.offer.totalBytes - offset))
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    guard let bytes = try handle.read(upToCount: remaining), !bytes.isEmpty else {
                        break
                    }
                    var crc = FileIntegrityHasher.crc32(bytes)
                    if ctx.corruptSingleChunkCRCOnce {
                        ctx.corruptSingleChunkCRCOnce = false
                        crc ^= 0xDEAD_BEEF
                    }
                    let frame = FileChunkFrame(
                        transferID: ctx.offer.transferID,
                        chunkIndex: ctx.nextChunkIndex,
                        offset: offset,
                        chunkCRC32: crc,
                        chunkBytes: bytes
                    )
                    ctx.nextSendOffset += Int64(bytes.count)
                    ctx.nextChunkIndex &+= 1
                    ctx.inFlightChunks += 1
                    ctx.totalPayloadBytesSent += Int64(bytes.count)
                    framesToSend.append(frame)
                } catch {
                    break
                }
            }
            self.lock.unlock()

            for frame in framesToSend {
                session.sendFileChunk(frame)
            }
        }
    }

    private func handleInboundFileChunk(_ chunk: FileChunkFrame, from session: EncryptedPeerSession) {
        lock.lock()
        guard let ctx = inboundTransfers[chunk.transferID] else {
            lock.unlock()
            return
        }
        let expectedOffset = ctx.receivedContiguousBytes
        let awaitingRewind = ctx.awaitingRewindToOffset
        lock.unlock()

        // Verify per-chunk IEEE CRC32 integrity
        let actualCRC = FileIntegrityHasher.crc32(chunk.chunkBytes)
        guard actualCRC == chunk.chunkCRC32 else {
            var shouldSendReject = false
            lock.lock()
            ctx.rejectedCorruptChunks += 1
            let resumeOffset = ctx.receivedContiguousBytes
            if ctx.awaitingRewindToOffset != resumeOffset {
                ctx.awaitingRewindToOffset = resumeOffset
                shouldSendReject = true
            }
            lock.unlock()

            if shouldSendReject {
                session.sendControl(
                    .fileChunkCorruptReject(
                        transferID: chunk.transferID,
                        chunkIndex: chunk.chunkIndex,
                        resumeFromOffset: resumeOffset,
                        reason: "Chunk CRC32 mismatch"
                    )
                )
            }
            return
        }

        // Enforce contiguous exact byte offset (coalescing trailing window drops while awaiting rewind)
        guard chunk.offset == expectedOffset else {
            if chunk.offset < expectedOffset {
                session.sendControl(
                    .fileChunkWindowAck(
                        transferID: chunk.transferID,
                        highestContiguousOffset: expectedOffset,
                        ackedChunkIndex: chunk.chunkIndex
                    )
                )
            } else if awaitingRewind != expectedOffset {
                lock.lock()
                ctx.awaitingRewindToOffset = expectedOffset
                lock.unlock()
                session.sendControl(
                    .fileChunkCorruptReject(
                        transferID: chunk.transferID,
                        chunkIndex: chunk.chunkIndex,
                        resumeFromOffset: expectedOffset,
                        reason: "Non-contiguous chunk offset"
                    )
                )
            }
            return
        }

        lock.lock()
        ctx.awaitingRewindToOffset = nil
        lock.unlock()

        do {
            let handle = try FileHandle(forUpdating: ctx.partialFileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(expectedOffset))
            try handle.write(contentsOf: chunk.chunkBytes)

            let newOffset = expectedOffset + Int64(chunk.chunkBytes.count)
            lock.lock()
            ctx.receivedContiguousBytes = newOffset
            lock.unlock()

            incompleteJournal.updateTransferProgress(
                id: chunk.transferID,
                transferredBytes: newOffset,
                expectedBytes: ctx.offer.totalBytes,
                localPartialVideoPath: ctx.partialFileURL.path
            )

            session.sendControl(
                .fileChunkWindowAck(
                    transferID: chunk.transferID,
                    highestContiguousOffset: newOffset,
                    ackedChunkIndex: chunk.chunkIndex
                )
            )
        } catch {
            incompleteJournal.markFailed(id: chunk.transferID, reason: error.localizedDescription)
        }
    }

    private func handleInboundFileComplete(_ complete: FileTransferCompleteFrame, from session: EncryptedPeerSession) {
        lock.lock()
        guard let ctx = inboundTransfers[complete.transferID] else {
            lock.unlock()
            return
        }
        let receivedBytes = ctx.receivedContiguousBytes
        lock.unlock()

        guard receivedBytes == complete.totalBytes else {
            session.sendControl(
                .fileChunkCorruptReject(
                    transferID: complete.transferID,
                    chunkIndex: 0,
                    resumeFromOffset: receivedBytes,
                    reason: "Incomplete byte count before finalize"
                )
            )
            return
        }

        do {
            let actualSHA = try FileIntegrityHasher.sha256Hex(ofFileAt: ctx.partialFileURL).lowercased()
            let expectedSHA = complete.sha256Hex.lowercased()

            guard actualSHA == expectedSHA else {
                // Full-file SHA-256 verification failed: reject corrupt file!
                try? FileManager.default.removeItem(at: ctx.partialFileURL)
                lock.lock()
                inboundTransfers.removeValue(forKey: complete.transferID)
                lock.unlock()
                incompleteJournal.markFailed(id: complete.transferID, reason: "SHA-256 mismatch")
                session.sendControl(
                    .fileTransferIntegrityFailure(
                        transferID: complete.transferID,
                        expectedSHA256: expectedSHA,
                        actualSHA256: actualSHA
                    )
                )
                return
            }

            if FileManager.default.fileExists(atPath: ctx.finalFileURL.path) {
                try? FileManager.default.removeItem(at: ctx.finalFileURL)
            }
            try FileManager.default.moveItem(at: ctx.partialFileURL, to: ctx.finalFileURL)

            lock.lock()
            inboundTransfers.removeValue(forKey: complete.transferID)
            let cb = onCompletedFileReceived
            lock.unlock()

            incompleteJournal.markCompletedAndRemove(id: complete.transferID)
            session.sendControl(.fileTransferVerified(transferID: complete.transferID, sha256Hex: actualSHA))
            cb?(ctx.offer, ctx.finalFileURL, actualSHA)
        } catch {
            incompleteJournal.markFailed(id: complete.transferID, reason: error.localizedDescription)
        }
    }

    private func completeOutboundTransferSuccess(transferID: UUID, verifiedSHA256Hex: String) {
        lock.lock()
        guard let ctx = outboundTransfers.removeValue(forKey: transferID) else {
            lock.unlock()
            return
        }
        let metrics = FileTransferResultMetrics(
            transferID: transferID,
            outputFileURL: ctx.sourceFileURL,
            verifiedSHA256Hex: verifiedSHA256Hex,
            totalFileBytes: ctx.offer.totalBytes,
            totalPayloadBytesTransmittedOverWire: ctx.totalPayloadBytesSent,
            resumeCount: ctx.resumeCount,
            rejectedCorruptChunks: ctx.corruptChunkRejectionsSeen
        )
        let completion = ctx.completion
        ctx.completion = nil
        lock.unlock()

        completion?(.success(metrics))
    }

    private func completeOutboundTransferFailure(transferID: UUID, error: Error) {
        lock.lock()
        guard let ctx = outboundTransfers.removeValue(forKey: transferID) else {
            lock.unlock()
            return
        }
        let completion = ctx.completion
        ctx.completion = nil
        lock.unlock()

        completion?(.failure(error))
    }

    private func updateStatus(_ newStatus: ConnectionStatus) {
        lock.lock()
        statusValue = newStatus
        let cb = onConnectionStatusChanged
        lock.unlock()
        cb?(newStatus)
    }
}

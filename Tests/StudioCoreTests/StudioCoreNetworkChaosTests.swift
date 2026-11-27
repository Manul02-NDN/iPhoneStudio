import XCTest
import Network
@testable import StudioCore

final class StudioCoreNetworkChaosTests: XCTestCase {

    // MARK: - 1. Clock Sync Chaos Test (±35 ms Asymmetric Wi-Fi Jitter + +45.0 ppm Crystal Drift)

    func testClockSyncAchievesSubMillisecondOffsetAndAccurateDriftUnder35msAsymmetricJitter() {
        let engine = ClockSyncEngine(slidingWindowSize: 160, keepBottomPercentile: 0.15)
        let trueInitialOffsetSeconds = 18.420_000
        let trueDriftPPM = 45.0 // +45.0 microseconds per second crystal skew!
        let baseOneWaySeconds = 0.0020 // 2.0 ms clean RF propagation

        var state: UInt64 = 0x8765_4321_FEDC_BA98
        func nextUnit() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) * (1.0 / 9007199254740992.0)
        }

        // Simulate 160 Cristian probes over 40.0 seconds (every 0.25s)
        // 78% of probes suffer harsh asymmetric CSMA/CA Wi-Fi queueing spikes up to +35 ms on uplink or downlink!
        let totalProbes = 160
        var finalLocalTime = 0.0

        for i in 0..<totalProbes {
            let t1 = 100.0 + Double(i) * 0.25
            finalLocalTime = t1

            let isCongestedSpike = (i % 5 != 0) && (nextUnit() < 0.80)
            let uplinkExtra: Double
            let downlinkExtra: Double
            if isCongestedSpike {
                if nextUnit() < 0.5 {
                    // Heavy uplink Wi-Fi contention spike (+12 ms ... +35 ms), clean downlink
                    uplinkExtra = 0.012 + nextUnit() * 0.023
                    downlinkExtra = nextUnit() * 0.002
                } else {
                    // Clean uplink, heavy downlink Wi-Fi contention spike (+12 ms ... +35 ms)
                    uplinkExtra = nextUnit() * 0.002
                    downlinkExtra = 0.012 + nextUnit() * 0.023
                }
            } else {
                // Clean low-contention airtime slot (< 0.25 ms symmetric micro-variance)
                uplinkExtra = nextUnit() * 0.00025
                downlinkExtra = nextUnit() * 0.00025
            }

            let arrivalAtServerLocalRef = t1 + baseOneWaySeconds + uplinkExtra
            let trueOffsetAtArrival = trueInitialOffsetSeconds + (trueDriftPPM * 1e-6) * (arrivalAtServerLocalRef - 100.0)
            let t2Server = arrivalAtServerLocalRef + trueOffsetAtArrival
            let serverTurnaround = 0.00015
            let t3Server = t2Server + serverTurnaround
            let t4Local = arrivalAtServerLocalRef + serverTurnaround + baseOneWaySeconds + downlinkExtra

            let ping = engine.makePing(at: t1)
            let pong = ClockSyncPong(
                probeID: ping.probeID,
                t1ClientSendSeconds: t1,
                t2ServerRecvSeconds: t2Server,
                t3ServerSendSeconds: t3Server
            )
            _ = engine.ingestPong(pong, t4ClientRecvSeconds: t4Local)
        }

        let trueOffsetAtEnd = trueInitialOffsetSeconds + (trueDriftPPM * 1e-6) * (finalLocalTime - 100.0)
        let estimatedOffsetAtEnd = engine.estimatedOffsetSeconds(at: finalLocalTime)
        let offsetErrorMilliseconds = abs(estimatedOffsetAtEnd - trueOffsetAtEnd) * 1000.0
        let estimatedDrift = engine.driftPPM

        XCTAssertLessThan(
            offsetErrorMilliseconds,
            1.0,
            "Clock offset error (\(offsetErrorMilliseconds) ms) MUST be < 1.0 ms even under ±35 ms asymmetric Wi-Fi jitter!"
        )
        XCTAssertEqual(
            estimatedDrift,
            trueDriftPPM,
            accuracy: 3.5,
            "Estimated crystal drift (\(estimatedDrift) ppm) must accurately track +45.0 ppm!"
        )
    }

    // MARK: - 2. Bonjour Discovery Loopback, Dynamic Display Name Update & Wired Priority

    func testBonjourDiscoveryDisplayNameUpdateAndWiredRoutePriority() async throws {
        // Verify wired Ethernet / USB bridge routes outrank Wi-Fi
        let wifiRoute = DiscoveredPeerRoute(
            endpoint: .hostPort(host: "192.168.1.50", port: 9100),
            interfaceCategory: .wifi
        )
        let wiredRoute = DiscoveredPeerRoute(
            endpoint: .hostPort(host: "169.254.10.2", port: 9100),
            interfaceCategory: .wiredEthernetOrBridge
        )
        let peerModel = DiscoveredStudioPeer(
            metadata: BonjourPeerTXTMetadata(deviceID: "ios-wired-1", displayName: "Wired iPhone"),
            serviceName: "Wired iPhone",
            routes: [wifiRoute, wiredRoute]
        )
        XCTAssertTrue(peerModel.hasWiredRoute)
        XCTAssertTrue(peerModel.hasWiFiRoute)
        XCTAssertEqual(peerModel.preferredEndpoint, wiredRoute.endpoint, "Wired route must always take priority over Wi-Fi")

        // Live Bonjour Advertiser + Browser loopback test
        let uniqueDeviceID = "ios-bonjour-\(UUID().uuidString.prefix(8))"
        let initialName = "StudioCamInit"
        let updatedName = "PashaCamRenamed"

        let advertiser = BonjourAdvertiserService(deviceID: uniqueDeviceID, displayName: initialName)
        let browser = BonjourDiscoveryService()
        defer {
            browser.stop()
            advertiser.stop()
        }

        let initialFoundExp = expectation(description: "Discovered initial Bonjour service")
        initialFoundExp.assertForOverFulfill = false
        let renamedFoundExp = expectation(description: "Observed live Bonjour display name update")
        renamedFoundExp.assertForOverFulfill = false

        final class FlagBox: @unchecked Sendable {
            var sawInitial = false
            var sawRenamed = false
        }
        let flags = FlagBox()

        browser.onPeersChanged = { peers in
            guard let match = peers.first(where: { $0.id == uniqueDeviceID }) else { return }
            if match.displayName == initialName && !flags.sawInitial {
                flags.sawInitial = true
                initialFoundExp.fulfill()
            } else if match.displayName == updatedName && !flags.sawRenamed {
                flags.sawRenamed = true
                renamedFoundExp.fulfill()
            }
        }

        browser.start()
        try advertiser.start()

        await fulfillment(of: [initialFoundExp], timeout: 6.0)
        advertiser.updateDisplayName(updatedName)
        await fulfillment(of: [renamedFoundExp], timeout: 6.0)
    }

    // MARK: - 3. 6-Digit PIN Pairing, Wrong-PIN Rejection, iPhone Disconnect, Manual Reconnect & Unpair

    func testSixDigitPINPairingLifecycleDisconnectReconnectAndUnpairRevocation() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("PairingTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let iosDir = baseDir.appendingPathComponent("ios", isDirectory: true)
        let macDir = baseDir.appendingPathComponent("mac", isDirectory: true)

        let iosNode = StudioPeerNode(
            deviceID: "iphone-device-001",
            displayName: "Pasha iPhone",
            trustStore: PairingTrustStore(directoryURL: iosDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Inbox")
        )
        let macNode = StudioPeerNode(
            deviceID: "mac-studio-001",
            displayName: "Pasha Mac",
            trustStore: PairingTrustStore(directoryURL: macDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir.appendingPathComponent("Inbox")
        )
        defer {
            macNode.stopAll()
            iosNode.stopAll()
        }

        let serverPIN = iosNode.generateFreshServerPIN()
        XCTAssertEqual(serverPIN.count, 6)
        let port = try await iosNode.startListening()

        // 1. Wrong PIN must be deterministically rejected!
        let wrongPIN = (serverPIN == "000000") ? "999999" : "000000"
        do {
            try await macNode.connectWithPIN(
                host: "127.0.0.1",
                port: port,
                expectedPeerDeviceID: iosNode.deviceID,
                sixDigitPIN: wrongPIN
            )
            XCTFail("Wrong 6-digit PIN should never succeed!")
        } catch {
            XCTAssertFalse(macNode.trustStore.isTrusted(deviceID: iosNode.deviceID))
            XCTAssertFalse(iosNode.trustStore.isTrusted(deviceID: macNode.deviceID))
        }

        // 2. Correct 6-digit PIN succeeds and establishes mutual trust + AES-256-GCM control channel!
        let controlReceivedOnMac = expectation(description: "Encrypted control message received on Mac")
        let lanvidNegotiationReceivedOnMac = expectation(description: "Encrypted LANVid session negotiation received on Mac")
        macNode.onControlMessageReceived = { env in
            if case .updatePreviewPreset(let preset) = env, preset == .p2160_4K {
                controlReceivedOnMac.fulfill()
            } else if case .negotiateLANVidSession(let neg) = env, neg.receiverUDPPort == 5000, neg.adaptiveWiFiJitter {
                lanvidNegotiationReceivedOnMac.fulfill()
            }
        }

        try await macNode.connectWithPIN(
            host: "127.0.0.1",
            port: port,
            expectedPeerDeviceID: iosNode.deviceID,
            sixDigitPIN: serverPIN
        )
        XCTAssertTrue(macNode.trustStore.isTrusted(deviceID: iosNode.deviceID))
        XCTAssertTrue(iosNode.trustStore.isTrusted(deviceID: macNode.deviceID))
        XCTAssertEqual(macNode.activeSession?.sessionKeys.lanvidSaltBytes.count, 16)
        XCTAssertEqual(
            macNode.activeSession?.sessionKeys.lanvidSaltBytes,
            iosNode.activeSession?.sessionKeys.lanvidSaltBytes
        )

        iosNode.activeSession?.sendControl(.updatePreviewPreset(.p2160_4K))
        iosNode.activeSession?.sendControl(
            .negotiateLANVidSession(
                LANVidSessionNegotiation(
                    receiverUDPPort: 5000,
                    preset: .p1080Detailed,
                    codec: .hevc,
                    candidateHosts: ["127.0.0.1"],
                    adaptiveWiFiJitter: true
                )
            )
        )
        await fulfillment(of: [controlReceivedOnMac, lanvidNegotiationReceivedOnMac], timeout: 3.0)

        // 3. Disconnect initiated directly from iPhone must cleanly disconnect and NOT auto-reconnect until manual reconnect!
        let macDisconnectedExp = expectation(description: "Mac observed user-initiated disconnect from iPhone")
        macDisconnectedExp.assertForOverFulfill = false
        macNode.onConnectionStatusChanged = { st in
            if st == .disconnected {
                macDisconnectedExp.fulfill()
            }
        }
        iosNode.disconnectInitiatedByUser(reason: "Disconnected on iPhone")
        await fulfillment(of: [macDisconnectedExp], timeout: 3.0)

        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(macNode.status, .disconnected, "Must stay disconnected after user-initiated disconnect")

        // 4. Manual Reconnect restores trusted encrypted session WITHOUT needing a new PIN!
        try await macNode.manualReconnect()
        XCTAssertEqual(macNode.status, .connected(peerDeviceID: iosNode.deviceID, peerDisplayName: iosNode.displayName))

        // 5. Reset Pairing / Unpair revokes trust on both sides; subsequent trusted reconnect MUST fail!
        macNode.resetPairingAndUnpair(peerDeviceID: iosNode.deviceID)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertFalse(macNode.trustStore.isTrusted(deviceID: iosNode.deviceID))
        XCTAssertFalse(iosNode.trustStore.isTrusted(deviceID: macNode.deviceID))

        // Even if Mac tried with a stale secret, server has revoked trust!
        macNode.trustStore.saveTrustedPeer(
            TrustedPeerRecord(peerDeviceID: iosNode.deviceID, peerDisplayName: "Stale", sharedSecretData: Data(repeating: 0x11, count: 32))
        )
        do {
            try await macNode.connectTrustedPeer(host: "127.0.0.1", port: port, peerDeviceID: iosNode.deviceID)
            XCTFail("Expected untrusted rejection after unpair")
        } catch {
            // Expected deterministic rejection
        }
    }

    // MARK: - 4. Live Audio Stream (0x04) + Adaptive Jitter Buffer & Wi-Fi Burst PLC

    func testEncryptedLiveAudioStreamAndJitterBufferBurstLossConcealment() async throws {
        let jitterBuffer = AdaptiveAudioJitterBuffer(sampleRate: 48_000, framesPerPacket: 480, channels: 1)

        // Push 30 packets (300 ms of 440 Hz sine), reorder packets 5 & 6, and drop burst [12, 13, 14]!
        var generated: [LiveAudioPacketFrame] = []
        for seq in 0..<30 {
            var samples = [Float](repeating: 0, count: 480)
            for s in 0..<480 {
                let globalSample = seq * 480 + s
                let phase = 2.0 * Double.pi * 440.0 * (Double(globalSample) / 48_000.0)
                samples[s] = Float(0.6 * sin(phase))
            }
            generated.append(
                LiveAudioPacketFrame(
                    sequenceNumber: UInt32(seq),
                    captureTimestampSeconds: Double(seq) * 0.010,
                    sampleRate: 48_000,
                    channelCount: 1,
                    interleavedSamples: samples
                )
            )
        }

        // Swap seq 5 & 6 to simulate Wi-Fi reordering, and drop [12, 13, 14]
        var arrivalOrder = Array(0..<30)
        arrivalOrder.swapAt(5, 6)
        arrivalOrder.removeAll(where: { $0 == 12 || $0 == 13 || $0 == 14 })

        for (step, seqIdx) in arrivalOrder.enumerated() {
            jitterBuffer.push(generated[seqIdx], arrivalLocalSeconds: Double(step) * 0.010)
        }

        var renderedAll: [Float] = []
        for _ in 0..<26 {
            let out = jitterBuffer.popNextFrame()
            XCTAssertEqual(out.count, 480)
            XCTAssertFalse(out.contains(where: { $0.isNaN || $0.isInfinite }))
            renderedAll.append(contentsOf: out)
        }

        XCTAssertEqual(jitterBuffer.concealedPacketCount, 3, "Must conceal the exact 3 dropped burst packets")
        XCTAssertGreaterThanOrEqual(jitterBuffer.reorderedPacketCount, 1, "Must detect and reorder out-of-order audio packet")

        // Verify concealed region has non-zero smooth continuation energy and no full-scale click spikes
        let concealedSlice = renderedAll[(12 * 480)..<(15 * 480)]
        let concealedRMS = sqrt(concealedSlice.reduce(Float(0)) { $0 + $1 * $1 } / Float(concealedSlice.count))
        XCTAssertGreaterThan(concealedRMS, 0.05, "PLC must smoothly extrapolate waveform energy rather than hard-muting")
        XCTAssertLessThan(concealedSlice.map(abs).max() ?? 0, 1.0)
    }

    // MARK: - 5. Brutal Multi-MB Encrypted File Transfer Chaos Test (3 Socket Kills + Corrupt Bytes + Exact Resume + SHA-256)

    func testMultiMegabyteEncryptedTransferSurvivesThreeSocketKillsAndCiphertextAndCRCCorruptionWithExactResume() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("TransferChaos_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let iosDir = baseDir.appendingPathComponent("ios", isDirectory: true)
        let macDir = baseDir.appendingPathComponent("mac", isDirectory: true)
        try FileManager.default.createDirectory(at: iosDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macDir, withIntermediateDirectories: true)

        // Generate a realistic 6.0 MB deterministic pseudo-random video file (24 chunks * 256 KB)
        let totalFileBytes = 24 * 262_144 // 6,291,456 bytes (6.0 MB)
        var fileBytes = [UInt8](repeating: 0, count: totalFileBytes)
        var prng: UInt64 = 0xF00D_BAAD_1234_5678
        for idx in stride(from: 0, to: totalFileBytes, by: 8) {
            prng = prng &* 6364136223846793005 &+ 1442695040888963407
            withUnsafeBytes(of: prng) { raw in
                for b in 0..<8 where idx + b < totalFileBytes {
                    fileBytes[idx + b] = raw[b]
                }
            }
        }
        let sourceVideoURL = iosDir.appendingPathComponent("Original4KTake.mov")
        try Data(fileBytes).write(to: sourceVideoURL)
        let expectedSHA256 = try FileIntegrityHasher.sha256Hex(ofFileAt: sourceVideoURL)

        let macJournal = IncompleteTakesJournal(directoryURL: macDir)
        let iosNode = StudioPeerNode(
            deviceID: "iphone-sender",
            displayName: "Studio iPhone",
            trustStore: PairingTrustStore(directoryURL: iosDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Received"),
            heartbeatIntervalSeconds: 0.25,
            deadPeerTimeoutSeconds: 0.75,
            reconnectDelaySeconds: 0.12
        )
        let macNode = StudioPeerNode(
            deviceID: "mac-receiver",
            displayName: "Studio Mac",
            trustStore: PairingTrustStore(directoryURL: macDir),
            incompleteJournal: macJournal,
            destinationDirectoryURL: macDir.appendingPathComponent("Received"),
            heartbeatIntervalSeconds: 0.25,
            deadPeerTimeoutSeconds: 0.75,
            reconnectDelaySeconds: 0.12
        )
        defer {
            iosNode.stopAll()
            macNode.stopAll()
        }

        let macPort = try await macNode.startListening()
        let pin = macNode.generateFreshServerPIN()
        try await iosNode.connectWithPIN(
            host: "127.0.0.1",
            port: macPort,
            expectedPeerDeviceID: macNode.deviceID,
            sixDigitPIN: pin
        )

        let transferID = UUID()
        let receivedFileExp = expectation(description: "Final 6MB file assembled and SHA-256 verified on Mac")
        final class VerifiedBox: @unchecked Sendable {
            var finalURL: URL?
            var finalSHA: String?
        }
        let verifiedBox = VerifiedBox()

        macNode.onCompletedFileReceived = { _, url, sha in
            verifiedBox.finalURL = url
            verifiedBox.finalSHA = sha
            receivedFileExp.fulfill()
        }

        // Launch asynchronous chaos saboteur task that monitors `macJournal` progress and:
        // - Kill #1 at >= 15% progress: severs TCP socket brutally!
        // - Kill #2 at >= 45% progress: severs TCP socket a 2nd time!
        // - Kill #3 at >= 70% progress: injects an AES-256-GCM wire ciphertext bit-flip, causing GCM auth failure + 3rd reconnect!
        // Plus `corruptSingleChunkCRCOnceForTest: true` injects a chunk-level CRC32 corruption!
        let saboteurTask = Task {
            var killsDone = 0
            while killsDone < 3 && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000) // poll every 15 ms
                guard let entry = macJournal.entry(forID: transferID) else { continue }
                let progress = entry.progressFraction

                if killsDone == 0 && progress >= 0.12 {
                    killsDone = 1
                    iosNode.activeSession?.forceKillSocketImmediatelyForTest()
                } else if killsDone == 1 && progress >= 0.40 && iosNode.activeSession != nil {
                    killsDone = 2
                    macNode.activeSession?.forceKillSocketImmediatelyForTest()
                } else if killsDone == 2 && progress >= 0.65, let active = iosNode.activeSession {
                    killsDone = 3
                    // Inject raw wire AES-256-GCM ciphertext tamper!
                    active.armNextOutboundCiphertextBitFlipForTest()
                }
            }
        }

        let metrics = try await iosNode.sendFileWithResumablePipeline(
            fileURL: sourceVideoURL,
            transferID: transferID,
            takeName: "Chaos4KTake",
            chunkSizeBytes: 262_144,
            windowSizeChunks: 4,
            corruptSingleChunkCRCOnceForTest: true
        )
        saboteurTask.cancel()

        await fulfillment(of: [receivedFileExp], timeout: 15.0)

        // Assertions:
        XCTAssertEqual(metrics.verifiedSHA256Hex, expectedSHA256)
        XCTAssertEqual(verifiedBox.finalSHA, expectedSHA256)
        let finalDiskURL = try XCTUnwrap(verifiedBox.finalURL)
        let onDiskSHA = try FileIntegrityHasher.sha256Hex(ofFileAt: finalDiskURL)
        XCTAssertEqual(onDiskSHA, expectedSHA256, "Final reassembled file on Mac MUST match SHA-256 100%!")

        XCTAssertGreaterThanOrEqual(
            metrics.resumeCount,
            3,
            "Must have survived and resumed across all 3 mid-stream disconnects/tamper kills!"
        )
        XCTAssertGreaterThanOrEqual(
            metrics.rejectedCorruptChunks,
            1,
            "Receiver must have caught and rejected the CRC-corrupted chunk!"
        )
        // Verify exact byte-offset resume efficiency: if transfer restarted from 0 on each of 3+ resumes,
        // total bytes sent would exceed > 2.2x file size (~14+ MB). With byte-offset resume, overhead is minimal (only in-flight window at kill moments)!
        XCTAssertLessThan(
            metrics.totalPayloadBytesTransmittedOverWire,
            Int64(Double(totalFileBytes) * 1.65),
            "Byte-offset resume must NOT re-send already verified chunks from 0!"
        )
        XCTAssertNil(macJournal.entry(forID: transferID), "Completed take must be removed from IncompleteTakesJournal")

        // Bonus check: verify full-file SHA-256 mismatch is deterministically rejected!
        let smallBadURL = iosDir.appendingPathComponent("TamperedDigest.mov")
        try Data(repeating: 0x3C, count: 131_072).write(to: smallBadURL)
        let bogusSHA = String(repeating: "0", count: 64)
        do {
            _ = try await iosNode.sendFileWithResumablePipeline(
                fileURL: smallBadURL,
                takeName: "BadDigestTake",
                overrideReportedSHA256ForTamperTest: bogusSHA
            )
            XCTFail("Mismatched full-file SHA-256 must fail!")
        } catch let err as EncryptedSessionError {
            if case .fileIntegrityMismatch = err {
                // Expected deterministic rejection!
            } else {
                XCTFail("Unexpected error \(err)")
            }
        }
    }

    // MARK: - 6. Bonjour NWEndpoint <-> StudioPeerNode Bridge & Remote IP Extraction

    func testBonjourServiceEndpointDirectPeerNodeBridgeAndRemoteHostResolution() async throws {
        // Unit check IPv4-mapped IPv6 stripping (`::ffff:192.168.1.42` -> `192.168.1.42`)
        var mappedBytes = Data(repeating: 0x00, count: 10)
        mappedBytes.append(contentsOf: [0xFF, 0xFF, 192, 168, 1, 42])
        if let mappedV6 = IPv6Address(mappedBytes) {
            let extracted = EncryptedPeerSession.extractHostString(
                from: .hostPort(host: .ipv6(mappedV6), port: 9000)
            )
            XCTAssertEqual(extracted, "192.168.1.42")
        }

        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("BonjourBridge_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let iosDir = baseDir.appendingPathComponent("ios", isDirectory: true)
        let macDir = baseDir.appendingPathComponent("mac", isDirectory: true)

        let uniqueDeviceID = "iphone-bridge-\(UUID().uuidString.prefix(8))"
        let iosNode = StudioPeerNode(
            deviceID: uniqueDeviceID,
            displayName: "Bridge iPhone",
            trustStore: PairingTrustStore(directoryURL: iosDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Inbox"),
            reconnectDelaySeconds: 0.12
        )
        let macNode = StudioPeerNode(
            deviceID: "mac-bridge-\(UUID().uuidString.prefix(8))",
            displayName: "Bridge Mac",
            trustStore: PairingTrustStore(directoryURL: macDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir.appendingPathComponent("Inbox"),
            reconnectDelaySeconds: 0.12
        )

        let advertiser = BonjourAdvertiserService(deviceID: uniqueDeviceID, displayName: "Bridge iPhone")
        let browser = BonjourDiscoveryService()
        defer {
            browser.stop()
            advertiser.stop()
            macNode.stopAll()
            iosNode.stopAll()
        }

        // Wire BonjourAdvertiserService directly into StudioPeerNode.acceptIncomingConnection
        advertiser.onIncomingConnection = { conn in
            iosNode.acceptIncomingConnection(conn)
        }

        let discoveredExp = expectation(description: "Discovered Bonjour service endpoint")
        discoveredExp.assertForOverFulfill = false
        final class EndpointBox: @unchecked Sendable {
            let lock = NSLock()
            var endpoint: NWEndpoint?
        }
        let endpointBox = EndpointBox()

        browser.onPeersChanged = { peers in
            guard let peer = peers.first(where: { $0.id == uniqueDeviceID }),
                  let ep = peer.preferredEndpoint else { return }
            let isFirst = endpointBox.lock.withLock { () -> Bool in
                guard endpointBox.endpoint == nil else { return false }
                endpointBox.endpoint = ep
                return true
            }
            if isFirst {
                discoveredExp.fulfill()
            }
        }

        let pinPromptExp = expectation(description: "iPhone received pre-auth PIN prompt request before pairing")
        final class PromptPinBox: @unchecked Sendable {
            let lock = NSLock()
            var displayedPIN: String?
            var requesterName: String?
        }
        let promptPinBox = PromptPinBox()
        iosNode.onPINDisplayRequested = { generatedPIN, clientName in
            promptPinBox.lock.withLock {
                if promptPinBox.displayedPIN == nil {
                    promptPinBox.displayedPIN = generatedPIN
                    promptPinBox.requesterName = clientName
                    pinPromptExp.fulfill()
                }
            }
        }

        browser.start()
        try advertiser.start()

        await fulfillment(of: [discoveredExp], timeout: 6.0)
        let serviceEndpoint = try XCTUnwrap(endpointBox.lock.withLock { endpointBox.endpoint })

        // Trigger 6-digit PIN prompt on iPhone BEFORE user types PIN on Mac!
        XCTAssertNil(iosNode.currentPINOnServer)
        try await macNode.requestRemotePINDisplay(endpoint: serviceEndpoint)
        await fulfillment(of: [pinPromptExp], timeout: 3.0)

        let promptedPIN = try XCTUnwrap(promptPinBox.lock.withLock { promptPinBox.displayedPIN })
        let promptedClientName = try XCTUnwrap(promptPinBox.lock.withLock { promptPinBox.requesterName })
        XCTAssertEqual(promptedPIN.count, 6)
        XCTAssertEqual(promptedClientName, "Bridge Mac")

        // Pair directly over the Bonjour NWEndpoint.service(...) using the prompted PIN!
        try await macNode.connectWithPIN(
            endpoint: serviceEndpoint,
            expectedPeerDeviceID: uniqueDeviceID,
            sixDigitPIN: promptedPIN
        )
        XCTAssertNil(iosNode.currentPINOnServer, "One-time generated PIN must be cleared once pairing completes")
        XCTAssertFalse(macNode.isAutoReconnectSuppressedByUser)
        XCTAssertFalse(iosNode.isAutoReconnectSuppressedByUser)

        XCTAssertEqual(macNode.status, .connected(peerDeviceID: uniqueDeviceID, peerDisplayName: "Bridge iPhone"))
        let macRemoteIP = try XCTUnwrap(macNode.activeRemoteHostAddress, "Mac must resolve concrete remote IP from Bonjour connection")
        let iosRemoteIP = try XCTUnwrap(iosNode.activeRemoteHostAddress, "iPhone must resolve concrete remote IP from accepted Bonjour connection")
        XCTAssertFalse(macRemoteIP.isEmpty)
        XCTAssertFalse(iosRemoteIP.isEmpty)
        XCTAssertFalse(macRemoteIP.lowercased().hasPrefix("::ffff:"))

        // Verify user-initiated disconnect + isAutoReconnectSuppressedByUser + trusted manualReconnect() over stored Bonjour service endpoint!
        let disconnectedExp = expectation(description: "Mac observed disconnect")
        disconnectedExp.assertForOverFulfill = false
        macNode.onConnectionStatusChanged = { st in
            if st == .disconnected {
                disconnectedExp.fulfill()
            }
        }
        iosNode.disconnectInitiatedByUser(reason: "iPhone user tapped Disconnect")
        await fulfillment(of: [disconnectedExp], timeout: 3.0)
        XCTAssertTrue(iosNode.isAutoReconnectSuppressedByUser)
        XCTAssertTrue(macNode.isAutoReconnectSuppressedByUser)

        try await macNode.manualReconnect()
        XCTAssertFalse(macNode.isAutoReconnectSuppressedByUser)
        XCTAssertEqual(macNode.status, .connected(peerDeviceID: uniqueDeviceID, peerDisplayName: "Bridge iPhone"))
        XCTAssertNotNil(macNode.activeRemoteHostAddress)
    }

    // MARK: - 7. Isolated UDP LAN Presence Beacon Discovery & Route Policy Helpers

    func testUDPLanPresenceBeaconDiscoveryAndNetworkRoutePolicy() async throws {
        XCTAssertEqual(BonjourAdvertiserService.defaultUDPBeaconPort, 49821)

        XCTAssertTrue(NetworkRoutePolicy.isPrivateLANIPv4("192.168.50.60"))
        XCTAssertTrue(NetworkRoutePolicy.isPrivateLANIPv4("10.0.1.5"))
        XCTAssertTrue(NetworkRoutePolicy.isPrivateLANIPv4("172.16.0.1"))
        XCTAssertTrue(NetworkRoutePolicy.isPrivateLANIPv4("172.31.255.254"))
        XCTAssertFalse(NetworkRoutePolicy.isPrivateLANIPv4("172.15.255.254"))
        XCTAssertFalse(NetworkRoutePolicy.isPrivateLANIPv4("172.32.0.1"))
        XCTAssertFalse(NetworkRoutePolicy.isPrivateLANIPv4("169.254.10.2"))
        XCTAssertFalse(NetworkRoutePolicy.isPrivateLANIPv4("127.0.0.1"))
        XCTAssertFalse(NetworkRoutePolicy.isPrivateLANIPv4("8.8.8.8"))

        let targets = NetworkRoutePolicy.localIPv4BroadcastTargets()
        for t in targets {
            let lower = t.interfaceName.lowercased()
            XCTAssertFalse(lower.hasPrefix("utun"))
            XCTAssertFalse(lower.hasPrefix("awdl"))
            XCTAssertFalse(t.broadcast.isEmpty)
        }

        let uniqueDeviceID = "ios-udp-\(UUID().uuidString.prefix(8))"
        let advertiser = BonjourAdvertiserService(
            deviceID: uniqueDeviceID,
            displayName: "UDPLanCam",
            pairedMacHint: "mac-hint-77",
            port: 0,
            udpBeaconPort: 0
        )
        try advertiser.start()
        let isolatedUDPPort = try XCTUnwrap(advertiser.boundUDPBeaconPort)
        XCTAssertGreaterThan(isolatedUDPPort, 0)

        let browser = BonjourDiscoveryService(udpBeaconPort: isolatedUDPPort)
        defer {
            browser.stop()
            advertiser.stop()
        }

        let udpPeerExp = expectation(description: "Discovered peer with hostPort IPv4 route via UDP LANPresenceBeaconPacket")
        udpPeerExp.assertForOverFulfill = false
        let renamedExp = expectation(description: "Observed immediate UDP beacon display name update")
        renamedExp.assertForOverFulfill = false

        final class UDPStateBox: @unchecked Sendable {
            let lock = NSLock()
            var sawHostPortPeer = false
            var sawRenamed = false
            var latestPeer: DiscoveredStudioPeer?
        }
        let stateBox = UDPStateBox()

        browser.onPeersChanged = { peers in
            guard let peer = peers.first(where: { $0.id == uniqueDeviceID }) else { return }
            let hasHostPort = peer.allCandidateEndpoints.contains { ep in
                if case .hostPort = ep { return true }
                return false
            }
            guard hasHostPort else { return }

            var fulfillInitial = false
            var fulfillRenamed = false
            stateBox.lock.withLock {
                stateBox.latestPeer = peer
                if !stateBox.sawHostPortPeer && peer.displayName == "UDPLanCam" {
                    stateBox.sawHostPortPeer = true
                    fulfillInitial = true
                }
                if !stateBox.sawRenamed && peer.displayName == "UDPLanCamRenamed" {
                    stateBox.sawRenamed = true
                    fulfillRenamed = true
                }
            }
            if fulfillInitial { udpPeerExp.fulfill() }
            if fulfillRenamed { renamedExp.fulfill() }
        }

        browser.start()
        browser.refreshNow()
        await fulfillment(of: [udpPeerExp], timeout: 4.0)

        let initialPeer = try XCTUnwrap(stateBox.lock.withLock { stateBox.latestPeer })
        XCTAssertEqual(initialPeer.metadata.pairedMacHint, "mac-hint-77")
        XCTAssertFalse(initialPeer.allCandidateEndpoints.isEmpty)

        advertiser.updateDisplayName("UDPLanCamRenamed")
        advertiser.refreshNetworkState()
        await fulfillment(of: [renamedExp], timeout: 4.0)
    }

    // MARK: - 8. Zero-Stuck Client Timeout & Reconnect Endpoint Redirection

    func testClientConnectTimeoutPreventsStuckConnectingAndReconnectRedirectsToLatestEndpoint() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("ZeroStuckReconnect_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let iosDir = baseDir.appendingPathComponent("ios", isDirectory: true)
        let macDir = baseDir.appendingPathComponent("mac", isDirectory: true)

        // 1. Silent TCP listener that never responds to handshake -> proves 3.5s hard timeout prevents stuck `.connecting`!
        let silentListener = try NWListener(using: NetworkRoutePolicy.makeTCPParameters())
        final class HeldConnectionsBox: @unchecked Sendable {
            let lock = NSLock()
            var conns: [NWConnection] = []
        }
        let heldBox = HeldConnectionsBox()
        let silentReadyExp = expectation(description: "Silent listener bound port")
        silentListener.stateUpdateHandler = { st in
            if case .ready = st {
                silentReadyExp.fulfill()
            }
        }
        silentListener.newConnectionHandler = { conn in
            heldBox.lock.withLock { heldBox.conns.append(conn) }
            conn.start(queue: DispatchQueue(label: "com.pashamac.test.silent.conn"))
        }
        silentListener.start(queue: DispatchQueue(label: "com.pashamac.test.silent.listener"))
        await fulfillment(of: [silentReadyExp], timeout: 2.0)
        let silentPort = try XCTUnwrap(silentListener.port?.rawValue)
        defer {
            silentListener.cancel()
            heldBox.lock.withLock {
                for c in heldBox.conns { c.cancel() }
                heldBox.conns.removeAll()
            }
        }

        let macNode = StudioPeerNode(
            deviceID: "mac-zerostuck-01",
            displayName: "ZeroStuck Mac",
            trustStore: PairingTrustStore(directoryURL: macDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: macDir),
            destinationDirectoryURL: macDir.appendingPathComponent("Inbox"),
            heartbeatIntervalSeconds: 0.25,
            deadPeerTimeoutSeconds: 0.80,
            reconnectDelaySeconds: 0.15
        )
        defer { macNode.stopAll() }

        let startTime = Date()
        do {
            try await macNode.connectWithPIN(
                host: "127.0.0.1",
                port: silentPort,
                expectedPeerDeviceID: "silent-ios",
                sixDigitPIN: "123456"
            )
            XCTFail("Expected hard timeout when remote peer stalls during handshake")
        } catch {
            let elapsed = Date().timeIntervalSince(startTime)
            XCTAssertLessThan(elapsed, 4.5, "Connect timeout must trigger within < 4.5s so UI never hangs")
            XCTAssertEqual(macNode.status, .disconnected, "Status MUST reset to .disconnected cleanly after timeout")
        }

        // Clean up silent listener before live failover test
        silentListener.cancel()

        // 2. Live failover via resolveLatestEndpointForPeer (simulating USB unplug -> Wi-Fi IP/port switch)
        let sharedIOSDeviceID = "ios-switchover-01"
        let iosTrustStore = PairingTrustStore(directoryURL: iosDir)
        let iosNode1 = StudioPeerNode(
            deviceID: sharedIOSDeviceID,
            displayName: "Switchover iPhone",
            trustStore: iosTrustStore,
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Inbox1"),
            heartbeatIntervalSeconds: 0.25,
            deadPeerTimeoutSeconds: 0.80,
            reconnectDelaySeconds: 0.15
        )
        let port1 = try await iosNode1.startListening()
        let pin = iosNode1.generateFreshServerPIN()

        try await macNode.connectWithPIN(
            host: "127.0.0.1",
            port: port1,
            expectedPeerDeviceID: sharedIOSDeviceID,
            sixDigitPIN: pin
        )
        XCTAssertEqual(macNode.status, .connected(peerDeviceID: sharedIOSDeviceID, peerDisplayName: "Switchover iPhone"))

        // Wait briefly for server side to finish persisting trust & installing session before severing port1
        for _ in 0..<50 where iosNode1.activeSession == nil || !iosTrustStore.isTrusted(deviceID: macNode.deviceID) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(iosNode1.activeSession)
        XCTAssertTrue(iosTrustStore.isTrusted(deviceID: macNode.deviceID))

        // Stand up iosNode2 sharing the same trust store on a brand-new port2 (e.g. Wi-Fi route)
        let iosNode2 = StudioPeerNode(
            deviceID: sharedIOSDeviceID,
            displayName: "Switchover iPhone",
            trustStore: PairingTrustStore(directoryURL: iosDir),
            incompleteJournal: IncompleteTakesJournal(directoryURL: iosDir),
            destinationDirectoryURL: iosDir.appendingPathComponent("Inbox2"),
            heartbeatIntervalSeconds: 0.25,
            deadPeerTimeoutSeconds: 0.80,
            reconnectDelaySeconds: 0.15
        )
        defer { iosNode2.stopAll() }
        let port2 = try await iosNode2.startListening()
        XCTAssertNotEqual(port1, port2)

        let liveTargetEndpoint = NWEndpoint.hostPort(
            host: "127.0.0.1",
            port: try XCTUnwrap(NWEndpoint.Port(rawValue: port2))
        )
        macNode.resolveLatestEndpointForPeer = { peerID in
            peerID == sharedIOSDeviceID ? liveTargetEndpoint : nil
        }

        let reconnectedOnMacExp = expectation(description: "Mac auto-reconnected onto redirected live endpoint")
        reconnectedOnMacExp.assertForOverFulfill = false
        let controlAfterSwitchExp = expectation(description: "Encrypted control delivered over redirected session")
        controlAfterSwitchExp.assertForOverFulfill = false

        final class ReconnectObserveBox: @unchecked Sendable {
            let lock = NSLock()
            var sawDisconnect = false
        }
        let obs = ReconnectObserveBox()

        macNode.onConnectionStatusChanged = { status in
            switch status {
            case .disconnected:
                obs.lock.withLock { obs.sawDisconnect = true }
            case .connected(let peerID, _):
                let hadDisconnect = obs.lock.withLock { obs.sawDisconnect }
                if hadDisconnect && peerID == sharedIOSDeviceID {
                    reconnectedOnMacExp.fulfill()
                }
            default:
                break
            }
        }
        macNode.onControlMessageReceived = { env in
            if case .updatePreviewPreset(.p2160_4K) = env {
                controlAfterSwitchExp.fulfill()
            }
        }

        // Sever port1 completely so old endpoint is permanently dead!
        iosNode1.activeSession?.forceKillSocketImmediatelyForTest()
        iosNode1.stopAll()

        await fulfillment(of: [reconnectedOnMacExp], timeout: 5.0)
        for _ in 0..<50 where iosNode2.activeSession == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let liveServerSession = try XCTUnwrap(iosNode2.activeSession)
        liveServerSession.sendControl(.updatePreviewPreset(.p2160_4K))
        await fulfillment(of: [controlAfterSwitchExp], timeout: 3.0)
    }
}

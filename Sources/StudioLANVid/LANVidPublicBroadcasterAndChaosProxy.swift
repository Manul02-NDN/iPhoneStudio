import Foundation
import Darwin
import CoreVideo
import StudioCore

// MARK: - Standalone & Simultaneous Public LVSP v1 Broadcaster (`LANVidPublicBroadcaster`)

public final class LANVidPublicBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var configValue: PublicLANVidBroadcastConfig
    private var discoveryPortValue: UInt16
    private var activeSendersByKey: [String: LANVidSenderEngine] = [:]

    public var onConfigChanged: (@Sendable (PublicLANVidBroadcastConfig) -> Void)?

    public init(
        initialConfig: PublicLANVidBroadcastConfig = PublicLANVidBroadcastConfig(),
        discoveryPort: UInt16 = LANVidDiscovery.defaultDiscoveryPort
    ) {
        self.configValue = initialConfig
        self.discoveryPortValue = discoveryPort == 0 ? LANVidDiscovery.defaultDiscoveryPort : discoveryPort
    }

    deinit { stop() }

    public var config: PublicLANVidBroadcastConfig { lock.withLock { configValue } }

    public var discoveryPort: UInt16 {
        get { lock.withLock { discoveryPortValue } }
        set { lock.withLock { discoveryPortValue = newValue == 0 ? LANVidDiscovery.defaultDiscoveryPort : newValue } }
    }

    public static func discoverAdvertisedLANVidURLs(
        targetHost: String = "", targetPort: UInt16 = 5000, discoveredReceivers: [DiscoveredLANVidReceiverInfo] = []
    ) -> [String] {
        let cleanedHost = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPort = targetPort == 0 ? 5000 : targetPort
        if !cleanedHost.isEmpty { return ["lanvid://\(cleanedHost):\(resolvedPort)"] }
        if !discoveredReceivers.isEmpty { return discoveredReceivers.map { "lanvid://\($0.ip):\($0.port)" } }
        let localIPs = NetworkRoutePolicy.localRoutableIPv4Addresses()
        return localIPs.isEmpty ? ["lanvid://127.0.0.1:\(resolvedPort)"] : localIPs.map { "lanvid://\($0):\(resolvedPort)" }
    }

    public func setEnabled(_ enabled: Bool, discoveryTimeoutMs: Int = 250) {
        if !enabled {
            let (snap, cb) = lock.withLock { () -> (PublicLANVidBroadcastConfig, (@Sendable (PublicLANVidBroadcastConfig) -> Void)?) in
                stopAllSendersLocked()
                configValue.isEnabled = false; configValue.activeClientCount = 0; configValue.advertisedURLs = []
                return (configValue, onConfigChanged)
            }
            cb?(snap); return
        }
        let (needsScan, scanPort) = lock.withLock {
            (configValue.targetHost.isEmpty && configValue.discoveredReceivers.isEmpty, discoveryPortValue)
        }
        let scanned = needsScan ? LANVidDiscovery.scanSync(timeoutMs: discoveryTimeoutMs, discoveryPort: scanPort) : nil
        let (snap, cb) = lock.withLock { () -> (PublicLANVidBroadcastConfig, (@Sendable (PublicLANVidBroadcastConfig) -> Void)?) in
            if let scanned { configValue.discoveredReceivers = scanned }
            configValue.isEnabled = true; reconcileSendersLocked()
            return (configValue, onConfigChanged)
        }
        cb?(snap)
    }

    public func stop() { setEnabled(false) }

    public func updatePreset(_ preset: PreviewPreset) {
        let (snap, cb) = lock.withLock { () -> (PublicLANVidBroadcastConfig, (@Sendable (PublicLANVidBroadcastConfig) -> Void)?) in
            configValue.preset = preset
            for sender in activeSendersByKey.values { sender.updatePreset(preset) }
            return (configValue, onConfigChanged)
        }
        cb?(snap)
    }

    public func updateCodec(_ codec: VideoCodecOption) {
        let (snap, cb) = lock.withLock { () -> (PublicLANVidBroadcastConfig, (@Sendable (PublicLANVidBroadcastConfig) -> Void)?) in
            guard configValue.codec != codec else { return (configValue, nil) }
            configValue.codec = codec
            if configValue.isEnabled { stopAllSendersLocked(); reconcileSendersLocked() }
            return (configValue, onConfigChanged)
        }
        cb?(snap)
    }

    public func setTargetReceiver(host: String, port: UInt16 = 5000) {
        let (parsedHost, parsedPort) = Self.parseHostAndPort(rawHost: host, fallbackPort: port)
        let (snap, cb) = lock.withLock { () -> (PublicLANVidBroadcastConfig, (@Sendable (PublicLANVidBroadcastConfig) -> Void)?) in
            configValue.targetHost = parsedHost; configValue.targetPort = parsedPort
            if configValue.isEnabled { reconcileSendersLocked() }
            return (configValue, onConfigChanged)
        }
        cb?(snap)
    }

    @discardableResult
    public func scanReceivers(timeoutMs: Int = 350, discoveryPort: UInt16? = nil) async -> [DiscoveredLANVidReceiverInfo] {
        let effectivePort = lock.withLock { () -> UInt16 in
            if let discoveryPort, discoveryPort > 0 { discoveryPortValue = discoveryPort }
            return discoveryPortValue
        }
        let peers = await LANVidDiscovery.scanOnce(timeoutMs: timeoutMs, discoveryPort: effectivePort)
        let (snap, cb) = lock.withLock { () -> (PublicLANVidBroadcastConfig, (@Sendable (PublicLANVidBroadcastConfig) -> Void)?) in
            configValue.discoveredReceivers = peers
            if configValue.isEnabled && configValue.targetHost.isEmpty { reconcileSendersLocked() }
            return (configValue, onConfigChanged)
        }
        cb?(snap)
        return peers
    }

    public func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTimeSeconds: Double, captureFPS: Int) {
        let senders: [LANVidSenderEngine] = lock.withLock {
            guard configValue.isEnabled, !activeSendersByKey.isEmpty else { return [] }
            return Array(activeSendersByKey.values)
        }
        for sender in senders {
            sender.submitPixelBuffer(pixelBuffer, presentationTimeSeconds: presentationTimeSeconds, captureFPS: captureFPS)
        }
    }

    public func pushAudioFloat32(_ samples: [Float], sampleRate: Int = 48_000, channels: Int = 2, timestampUs: UInt32 = 0) {
        let senders: [LANVidSenderEngine] = lock.withLock {
            guard configValue.isEnabled, !activeSendersByKey.isEmpty else { return [] }
            return Array(activeSendersByKey.values)
        }
        for sender in senders {
            try? sender.pushAudioFloat32(samples, sampleRate: sampleRate, channels: channels, timestampUs: timestampUs)
        }
    }

    private func reconcileSendersLocked() {
        let desired: [(host: String, port: UInt16)] = !configValue.targetHost.isEmpty
            ? [(configValue.targetHost, configValue.targetPort)]
            : configValue.discoveredReceivers.map { ($0.ip, $0.port) }
        let desiredKeys = Set(desired.map { "\($0.host):\($0.port)" })

        for key in Array(activeSendersByKey.keys) where !desiredKeys.contains(key) {
            activeSendersByKey[key]?.stop()
            activeSendersByKey.removeValue(forKey: key)
        }

        let codecKind = LANVidCodecKind(videoCodecOption: configValue.codec)
        for target in desired {
            let key = "\(target.host):\(target.port)"
            if let running = activeSendersByKey[key], running.isRunning {
                running.updatePreset(configValue.preset)
                continue
            }
            let engine = LANVidSenderEngine()
            do {
                try engine.start(
                    destinationHost: target.host, destinationPort: target.port,
                    preset: configValue.preset, codec: codecKind, fecGroupSize: 6, adaptiveQuality: false
                )
                activeSendersByKey[key] = engine
            } catch {
                engine.stop()
            }
        }
        configValue.activeClientCount = activeSendersByKey.count
        configValue.advertisedURLs = Self.discoverAdvertisedLANVidURLs(
            targetHost: configValue.targetHost, targetPort: configValue.targetPort, discoveredReceivers: configValue.discoveredReceivers
        )
    }

    private func stopAllSendersLocked() {
        for sender in activeSendersByKey.values { sender.stop() }
        activeSendersByKey.removeAll()
    }

    private static func parseHostAndPort(rawHost: String, fallbackPort: UInt16) -> (String, UInt16) {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFallback = fallbackPort == 0 ? 5000 : fallbackPort
        guard let colonIdx = trimmed.lastIndex(of: ":") else { return (trimmed, safeFallback) }
        let hostPart = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let portPart = String(trimmed[trimmed.index(after: colonIdx)...])
        if let p = UInt16(portPart), p > 0, !hostPart.isEmpty, !hostPart.contains(":") { return (hostPart, p) }
        return (trimmed, safeFallback)
    }
}

// MARK: - Bidirectional Localhost BSD UDP Chaos Proxy (`LANVidUDPChaosProxy`)

public struct LANVidChaosProfile: Equatable, Sendable {
    public var burstLossPercent: Double, randomLossPercent: Double
    public var jitterMilliseconds: Double, reorderPercent: Double, averageBurstLength: Double

    public init(
        burstLossPercent: Double = 0.0, randomLossPercent: Double = 0.0,
        jitterMilliseconds: Double = 0.0, reorderPercent: Double = 0.0, averageBurstLength: Double = 2.2
    ) {
        self.burstLossPercent = min(max(burstLossPercent, 0.0), 100.0)
        self.randomLossPercent = min(max(randomLossPercent, 0.0), 100.0)
        self.jitterMilliseconds = max(0.0, jitterMilliseconds)
        self.reorderPercent = min(max(reorderPercent, 0.0), 100.0)
        self.averageBurstLength = max(1.0, averageBurstLength)
    }

    public static let clean = LANVidChaosProfile()
}

public final class LANVidUDPChaosProxy: @unchecked Sendable {
    private struct ScheduledDatagram {
        let deliverAtSeconds: Double
        let bytes: Data
        let destAddr: sockaddr_in
    }

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.chaos.io", qos: .userInteractive)
    private let timerQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.chaos.timer", qos: .userInteractive)

    public let targetReceiverPort: UInt16
    public private(set) var proxyPort: UInt16 = 0

    private var socketFD: Int32 = -1
    private var runningFlag = false
    private var profileValue: LANVidChaosProfile
    private var inBurstBadState = false
    private var prngState: UInt64
    private var lastSenderAddr: sockaddr_in?
    private var targetReceiverAddr: sockaddr_in
    private var delayedQueue: [ScheduledDatagram] = []
    private var flushTimer: DispatchSourceTimer?

    public private(set) var packetsReceivedFromSender: UInt64 = 0
    public private(set) var packetsForwardedToReceiver: UInt64 = 0
    public private(set) var packetsDropped: UInt64 = 0
    public private(set) var packetsReordered: UInt64 = 0
    public private(set) var returnPacketsForwardedToSender: UInt64 = 0

    public init(targetReceiverPort: UInt16, profile: LANVidChaosProfile = .clean, seed: UInt64 = 0xD1CE_CAFE_BAAD_F00D) throws {
        self.targetReceiverPort = targetReceiverPort
        self.profileValue = profile
        self.prngState = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        var rxAddr = sockaddr_in()
        rxAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        rxAddr.sin_family = sa_family_t(AF_INET)
        rxAddr.sin_port = targetReceiverPort.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &rxAddr.sin_addr)
        self.targetReceiverAddr = rxAddr
        try startSocket()
    }

    deinit { stop() }

    public func updateImpairment(_ profile: LANVidChaosProfile) {
        lock.withLock {
            self.profileValue = profile
            if profile.burstLossPercent <= 0 { self.inBurstBadState = false }
        }
    }

    public func stop() {
        let fdToClose: Int32 = lock.withLock {
            runningFlag = false
            flushTimer?.cancel(); flushTimer = nil
            delayedQueue.removeAll()
            let fd = socketFD; socketFD = -1; return fd
        }
        if fdToClose >= 0 { Darwin.close(fdToClose) }
    }

    private func startSocket() throws {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw LANVidError.socketFailed("socket() errno \(errno)") }
        var bufBytes: Int32 = 4 * 1024 * 1024
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufBytes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufBytes, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 20_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &bindAddr.sin_addr)
        let bindRC = withUnsafePointer(to: &bindAddr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bindRC == 0 else { Darwin.close(fd); throw LANVidError.socketFailed("bind() errno \(errno)") }

        var boundAddr = sockaddr_in(), addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRC = withUnsafeMutablePointer(to: &boundAddr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &addrLen) }
        }
        guard nameRC == 0 else { Darwin.close(fd); throw LANVidError.socketFailed("getsockname() errno \(errno)") }

        self.socketFD = fd
        self.proxyPort = UInt16(bigEndian: boundAddr.sin_port)
        self.runningFlag = true

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + .milliseconds(1), repeating: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.drainScheduledDatagrams() }
        self.flushTimer = timer; timer.resume()
        ioQueue.async { [weak self] in self?.receiveLoop() }
    }

    private func receiveLoop() {
        var packetBuf = [UInt8](repeating: 0, count: 65_536)
        while lock.withLock({ runningFlag }) {
            let fd = lock.withLock { socketFD }
            guard fd >= 0 else { break }
            var srcAddr = sockaddr_in(), srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead = packetBuf.withUnsafeMutableBufferPointer { buf -> Int in
                withUnsafeMutablePointer(to: &srcAddr) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, buf.baseAddress, buf.count, 0, $0, &srcLen) }
                }
            }
            guard bytesRead > 0 else { continue }
            let payload = Data(packetBuf.prefix(bytesRead))
            if UInt16(bigEndian: srcAddr.sin_port) == targetReceiverPort {
                if let senderDest = lock.withLock({ () -> sockaddr_in? in returnPacketsForwardedToSender &+= 1; return lastSenderAddr }) {
                    sendImmediate(payload, to: senderDest)
                }
            } else {
                handleForwardSenderPacket(payload, from: srcAddr)
            }
        }
    }

    private func handleForwardSenderPacket(_ payload: Data, from senderAddr: sockaddr_in) {
        let now = ClockSyncEngine.monotonicSeconds()
        let action: (drop: Bool, delaySec: Double, dest: sockaddr_in) = lock.withLock {
            lastSenderAddr = senderAddr
            packetsReceivedFromSender &+= 1
            let prof = profileValue
            if prof.burstLossPercent >= 99.9 || prof.randomLossPercent >= 99.9 {
                packetsDropped &+= 1; return (true, 0, targetReceiverAddr)
            }
            if prof.burstLossPercent > 0 {
                let piB = min(0.95, prof.burstLossPercent / 100.0)
                let pBG = 1.0 / prof.averageBurstLength
                let pGB = (piB * pBG) / max(0.01, 1.0 - piB)
                if inBurstBadState {
                    if nextRandomUnitLocked() < pBG { inBurstBadState = false }
                } else if nextRandomUnitLocked() < pGB {
                    inBurstBadState = true
                }
                if inBurstBadState { packetsDropped &+= 1; return (true, 0, targetReceiverAddr) }
            }
            if prof.randomLossPercent > 0, nextRandomUnitLocked() < (prof.randomLossPercent / 100.0) {
                packetsDropped &+= 1; return (true, 0, targetReceiverAddr)
            }
            var delayMs = prof.jitterMilliseconds > 0 ? (nextRandomUnitLocked() * prof.jitterMilliseconds) : 0.0
            if prof.reorderPercent > 0, nextRandomUnitLocked() < (prof.reorderPercent / 100.0) {
                delayMs += max(5.0, prof.jitterMilliseconds + 6.0)
                packetsReordered &+= 1
            }
            if delayMs >= 0.25 {
                delayedQueue.append(ScheduledDatagram(deliverAtSeconds: now + delayMs / 1000.0, bytes: payload, destAddr: targetReceiverAddr))
            }
            return (false, delayMs / 1000.0, targetReceiverAddr)
        }
        if !action.drop && action.delaySec < 0.00025 {
            sendImmediate(payload, to: action.dest)
            lock.withLock { packetsForwardedToReceiver &+= 1 }
        }
    }

    private func drainScheduledDatagrams() {
        let now = ClockSyncEngine.monotonicSeconds()
        let dueItems: [ScheduledDatagram] = lock.withLock {
            guard runningFlag, !delayedQueue.isEmpty else { return [] }
            var ready: [ScheduledDatagram] = []
            delayedQueue.removeAll { item in
                if item.deliverAtSeconds <= now { ready.append(item); return true }
                return false
            }
            packetsForwardedToReceiver &+= UInt64(ready.count)
            return ready
        }
        for item in dueItems { sendImmediate(item.bytes, to: item.destAddr) }
    }

    private func sendImmediate(_ data: Data, to dest: sockaddr_in) {
        let fd = lock.withLock { socketFD }
        guard fd >= 0 else { return }
        var addrCopy = dest
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            _ = withUnsafePointer(to: &addrCopy) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.sendto(fd, base, rawBuf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func nextRandomUnitLocked() -> Double {
        prngState &+= 0x9E37_79B9_7F4A_7C15
        var z = prngState
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) * (1.0 / 9007199254740992.0)
    }
}

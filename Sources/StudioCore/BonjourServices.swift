import Foundation
import Darwin
import Network

public enum RouteInterfaceCategory: Int, Codable, Comparable, Equatable, Hashable, Sendable {
    case wiredEthernetOrBridge = 0
    case loopback = 1
    case wifi = 2
    case other = 3

    public static func < (lhs: RouteInterfaceCategory, rhs: RouteInterfaceCategory) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var isWired: Bool {
        self == .wiredEthernetOrBridge
    }

    public static func classify(_ nwInterface: NWInterface) -> RouteInterfaceCategory {
        let lowerName = nwInterface.name.lowercased()
        switch nwInterface.type {
        case .wiredEthernet:
            return .wiredEthernetOrBridge
        case .loopback:
            return .loopback
        case .wifi:
            return .wifi
        case .other:
            if lowerName.hasPrefix("bridge") || lowerName.hasPrefix("anpi") || lowerName.hasPrefix("usb") || lowerName.hasPrefix("en") {
                return .wiredEthernetOrBridge
            }
            return .other
        case .cellular:
            return .other
        @unknown default:
            return .other
        }
    }
}

public enum NetworkRoutePolicy {
    /// Builds TCP parameters supporting infrastructure Wi-Fi (`en0`) AND wired Ethernet/USB-LAN bridges,
    /// explicitly disabling Apple Wireless Direct Link (`awdl0`) so iOS NECP never drops UDP media streams.
    public static func makeTCPParameters() -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 2
        tcpOptions.keepaliveInterval = 1
        tcpOptions.keepaliveCount = 3

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = false
        params.prohibitedInterfaceTypes = nil
        params.serviceClass = .interactiveVideo
        return params
    }

    /// Builds UDP parameters supporting infrastructure Wi-Fi (`en0`) and wired routes with interactive video WMM QoS.
    public static func makeUDPParameters() -> NWParameters {
        let udpOptions = NWProtocolUDP.Options()
        let params = NWParameters(dtls: nil, udp: udpOptions)
        params.includePeerToPeer = false
        params.prohibitedInterfaceTypes = nil
        params.serviceClass = .interactiveVideo
        return params
    }

    /// Builds Bonjour browse parameters discovering devices across infrastructure Wi-Fi (`en0`) and wired interfaces.
    public static func makeBonjourBrowseParameters() -> NWParameters {
        let params = NWParameters()
        params.includePeerToPeer = false
        params.prohibitedInterfaceTypes = nil
        return params
    }

    /// Sorts candidate route interfaces so wired USB/Ethernet bridges always take priority over Wi-Fi.
    public static func selectBestCategory(from categories: [RouteInterfaceCategory]) -> RouteInterfaceCategory {
        categories.min() ?? .wifi
    }

    /// Enumerates non-loopback `IFF_UP` IPv4 addresses sorted with wired (`bridge*`, `anpi*`, `usb*`, `en1..en9`)
    /// first and infrastructure Wi-Fi (`en0` `192.168.x.x` / `10.x.x.x` / `172.16-31.x.x`) second, excluding VPN tunnels (`utun*`).
    public static func localRoutableIPv4Addresses() -> [String] {
        var candidates: [(priority: Int, ip: String)] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let sa = ifa.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let ifName = String(cString: ifa.pointee.ifa_name).lowercased()
            guard !isExcludedInterfaceName(ifName) else { continue }

            guard let addr = ipv4Address(from: sa), let ip = ipv4String(from: addr) else {
                continue
            }
            guard !ip.isEmpty, ip != "0.0.0.0", !ip.hasPrefix("127.") else {
                continue
            }

            let isLinkLocal169 = ip.hasPrefix("169.254.")
            let priority = interfacePriority(ifName: ifName, isLinkLocal169: isLinkLocal169)
            candidates.append((priority: priority, ip: ip))
        }

        candidates.sort { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.ip < rhs.ip
        }

        var unique: [String] = []
        for item in candidates where !unique.contains(item.ip) {
            unique.append(item.ip)
        }
        return unique
    }

    /// Returns `true` for RFC 1918 private LAN IPv4 addresses (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`).
    public static func isPrivateLANIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              let o0 = UInt8(parts[0]),
              let o1 = UInt8(parts[1]),
              UInt8(parts[2]) != nil,
              UInt8(parts[3]) != nil else {
            return false
        }
        if o0 == 10 { return true }
        if o0 == 192 && o1 == 168 { return true }
        if o0 == 172 && (16...31).contains(o1) { return true }
        return false
    }

    /// Enumerates active non-loopback IPv4 interfaces along with their directed subnet broadcast addresses.
    public static func localIPv4BroadcastTargets() -> [(interfaceName: String, ip: String, broadcast: String)] {
        var targets: [(priority: Int, interfaceName: String, ip: String, broadcast: String)] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let sa = ifa.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let rawName = String(cString: ifa.pointee.ifa_name)
            let ifName = rawName.lowercased()
            guard !isExcludedInterfaceName(ifName),
                  let ipAddr = ipv4Address(from: sa),
                  let ip = ipv4String(from: ipAddr),
                  !ip.isEmpty,
                  ip != "0.0.0.0",
                  !ip.hasPrefix("127.") else {
                continue
            }

            let broadcast = resolveBroadcastIPv4(ifa: ifa.pointee, flags: flags, ipAddr: ipAddr, ipString: ip)
            let priority = interfacePriority(ifName: ifName, isLinkLocal169: ip.hasPrefix("169.254."))
            targets.append((priority: priority, interfaceName: rawName, ip: ip, broadcast: broadcast))
        }

        targets.sort { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.ip < rhs.ip
        }

        var seenKeys = Set<String>()
        var result: [(interfaceName: String, ip: String, broadcast: String)] = []
        for entry in targets {
            let key = "\(entry.interfaceName)|\(entry.ip)|\(entry.broadcast)"
            if seenKeys.insert(key).inserted {
                result.append((interfaceName: entry.interfaceName, ip: entry.ip, broadcast: entry.broadcast))
            }
        }
        return result
    }

    static func classifyIPv4RouteCategory(_ ip: String) -> RouteInterfaceCategory {
        if ip == "127.0.0.1" || ip.hasPrefix("127.") {
            return .loopback
        }
        if isPrivateLANIPv4(ip) {
            return .wifi
        }
        if ip.hasPrefix("169.254.") {
            return .wiredEthernetOrBridge
        }
        return .other
    }

    private static func isExcludedInterfaceName(_ lowerName: String) -> Bool {
        lowerName.hasPrefix("utun")
            || lowerName.hasPrefix("ipsec")
            || lowerName.hasPrefix("ppp")
            || lowerName.hasPrefix("awdl")
            || lowerName.hasPrefix("llw")
            || lowerName.hasPrefix("pdp_ip")
            || lowerName.hasPrefix("gif")
            || lowerName.hasPrefix("stf")
    }

    private static func interfacePriority(ifName: String, isLinkLocal169: Bool) -> Int {
        if ifName.hasPrefix("bridge") || ifName.hasPrefix("anpi") || ifName.hasPrefix("usb") {
            return isLinkLocal169 ? 2 : 0
        } else if ifName.hasPrefix("en") && ifName != "en0" {
            return isLinkLocal169 ? 2 : 0
        } else if ifName == "en0" {
            return isLinkLocal169 ? 3 : 1
        }
        return isLinkLocal169 ? 4 : 3
    }

    private static func resolveBroadcastIPv4(
        ifa: ifaddrs,
        flags: Int32,
        ipAddr: in_addr,
        ipString: String
    ) -> String {
        if (flags & IFF_BROADCAST) != 0,
           let dstPtr = ifa.ifa_dstaddr,
           let dstAddr = ipv4Address(from: dstPtr),
           let dstStr = ipv4String(from: dstAddr),
           !dstStr.isEmpty,
           dstStr != "0.0.0.0",
           dstStr != ipString {
            return dstStr
        }

        let ipHost = UInt32(bigEndian: ipAddr.s_addr)
        if let maskPtr = ifa.ifa_netmask, let maskAddr = netmaskAddress(from: maskPtr) {
            let maskHost = UInt32(bigEndian: maskAddr.s_addr)
            if maskHost != 0 && maskHost != 0xFFFF_FFFF {
                let bcastHost = (ipHost & maskHost) | ~maskHost
                if let computed = ipv4String(from: in_addr(s_addr: bcastHost.bigEndian)) {
                    return computed
                }
            }
        }

        let fallbackHost = (ipHost & 0xFFFF_FF00) | 0x0000_00FF
        return ipv4String(from: in_addr(s_addr: fallbackHost.bigEndian)) ?? "255.255.255.255"
    }

    private static func ipv4Address(from saPtr: UnsafePointer<sockaddr>) -> in_addr? {
        guard saPtr.pointee.sa_family == UInt8(AF_INET) else { return nil }
        var sin = sockaddr_in()
        let copySize = min(Int(saPtr.pointee.sa_len == 0 ? UInt8(MemoryLayout<sockaddr_in>.size) : saPtr.pointee.sa_len), MemoryLayout<sockaddr_in>.size)
        guard copySize >= 8 else { return nil }
        memcpy(&sin, saPtr, copySize)
        return sin.sin_addr
    }

    private static func netmaskAddress(from saPtr: UnsafePointer<sockaddr>) -> in_addr? {
        let family = saPtr.pointee.sa_family
        guard family == UInt8(AF_INET) || family == 0 else { return nil }
        let rawLen = Int(saPtr.pointee.sa_len)
        let copySize = rawLen == 0 ? MemoryLayout<sockaddr_in>.size : min(rawLen, MemoryLayout<sockaddr_in>.size)
        guard copySize >= 8 else { return nil }
        var sin = sockaddr_in()
        memcpy(&sin, saPtr, copySize)
        return sin.sin_addr
    }

    private static func ipv4String(from addr: in_addr) -> String? {
        var mutableAddr = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &mutableAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return String(cString: buf)
    }
}

public struct LANPresenceBeaconPacket: Codable, Equatable, Sendable {
    public static let discoverProbeToken = "STUDIO_DISCOVER"

    public var deviceID: String
    public var displayName: String
    public var protocolVersion: Int
    public var pairedMacHint: String?
    public var tcpPort: UInt16
    public var ipv4Addresses: [String]
    public var probeResponse: Bool

    public init(
        deviceID: String,
        displayName: String,
        protocolVersion: Int = StudioConstants.protocolVersion,
        pairedMacHint: String? = nil,
        tcpPort: UInt16,
        ipv4Addresses: [String],
        probeResponse: Bool = false
    ) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.protocolVersion = protocolVersion
        self.pairedMacHint = pairedMacHint
        self.tcpPort = tcpPort
        self.ipv4Addresses = ipv4Addresses
        self.probeResponse = probeResponse
    }

    public func toBonjourMetadata() -> BonjourPeerTXTMetadata {
        BonjourPeerTXTMetadata(
            deviceID: deviceID,
            displayName: displayName,
            protocolVersion: protocolVersion,
            pairedMacHint: (pairedMacHint?.isEmpty == true) ? nil : pairedMacHint
        )
    }
}

public struct BonjourPeerTXTMetadata: Codable, Equatable, Sendable {
    public var deviceID: String
    public var displayName: String
    public var protocolVersion: Int
    public var pairedMacHint: String?

    public init(
        deviceID: String,
        displayName: String,
        protocolVersion: Int = StudioConstants.protocolVersion,
        pairedMacHint: String? = nil
    ) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.protocolVersion = protocolVersion
        self.pairedMacHint = pairedMacHint
    }

    public func toNWTXTRecord() -> NWTXTRecord {
        var record = NWTXTRecord()
        record["deviceID"] = deviceID
        record["displayName"] = displayName
        record["protocolVersion"] = String(protocolVersion)
        if let hint = pairedMacHint, !hint.isEmpty {
            record["pairedMacHint"] = hint
        }
        return record
    }

    public static func fromNWTXTRecord(_ record: NWTXTRecord, fallbackServiceName: String) -> BonjourPeerTXTMetadata {
        let devID = record["deviceID"] ?? fallbackServiceName
        let dispName = record["displayName"] ?? fallbackServiceName
        let proto = Int(record["protocolVersion"] ?? "") ?? StudioConstants.protocolVersion
        let hint = record["pairedMacHint"]
        return BonjourPeerTXTMetadata(
            deviceID: devID,
            displayName: dispName,
            protocolVersion: proto,
            pairedMacHint: (hint?.isEmpty == true) ? nil : hint
        )
    }
}

public struct DiscoveredPeerRoute: Equatable, Sendable {
    public var endpoint: NWEndpoint
    public var interfaceCategory: RouteInterfaceCategory

    public init(endpoint: NWEndpoint, interfaceCategory: RouteInterfaceCategory) {
        self.endpoint = endpoint
        self.interfaceCategory = interfaceCategory
    }
}

public struct DiscoveredStudioPeer: Identifiable, Equatable, Sendable {
    public var id: String { metadata.deviceID }
    public var displayName: String { metadata.displayName }
    public var metadata: BonjourPeerTXTMetadata
    public var serviceName: String
    public var routes: [DiscoveredPeerRoute]

    public init(
        metadata: BonjourPeerTXTMetadata,
        serviceName: String,
        routes: [DiscoveredPeerRoute]
    ) {
        self.metadata = metadata
        self.serviceName = serviceName
        self.routes = routes.sorted(by: { $0.interfaceCategory < $1.interfaceCategory })
    }

    public var hasWiredRoute: Bool {
        routes.contains(where: { $0.interfaceCategory == .wiredEthernetOrBridge })
    }

    public var hasWiFiRoute: Bool {
        routes.contains(where: { $0.interfaceCategory == .wifi })
    }

    /// Prefers wired Ethernet/USB bridge route when available, falling back to loopback or Wi-Fi.
    public var preferredEndpoint: NWEndpoint? {
        routes.first?.endpoint
    }

    /// Deduplicated candidate endpoints in priority order (wired/Bonjour routes + fresh UDP IPv4 routes).
    public var allCandidateEndpoints: [NWEndpoint] {
        var unique: [NWEndpoint] = []
        for route in routes where !unique.contains(route.endpoint) {
            unique.append(route.endpoint)
        }
        return unique
    }

    public func toVideoSourceDescriptor(isConnected: Bool, isPairedTrusted: Bool) -> VideoSourceDescriptor {
        VideoSourceDescriptor(
            id: id,
            kind: .remoteIPhone,
            displayName: displayName,
            isConnected: isConnected,
            isPairedTrusted: isPairedTrusted,
            isWiredConnection: hasWiredRoute
        )
    }
}

// MARK: - Internal BSD UDP & Path Helpers

private enum LANUDPSocketHelper {
    static func makeBoundUDPSocket(port: UInt16, enableReuseAndBroadcast: Bool = true) throws -> (fd: Int32, boundPort: UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var cleanupOnError = true
        defer {
            if cleanupOnError {
                Darwin.close(fd)
            }
        }

        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        if enableReuseAndBroadcast {
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        }

        let currentFlags = Darwin.fcntl(fd, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = port.bigEndian
        bindAddr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bindResult = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(fd, saPtr, &boundLen)
            }
        }
        let actualPort = (nameResult == 0) ? UInt16(bigEndian: boundAddr.sin_port) : port
        cleanupOnError = false
        return (fd: fd, boundPort: actualPort)
    }

    static func attachReadSource(
        fd: Int32,
        queue: DispatchQueue,
        onReadable: @escaping @Sendable () -> Void
    ) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler(handler: onReadable)
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        return source
    }

    static func sendDatagram(_ data: Data, over fd: Int32, toHost host: String, port: UInt16) {
        guard fd >= 0, port > 0, !data.isEmpty else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return }
        sendDatagram(data, over: fd, toSockAddr: addr)
    }

    static func sendDatagram(_ data: Data, over fd: Int32, toSockAddr addr: sockaddr_in) {
        guard fd >= 0, !data.isEmpty else { return }
        var target = addr
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            _ = withUnsafePointer(to: &target) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.sendto(fd, base, rawBuf.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    static func drainDatagrams(from fd: Int32, handler: (Data, String, sockaddr_in) -> Void) {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            var senderAddr = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead: Int = buffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -1 }
                return withUnsafeMutablePointer(to: &senderAddr) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.recvfrom(fd, base, rawBuf.count, 0, saPtr, &senderLen)
                    }
                }
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                break
            }
            guard bytesRead > 0 else { continue }
            var sourceIP = ""
            if senderAddr.sin_family == UInt8(AF_INET) {
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var mutableInAddr = senderAddr.sin_addr
                if inet_ntop(AF_INET, &mutableInAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    sourceIP = String(cString: ipBuf)
                }
            }
            handler(Data(buffer.prefix(bytesRead)), sourceIP, senderAddr)
        }
    }

    static func pathSignature(for path: NWPath) -> String {
        let ifaceList = path.availableInterfaces
            .map { "\($0.name):\($0.type)" }
            .sorted()
            .joined(separator: ",")
        return "\(path.status)|\(ifaceList)"
    }
}

// MARK: - Bonjour Advertiser Service (iPhone / Server Side)

public final class BonjourAdvertiserService: @unchecked Sendable {
    public static let defaultUDPBeaconPort: UInt16 = 49821

    private let queue = DispatchQueue(label: "com.pashamac.iphonestudio.bonjour.advertiser")
    private let lock = NSLock()

    private var listener: NWListener?
    private var currentMetadata: BonjourPeerTXTMetadata
    private var requestedPort: UInt16
    private let requestedUDPBeaconPort: UInt16
    private var assignedPort: UInt16?
    private var assignedUDPBeaconPort: UInt16?
    private var isAdvertisingFlag: Bool = false

    private var udpSocketFD: Int32 = -1
    private var udpReadSource: DispatchSourceRead?
    private var beaconTimer: DispatchSourceTimer?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var lastListenerRestartMonotonic: Double = 0

    public var onIncomingConnection: (@Sendable (NWConnection) -> Void)?
    public var onReadyPort: (@Sendable (UInt16) -> Void)?

    public init(
        deviceID: String,
        displayName: String,
        pairedMacHint: String? = nil,
        port: UInt16 = 0,
        udpBeaconPort: UInt16 = BonjourAdvertiserService.defaultUDPBeaconPort
    ) {
        self.currentMetadata = BonjourPeerTXTMetadata(
            deviceID: deviceID,
            displayName: displayName,
            protocolVersion: StudioConstants.protocolVersion,
            pairedMacHint: pairedMacHint
        )
        self.requestedPort = port
        self.requestedUDPBeaconPort = udpBeaconPort
    }

    deinit {
        stop()
    }

    public var metadata: BonjourPeerTXTMetadata {
        lock.lock()
        defer { lock.unlock() }
        return currentMetadata
    }

    public var listeningPort: UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return assignedPort
    }

    public var boundUDPBeaconPort: UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return assignedUDPBeaconPort
    }

    public func start() throws {
        lock.lock()
        if isAdvertisingFlag {
            lock.unlock()
            return
        }
        let meta = currentMetadata
        let portValue = requestedPort
        let udpPortValue = requestedUDPBeaconPort
        lock.unlock()

        let nwListener = try makeConfiguredListener(meta: meta, portValue: portValue)

        let boundUDPSocket = try? LANUDPSocketHelper.makeBoundUDPSocket(port: udpPortValue, enableReuseAndBroadcast: true)
        var createdReadSource: DispatchSourceRead?
        if let sock = boundUDPSocket {
            createdReadSource = LANUDPSocketHelper.attachReadSource(fd: sock.fd, queue: queue) { [weak self] in
                self?.drainInboundUDPProbesOnQueue()
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 1.5, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.broadcastUDPBeaconOnQueue(probeResponse: false)
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.handlePathUpdateOnQueue(path)
        }

        lock.lock()
        self.listener = nwListener
        self.udpSocketFD = boundUDPSocket?.fd ?? -1
        self.assignedUDPBeaconPort = boundUDPSocket?.boundPort
        self.udpReadSource = createdReadSource
        self.beaconTimer = timer
        self.pathMonitor = monitor
        self.lastPathSignature = nil
        self.isAdvertisingFlag = true
        lock.unlock()

        nwListener.start(queue: queue)
        timer.resume()
        monitor.start(queue: queue)
    }

    /// Triggers an immediate listener health check (restarting failed/waiting listeners) and broadcasts a fresh UDP beacon.
    public func refreshNetworkState() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.isAdvertisingFlag else {
                self.lock.unlock()
                return
            }
            let currentState = self.listener?.state
            let meta = self.currentMetadata
            let activeListener = self.listener
            let needsRestart: Bool
            if activeListener == nil {
                needsRestart = true
            } else if let currentState {
                switch currentState {
                case .failed, .waiting, .cancelled:
                    needsRestart = true
                default:
                    needsRestart = false
                }
            } else {
                needsRestart = false
            }
            if needsRestart {
                self.restartBonjourListenerLocked()
            }
            self.lock.unlock()

            if !needsRestart {
                activeListener?.service = Self.makeBonjourService(for: meta)
            }
            self.broadcastUDPBeaconOnQueue(probeResponse: false)
        }
    }

    /// Updates the advertised iPhone display name immediately on Bonjour TXT & service descriptor.
    public func updateDisplayName(_ newDisplayName: String, pairedMacHint: String? = nil) {
        let cleaned = newDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        lock.lock()
        currentMetadata.displayName = cleaned
        if let pairedMacHint {
            currentMetadata.pairedMacHint = pairedMacHint
        }
        let updatedMeta = currentMetadata
        let activeListener = listener
        lock.unlock()

        queue.async { [weak self] in
            activeListener?.service = Self.makeBonjourService(for: updatedMeta)
            self?.broadcastUDPBeaconOnQueue(probeResponse: false)
        }
    }

    public func updatePairedMacHint(_ hint: String?) {
        lock.lock()
        currentMetadata.pairedMacHint = hint
        let updatedMeta = currentMetadata
        let activeListener = listener
        lock.unlock()

        queue.async { [weak self] in
            activeListener?.service = Self.makeBonjourService(for: updatedMeta)
            self?.broadcastUDPBeaconOnQueue(probeResponse: false)
        }
    }

    public func stop() {
        lock.lock()
        let activeListener = listener
        let activeMonitor = pathMonitor
        let activeTimer = beaconTimer
        let activeReadSource = udpReadSource
        listener = nil
        pathMonitor = nil
        beaconTimer = nil
        udpReadSource = nil
        udpSocketFD = -1
        assignedPort = nil
        assignedUDPBeaconPort = nil
        lastPathSignature = nil
        isAdvertisingFlag = false
        lock.unlock()

        activeListener?.cancel()
        activeMonitor?.cancel()
        activeTimer?.cancel()
        activeReadSource?.cancel()
    }

    private func makeConfiguredListener(meta: BonjourPeerTXTMetadata, portValue: UInt16) throws -> NWListener {
        let params = NetworkRoutePolicy.makeTCPParameters()
        let nwListener: NWListener
        if portValue == 0 {
            nwListener = try NWListener(using: params)
        } else {
            guard let nwPort = NWEndpoint.Port(rawValue: portValue) else {
                throw URLError(.badURL)
            }
            nwListener = try NWListener(using: params, on: nwPort)
        }

        nwListener.service = Self.makeBonjourService(for: meta)

        nwListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let boundPort = nwListener.port?.rawValue
                self.lock.lock()
                guard self.listener === nwListener else {
                    self.lock.unlock()
                    return
                }
                self.assignedPort = boundPort
                let readyCallback = self.onReadyPort
                self.lock.unlock()
                if let p = boundPort {
                    readyCallback?(p)
                }
                self.broadcastUDPBeaconOnQueue(probeResponse: false)

            case .failed:
                self.lock.lock()
                let isCurrent = (self.listener === nwListener) && self.isAdvertisingFlag
                if isCurrent && self.requestedPort == 0 {
                    // Clear previous ephemeral port so fallback restart binds a fresh available port.
                    self.assignedPort = nil
                }
                self.lock.unlock()
                if isCurrent {
                    self.queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.lock.lock()
                        if self?.isAdvertisingFlag == true, self?.listener === nwListener {
                            self?.restartBonjourListenerLocked()
                        }
                        self?.lock.unlock()
                    }
                }

            default:
                break
            }
        }

        nwListener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.lock()
            let handler = self.onIncomingConnection
            self.lock.unlock()
            handler?(connection)
        }

        return nwListener
    }

    private func restartBonjourListenerLocked() {
        guard isAdvertisingFlag else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if listener != nil && (now - lastListenerRestartMonotonic) < 0.5 {
            return
        }
        lastListenerRestartMonotonic = now

        let oldListener = listener
        let meta = currentMetadata
        let targetPort = assignedPort ?? requestedPort

        let newListener: NWListener
        if let created = try? makeConfiguredListener(meta: meta, portValue: targetPort) {
            newListener = created
        } else if targetPort != 0, let fallback = try? makeConfiguredListener(meta: meta, portValue: 0) {
            assignedPort = nil
            newListener = fallback
        } else {
            return
        }

        listener = newListener
        queue.async {
            oldListener?.cancel()
            newListener.start(queue: self.queue)
        }
    }

    private func handlePathUpdateOnQueue(_ path: NWPath) {
        let sig = LANUDPSocketHelper.pathSignature(for: path)
        lock.lock()
        guard isAdvertisingFlag else {
            lock.unlock()
            return
        }
        let previousSig = lastPathSignature
        lastPathSignature = sig
        let isInitial = (previousSig == nil)
        let changed = !isInitial && (previousSig != sig)
        let listenerState = listener?.state
        let needsRestart: Bool
        if listener == nil {
            needsRestart = true
        } else if let listenerState {
            switch listenerState {
            case .failed, .waiting, .cancelled:
                needsRestart = true
            default:
                needsRestart = false
            }
        } else {
            needsRestart = false
        }
        if (changed || path.status == .satisfied) && needsRestart {
            restartBonjourListenerLocked()
        }
        lock.unlock()

        if path.status == .satisfied || changed {
            broadcastUDPBeaconOnQueue(probeResponse: false)
        }
    }

    private func drainInboundUDPProbesOnQueue() {
        lock.lock()
        let fd = udpSocketFD
        let active = isAdvertisingFlag
        lock.unlock()
        guard active, fd >= 0 else { return }

        var shouldReplyTo: [sockaddr_in] = []
        LANUDPSocketHelper.drainDatagrams(from: fd) { data, _, senderAddr in
            guard let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  text == LANPresenceBeaconPacket.discoverProbeToken else {
                return
            }
            shouldReplyTo.append(senderAddr)
        }

        guard !shouldReplyTo.isEmpty else { return }
        guard let unicastPayload = makeEncodedBeaconPayload(probeResponse: true) else { return }
        for addr in shouldReplyTo {
            LANUDPSocketHelper.sendDatagram(unicastPayload, over: fd, toSockAddr: addr)
        }
        broadcastUDPBeaconOnQueue(probeResponse: false)
    }

    private func broadcastUDPBeaconOnQueue(probeResponse: Bool) {
        lock.lock()
        let active = isAdvertisingFlag
        let fd = udpSocketFD
        let udpPort = assignedUDPBeaconPort ?? requestedUDPBeaconPort
        lock.unlock()
        guard active, fd >= 0, udpPort > 0 else { return }
        guard let payload = makeEncodedBeaconPayload(probeResponse: probeResponse) else { return }

        let targets = NetworkRoutePolicy.localIPv4BroadcastTargets()
        var destinations: [String] = []
        for entry in targets where !destinations.contains(entry.broadcast) {
            destinations.append(entry.broadcast)
        }
        if !destinations.contains("255.255.255.255") {
            destinations.append("255.255.255.255")
        }
        if targets.isEmpty && !destinations.contains("127.0.0.1") {
            destinations.append("127.0.0.1")
        }

        for host in destinations {
            LANUDPSocketHelper.sendDatagram(payload, over: fd, toHost: host, port: udpPort)
        }
    }

    private func makeEncodedBeaconPayload(probeResponse: Bool) -> Data? {
        lock.lock()
        let meta = currentMetadata
        let tcpPort = assignedPort
        lock.unlock()

        guard let tcpPort, tcpPort > 0 else { return nil }
        let packet = LANPresenceBeaconPacket(
            deviceID: meta.deviceID,
            displayName: meta.displayName,
            protocolVersion: meta.protocolVersion,
            pairedMacHint: meta.pairedMacHint,
            tcpPort: tcpPort,
            ipv4Addresses: NetworkRoutePolicy.localRoutableIPv4Addresses(),
            probeResponse: probeResponse
        )
        return try? JSONEncoder().encode(packet)
    }

    private static func makeBonjourService(for meta: BonjourPeerTXTMetadata) -> NWListener.Service {
        // Include display name in service instance name (truncated safely to <= 63 UTF-8 bytes per RFC 6763)
        let prefix = String(meta.displayName.prefix(40))
        let suffix = String(meta.deviceID.suffix(8))
        let instanceName = "\(prefix)-\(suffix)"
        return NWListener.Service(
            name: instanceName,
            type: StudioConstants.bonjourServiceType,
            domain: nil,
            txtRecord: meta.toNWTXTRecord()
        )
    }
}

// MARK: - Bonjour Discovery Service (Mac / Browser Side)

public final class BonjourDiscoveryService: @unchecked Sendable {
    private static let udpBeaconExpirySeconds: Double = 6.5

    private struct BonjourCachedResult {
        var metadata: BonjourPeerTXTMetadata
        var serviceName: String
        var routes: [DiscoveredPeerRoute]
        var lastMetadataChangeMonotonic: Double
    }

    private struct UDPCachedBeacon {
        var packet: LANPresenceBeaconPacket
        var candidateIPs: [String]
        var lastSeenMonotonic: Double
    }

    private let queue = DispatchQueue(label: "com.pashamac.iphonestudio.bonjour.browser")
    private let lock = NSLock()
    private let udpBeaconPort: UInt16

    private var isDiscoveringFlag: Bool = false
    private var browser: NWBrowser?
    private var udpListenFD: Int32 = -1
    private var udpListenReadSource: DispatchSourceRead?
    private var udpProbeFD: Int32 = -1
    private var udpProbeReadSource: DispatchSourceRead?
    private var probeTimer: DispatchSourceTimer?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?

    private var bonjourResultsByDeviceID: [String: BonjourCachedResult] = [:]
    private var udpBeaconsByDeviceID: [String: UDPCachedBeacon] = [:]
    private var discoveredPeersStorage: [DiscoveredStudioPeer] = []

    public var onPeersChanged: (@Sendable ([DiscoveredStudioPeer]) -> Void)?

    public init(udpBeaconPort: UInt16 = BonjourAdvertiserService.defaultUDPBeaconPort) {
        self.udpBeaconPort = udpBeaconPort
    }

    deinit {
        stop()
    }

    public var discoveredPeers: [DiscoveredStudioPeer] {
        lock.lock()
        defer { lock.unlock() }
        return discoveredPeersStorage
    }

    public func start() {
        lock.lock()
        if isDiscoveringFlag {
            lock.unlock()
            return
        }
        let targetUDPPort = udpBeaconPort
        lock.unlock()

        let nwBrowser = makeConfiguredBrowser()

        let listenSocket = (targetUDPPort > 0)
            ? (try? LANUDPSocketHelper.makeBoundUDPSocket(port: targetUDPPort, enableReuseAndBroadcast: true))
            : nil
        var listenSource: DispatchSourceRead?
        if let listenSocket {
            listenSource = LANUDPSocketHelper.attachReadSource(fd: listenSocket.fd, queue: queue) { [weak self] in
                self?.drainInboundUDPPacketsOnQueue(fd: listenSocket.fd)
            }
        }

        let probeSocket = try? LANUDPSocketHelper.makeBoundUDPSocket(port: 0, enableReuseAndBroadcast: true)
        var probeSource: DispatchSourceRead?
        if let probeSocket {
            probeSource = LANUDPSocketHelper.attachReadSource(fd: probeSocket.fd, queue: queue) { [weak self] in
                self?.drainInboundUDPPacketsOnQueue(fd: probeSocket.fd)
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.02, repeating: 1.8, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.sendDiscoverProbesOnQueue()
            self?.pruneExpiredUDPBeaconsAndRebuildOnQueue()
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.handlePathUpdateOnQueue(path)
        }

        lock.lock()
        self.isDiscoveringFlag = true
        self.browser = nwBrowser
        self.udpListenFD = listenSocket?.fd ?? -1
        self.udpListenReadSource = listenSource
        self.udpProbeFD = probeSocket?.fd ?? -1
        self.udpProbeReadSource = probeSource
        self.probeTimer = timer
        self.pathMonitor = monitor
        self.lastPathSignature = nil
        lock.unlock()

        nwBrowser.start(queue: queue)
        timer.resume()
        monitor.start(queue: queue)

        queue.async { [weak self] in
            self?.sendDiscoverProbesOnQueue()
        }
    }

    /// Triggers immediate UDP LAN discovery probes and restarts a failed/cancelled `NWBrowser`.
    public func refreshNow() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.isDiscoveringFlag else {
                self.lock.unlock()
                return
            }
            let browserState = self.browser?.state
            let shouldRestartBrowser: Bool
            if self.browser == nil {
                shouldRestartBrowser = true
            } else if let browserState {
                switch browserState {
                case .failed, .cancelled:
                    shouldRestartBrowser = true
                default:
                    shouldRestartBrowser = false
                }
            } else {
                shouldRestartBrowser = false
            }
            if shouldRestartBrowser {
                self.restartBrowserLocked(clearCachedBonjour: false)
            }
            self.lock.unlock()

            self.sendDiscoverProbesOnQueue()
            self.pruneExpiredUDPBeaconsAndRebuildOnQueue()
        }
    }

    public func stop() {
        lock.lock()
        let activeBrowser = browser
        let activeMonitor = pathMonitor
        let activeTimer = probeTimer
        let activeListenSource = udpListenReadSource
        let activeProbeSource = udpProbeReadSource
        browser = nil
        pathMonitor = nil
        probeTimer = nil
        udpListenReadSource = nil
        udpProbeReadSource = nil
        udpListenFD = -1
        udpProbeFD = -1
        lastPathSignature = nil
        isDiscoveringFlag = false
        bonjourResultsByDeviceID.removeAll()
        udpBeaconsByDeviceID.removeAll()
        discoveredPeersStorage = []
        lock.unlock()

        activeBrowser?.cancel()
        activeMonitor?.cancel()
        activeTimer?.cancel()
        activeListenSource?.cancel()
        activeProbeSource?.cancel()
    }

    private func makeConfiguredBrowser() -> NWBrowser {
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: StudioConstants.bonjourServiceType,
            domain: nil
        )
        let params = NetworkRoutePolicy.makeBonjourBrowseParameters()
        let nwBrowser = NWBrowser(for: descriptor, using: params)

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.lock.lock()
            let isCurrent = (self.browser === nwBrowser) && self.isDiscoveringFlag
            self.lock.unlock()
            guard isCurrent else { return }
            self.processBrowseResults(results)
        }

        nwBrowser.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .failed = state {
                self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let shouldRestart = self.isDiscoveringFlag && (self.browser === nwBrowser)
                    if shouldRestart {
                        self.restartBrowserLocked(clearCachedBonjour: false)
                    }
                    self.lock.unlock()
                }
            }
        }

        return nwBrowser
    }

    private func restartBrowserLocked(clearCachedBonjour: Bool) {
        guard isDiscoveringFlag else { return }
        let oldBrowser = browser
        if clearCachedBonjour {
            bonjourResultsByDeviceID.removeAll()
        }
        let newBrowser = makeConfiguredBrowser()
        browser = newBrowser
        queue.async {
            oldBrowser?.cancel()
            newBrowser.start(queue: self.queue)
        }
    }

    private func handlePathUpdateOnQueue(_ path: NWPath) {
        let sig = LANUDPSocketHelper.pathSignature(for: path)
        lock.lock()
        guard isDiscoveringFlag else {
            lock.unlock()
            return
        }
        let previousSig = lastPathSignature
        lastPathSignature = sig
        let changed = (previousSig != nil) && (previousSig != sig)
        if changed {
            restartBrowserLocked(clearCachedBonjour: true)
        }
        lock.unlock()

        if changed {
            rebuildAndPublishPeersOnQueue()
        }
        sendDiscoverProbesOnQueue()
    }

    private func sendDiscoverProbesOnQueue() {
        lock.lock()
        let active = isDiscoveringFlag
        let probeFD = (udpProbeFD >= 0) ? udpProbeFD : udpListenFD
        let targetPort = udpBeaconPort
        lock.unlock()
        guard active, probeFD >= 0, targetPort > 0 else { return }

        let probeData = Data(LANPresenceBeaconPacket.discoverProbeToken.utf8)
        let targets = NetworkRoutePolicy.localIPv4BroadcastTargets()
        var destinations: [String] = []
        for entry in targets where !destinations.contains(entry.broadcast) {
            destinations.append(entry.broadcast)
        }
        for fallbackHost in ["255.255.255.255", "127.0.0.1"] where !destinations.contains(fallbackHost) {
            destinations.append(fallbackHost)
        }

        for host in destinations {
            LANUDPSocketHelper.sendDatagram(probeData, over: probeFD, toHost: host, port: targetPort)
        }
    }

    private func drainInboundUDPPacketsOnQueue(fd: Int32) {
        lock.lock()
        let isValidSocket = isDiscoveringFlag && (fd >= 0) && (fd == udpListenFD || fd == udpProbeFD)
        lock.unlock()
        guard isValidSocket else { return }

        var receivedPackets: [(packet: LANPresenceBeaconPacket, sourceIP: String)] = []

        LANUDPSocketHelper.drainDatagrams(from: fd) { data, sourceIP, _ in
            guard data.first == UInt8(ascii: "{"),
                  let packet = try? JSONDecoder().decode(LANPresenceBeaconPacket.self, from: data),
                  !packet.deviceID.isEmpty,
                  packet.tcpPort > 0 else {
                return
            }
            receivedPackets.append((packet: packet, sourceIP: sourceIP))
        }

        guard !receivedPackets.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        guard isDiscoveringFlag else {
            lock.unlock()
            return
        }
        for item in receivedPackets {
            var candidateIPs: [String] = []
            if !item.sourceIP.isEmpty && item.sourceIP != "0.0.0.0" {
                candidateIPs.append(item.sourceIP)
            }
            for addr in item.packet.ipv4Addresses where !addr.isEmpty && addr != "0.0.0.0" {
                if !candidateIPs.contains(addr) {
                    candidateIPs.append(addr)
                }
            }
            udpBeaconsByDeviceID[item.packet.deviceID] = UDPCachedBeacon(
                packet: item.packet,
                candidateIPs: candidateIPs,
                lastSeenMonotonic: now
            )
        }
        lock.unlock()

        rebuildAndPublishPeersOnQueue()
    }

    private func processBrowseResults(_ results: Set<NWBrowser.Result>) {
        var groupedMetadata: [String: BonjourPeerTXTMetadata] = [:]
        var groupedServiceName: [String: String] = [:]
        var groupedRoutes: [String: [DiscoveredPeerRoute]] = [:]

        for result in results {
            let serviceName: String
            if case let .service(name, _, _, _) = result.endpoint {
                serviceName = name
            } else {
                serviceName = result.endpoint.debugDescription
            }

            let meta: BonjourPeerTXTMetadata
            if case let .bonjour(txtRecord) = result.metadata {
                meta = BonjourPeerTXTMetadata.fromNWTXTRecord(txtRecord, fallbackServiceName: serviceName)
            } else {
                meta = BonjourPeerTXTMetadata(deviceID: serviceName, displayName: serviceName)
            }

            let categories = result.interfaces.map { RouteInterfaceCategory.classify($0) }
            let bestCategory = NetworkRoutePolicy.selectBestCategory(from: categories)

            groupedMetadata[meta.deviceID] = meta
            groupedServiceName[meta.deviceID] = serviceName
            groupedRoutes[meta.deviceID, default: []].append(
                DiscoveredPeerRoute(endpoint: result.endpoint, interfaceCategory: bestCategory)
            )
        }

        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard isDiscoveringFlag else {
            lock.unlock()
            return
        }
        var nextBonjourMap: [String: BonjourCachedResult] = [:]
        for devID in groupedMetadata.keys {
            guard let meta = groupedMetadata[devID] else { continue }
            let svc = groupedServiceName[devID] ?? devID
            let routes = groupedRoutes[devID] ?? []
            let existing = bonjourResultsByDeviceID[devID]
            let metadataChanged = (existing?.metadata != meta)
            let changeTimestamp = metadataChanged ? now : (existing?.lastMetadataChangeMonotonic ?? now)
            nextBonjourMap[devID] = BonjourCachedResult(
                metadata: meta,
                serviceName: svc,
                routes: routes,
                lastMetadataChangeMonotonic: changeTimestamp
            )
        }
        bonjourResultsByDeviceID = nextBonjourMap
        lock.unlock()

        rebuildAndPublishPeersOnQueue()
    }

    private func pruneExpiredUDPBeaconsAndRebuildOnQueue() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard isDiscoveringFlag else {
            lock.unlock()
            return
        }
        let expiredKeys = udpBeaconsByDeviceID.compactMap { key, value in
            (now - value.lastSeenMonotonic) > Self.udpBeaconExpirySeconds ? key : nil
        }
        guard !expiredKeys.isEmpty else {
            lock.unlock()
            return
        }
        for key in expiredKeys {
            udpBeaconsByDeviceID.removeValue(forKey: key)
        }
        lock.unlock()

        rebuildAndPublishPeersOnQueue()
    }

    private func rebuildAndPublishPeersOnQueue() {
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        guard isDiscoveringFlag else {
            lock.unlock()
            return
        }

        udpBeaconsByDeviceID = udpBeaconsByDeviceID.filter { _, entry in
            (now - entry.lastSeenMonotonic) <= Self.udpBeaconExpirySeconds
        }

        let allDeviceIDs = Set(bonjourResultsByDeviceID.keys).union(udpBeaconsByDeviceID.keys).sorted()
        var mergedPeers: [DiscoveredStudioPeer] = []

        for devID in allDeviceIDs {
            let bonjourEntry = bonjourResultsByDeviceID[devID]
            let udpEntry = udpBeaconsByDeviceID[devID]

            let meta: BonjourPeerTXTMetadata
            if let bonjourEntry, let udpEntry {
                meta = (udpEntry.lastSeenMonotonic >= bonjourEntry.lastMetadataChangeMonotonic)
                    ? udpEntry.packet.toBonjourMetadata()
                    : bonjourEntry.metadata
            } else if let udpEntry {
                meta = udpEntry.packet.toBonjourMetadata()
            } else if let bonjourEntry {
                meta = bonjourEntry.metadata
            } else {
                continue
            }

            let svcName = bonjourEntry?.serviceName ?? Self.defaultServiceName(for: meta)
            var routes: [DiscoveredPeerRoute] = bonjourEntry?.routes ?? []

            if let udpEntry, let nwPort = NWEndpoint.Port(rawValue: udpEntry.packet.tcpPort) {
                for ip in udpEntry.candidateIPs {
                    let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(ip), port: nwPort)
                    if !routes.contains(where: { $0.endpoint == endpoint }) {
                        let cat = NetworkRoutePolicy.classifyIPv4RouteCategory(ip)
                        routes.append(DiscoveredPeerRoute(endpoint: endpoint, interfaceCategory: cat))
                    }
                }
            }

            mergedPeers.append(
                DiscoveredStudioPeer(
                    metadata: meta,
                    serviceName: svcName,
                    routes: routes
                )
            )
        }

        let changed = (mergedPeers != discoveredPeersStorage)
        if changed {
            discoveredPeersStorage = mergedPeers
        }
        let callback = changed ? onPeersChanged : nil
        lock.unlock()

        callback?(mergedPeers)
    }

    private static func defaultServiceName(for meta: BonjourPeerTXTMetadata) -> String {
        let prefix = String(meta.displayName.prefix(40))
        let suffix = String(meta.deviceID.suffix(8))
        return "\(prefix)-\(suffix)"
    }
}

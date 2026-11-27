import Foundation
import Darwin

private func makeNonBlockingLoopbackUDPSocket() throws -> (fd: Int32, port: UInt16) {
    let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { throw LANVidError.socketFailed("socket() errno \(errno)") }
    var bufBytes: Int32 = 4 * 1024 * 1024, noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufBytes, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufBytes, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    let curFlags = Darwin.fcntl(fd, F_GETFL, 0)
    if curFlags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, curFlags | O_NONBLOCK) }

    var bindAddr = sockaddr_in()
    bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    bindAddr.sin_family = sa_family_t(AF_INET)
    bindAddr.sin_port = 0
    inet_pton(AF_INET, "127.0.0.1", &bindAddr.sin_addr)
    let bindRC = withUnsafePointer(to: &bindAddr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bindRC == 0 else {
        let code = errno; Darwin.close(fd)
        throw LANVidError.socketFailed("bind(127.0.0.1:0) errno \(code)")
    }

    var boundAddr = sockaddr_in(), addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameRC = withUnsafeMutablePointer(to: &boundAddr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &addrLen) }
    }
    guard nameRC == 0 else {
        let code = errno; Darwin.close(fd)
        throw LANVidError.socketFailed("getsockname() errno \(code)")
    }
    return (fd, UInt16(bigEndian: boundAddr.sin_port))
}

private func sendLoopbackDatagram(_ data: Data, over fd: Int32, toPort port: UInt16) {
    guard fd >= 0, port > 0, !data.isEmpty else { return }
    var dst = sockaddr_in()
    dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    dst.sin_family = sa_family_t(AF_INET)
    dst.sin_port = port.bigEndian
    inet_pton(AF_INET, "127.0.0.1", &dst.sin_addr)
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = withUnsafePointer(to: &dst) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.sendto(fd, base, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

public final class LANVidSenderLocalRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.relay.tx", qos: .userInteractive)
    private var readSource: DispatchSourceRead?
    private var socketFD: Int32 = -1
    private var readScratch = [UInt8](repeating: 0, count: 4096)
    private var localPortValue: UInt16 = 0
    private var senderSourcePortValue: UInt16 = 0
    private var onOutboundValue: (@Sendable (Data) -> Void)?

    public private(set) var outboundDatagramsCount: UInt64 = 0
    public private(set) var returnDatagramsCount: UInt64 = 0

    public var localPort: UInt16 { lock.withLock { localPortValue } }
    public var senderSourcePort: UInt16 { lock.withLock { senderSourcePortValue } }
    public var onOutboundDatagram: (@Sendable (Data) -> Void)? {
        get { lock.withLock { onOutboundValue } }
        set { lock.withLock { onOutboundValue = newValue } }
    }
    public init() {}
    deinit { stop() }

    public func start() throws {
        stop()
        let (fd, port) = try makeNonBlockingLoopbackUDPSocket()
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        src.setEventHandler { [weak self] in self?.drainSenderDatagrams(fd: fd, myPort: port) }
        src.setCancelHandler { Darwin.close(fd) }
        lock.withLock { socketFD = fd; localPortValue = port; senderSourcePortValue = 0; readSource = src }
        src.resume()
    }
    public func stop() {
        let src: DispatchSourceRead? = lock.withLock {
            socketFD = -1; localPortValue = 0; senderSourcePortValue = 0
            let s = readSource; readSource = nil; return s
        }
        src?.cancel()
    }
    public func deliverReturnDatagramFromReceiver(_ data: Data) {
        let (fd, dstPort) = lock.withLock { (socketFD, senderSourcePortValue) }
        guard fd >= 0, dstPort > 0, !data.isEmpty else { return }
        sendLoopbackDatagram(data, over: fd, toPort: dstPort)
        lock.withLock { returnDatagramsCount &+= 1 }
    }

    private func drainSenderDatagrams(fd: Int32, myPort: UInt16) {
        while lock.withLock({ socketFD == fd }) {
            var srcAddr = sockaddr_in(), srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = readScratch.withUnsafeMutableBufferPointer { buf -> Int in
                withUnsafeMutablePointer(to: &srcAddr) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, buf.baseAddress, buf.count, 0, $0, &srcLen) }
                }
            }
            guard n > 0 else { break }
            let srcPort = UInt16(bigEndian: srcAddr.sin_port)
            guard srcPort > 0, srcPort != myPort else { continue }
            let payload = Data(readScratch.prefix(n))
            let cb = lock.withLock { () -> (@Sendable (Data) -> Void)? in
                senderSourcePortValue = srcPort; outboundDatagramsCount &+= 1; return onOutboundValue
            }
            cb?(payload)
        }
    }
}

public final class LANVidReceiverLocalRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.pashamac.iphonestudio.lanvid.relay.rx", qos: .userInteractive)
    private var readSource: DispatchSourceRead?
    private var socketFD: Int32 = -1
    private var readScratch = [UInt8](repeating: 0, count: 4096)
    public let targetReceiverPort: UInt16
    private var localPortValue: UInt16 = 0
    private var onReturnValue: (@Sendable (Data) -> Void)?

    public private(set) var inboundDatagramsCount: UInt64 = 0
    public private(set) var returnDatagramsCount: UInt64 = 0

    public var localPort: UInt16 { lock.withLock { localPortValue } }
    public var onReturnDatagramToSender: (@Sendable (Data) -> Void)? {
        get { lock.withLock { onReturnValue } }
        set { lock.withLock { onReturnValue = newValue } }
    }
    public init(targetReceiverPort: UInt16) { self.targetReceiverPort = targetReceiverPort }
    deinit { stop() }

    public func start() throws {
        stop()
        let (fd, port) = try makeNonBlockingLoopbackUDPSocket()
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        src.setEventHandler { [weak self] in self?.drainReceiverReturnDatagrams(fd: fd) }
        src.setCancelHandler { Darwin.close(fd) }
        lock.withLock { socketFD = fd; localPortValue = port; readSource = src }
        src.resume()
    }
    public func stop() {
        let src: DispatchSourceRead? = lock.withLock {
            socketFD = -1; localPortValue = 0
            let s = readSource; readSource = nil; return s
        }
        src?.cancel()
    }
    public func deliverInboundDatagramFromSender(_ data: Data) {
        let fd = lock.withLock { socketFD }
        guard fd >= 0, targetReceiverPort > 0, !data.isEmpty else { return }
        sendLoopbackDatagram(data, over: fd, toPort: targetReceiverPort)
        lock.withLock { inboundDatagramsCount &+= 1 }
    }

    private func drainReceiverReturnDatagrams(fd: Int32) {
        while lock.withLock({ socketFD == fd }) {
            var srcAddr = sockaddr_in(), srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = readScratch.withUnsafeMutableBufferPointer { buf -> Int in
                withUnsafeMutablePointer(to: &srcAddr) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, buf.baseAddress, buf.count, 0, $0, &srcLen) }
                }
            }
            guard n > 0 else { break }
            let payload = Data(readScratch.prefix(n))
            let cb = lock.withLock { () -> (@Sendable (Data) -> Void)? in returnDatagramsCount &+= 1; return onReturnValue }
            cb?(payload)
        }
    }
}

#if canImport(Darwin) || canImport(Glibc)
#if canImport(Darwin)
import Darwin
import os
#else
import Glibc
#endif
import Dispatch

// Darwin と glibc で型の違う定数をそろえる。glibc では SOCK_DGRAM が列挙型（__socket_type）、IPPROTO_* が Int で来る
#if canImport(Darwin)
private let datagramSocket = SOCK_DGRAM
#else
private let datagramSocket = Int32(SOCK_DGRAM.rawValue)
#endif
private let udpProtocol = Int32(IPPROTO_UDP)
private let ipLevel = Int32(IPPROTO_IP)

/// ファイルを閉じる。`UDPSocket.close()` と名前がぶつかるので、モジュール名を付けて呼ぶ
private func closeDescriptor(_ descriptor: Int32) {
#if canImport(Darwin)
    Darwin.close(descriptor)
#else
    Glibc.close(descriptor)
#endif
}

/// IPv4 アドレス。`s_addr` をネットワークバイトオーダーのまま持つ。並べる順は数としての順（192.0.2.9 は 192.0.2.10 より前）
public struct IPv4Host: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let networkOrder: in_addr_t

    public init(_ address: in_addr) {
        networkOrder = address.s_addr
    }

    /// ホストバイトオーダーの数から作る（`0xC000_0201` は 192.0.2.1）
    public init(numericValue: UInt32) {
        networkOrder = in_addr_t(numericValue.bigEndian)
    }

    /// ホストバイトオーダーの数（192.0.2.1 は `0xC000_0201`）。サブネットの計算に使う
    public var numericValue: UInt32 { UInt32(bigEndian: UInt32(networkOrder)) }

    public static func < (lhs: IPv4Host, rhs: IPv4Host) -> Bool { lhs.numericValue < rhs.numericValue }

    public init?(_ dotted: String) {
        var address = in_addr()
        guard inet_pton(AF_INET, dotted, &address) == 1 else { return nil }
        networkOrder = address.s_addr
    }

    public var inAddr: in_addr { in_addr(s_addr: networkOrder) }

    public var isMulticast: Bool { (UInt32(bigEndian: networkOrder) >> 28) == 0xE }

    /// 255.255.255.255
    public var isLimitedBroadcast: Bool { networkOrder == INADDR_BROADCAST }

    public var description: String {
        var address = inAddr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else { return "?" }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    public static let any = IPv4Host(in_addr(s_addr: INADDR_ANY))

    /// ECHONET Lite のマルチキャストアドレス
    public static let echonetMulticast = IPv4Host("224.0.23.0")!
}

public struct IPv4Endpoint: Hashable, Sendable, CustomStringConvertible {
    public var host: IPv4Host
    public var port: UInt16

    public init(host: IPv4Host, port: UInt16) {
        self.host = host
        self.port = port
    }

    public var description: String { "\(host):\(port)" }

    /// ECHONET Lite の UDP ポート。要求、応答、通知のどれも宛先はここ（規格書 第2部 §1.2）
    public static let echonetPort: UInt16 = 3610
}

public struct IPv4Interface: Hashable, Sendable {
    public var name: String
    public var index: UInt32
    public var address: IPv4Host
    /// サブネットマスク。取れなければ nil
    public var netmask: IPv4Host?
    /// ブロードキャストのできるインターフェース（`IFF_BROADCAST`。Wi-Fi や有線）なら、そのブロードキャストアドレス
    public var broadcast: IPv4Host?
    /// `IFF_UP`
    public var isUp: Bool
    /// `IFF_LOOPBACK`
    public var isLoopback: Bool
    /// `IFF_POINTOPOINT`（VPN の `utun`、携帯の `pdp_ip` など）
    public var isPointToPoint: Bool

    public init(
        name: String, index: UInt32 = 0, address: IPv4Host, netmask: IPv4Host?, broadcast: IPv4Host?,
        isUp: Bool = true, isLoopback: Bool = false, isPointToPoint: Bool = false
    ) {
        self.name = name
        self.index = index
        self.address = address
        self.netmask = netmask
        self.broadcast = broadcast
        self.isUp = isUp
        self.isLoopback = isLoopback
        self.isPointToPoint = isPointToPoint
    }
}

public enum NetworkInterface {
    /// IPv4 アドレスを持つインターフェースの一覧（`getifaddrs` の順）。ループバックや止まっているものも含む
    public static func ipv4Interfaces() -> [IPv4Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var result: [IPv4Interface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            // ブロードキャストアドレスは、Darwin では ifa_dstaddr に入る（ifa_broadaddr はその別名のマクロ）。
            // glibc では共用体 ifa_ifu の ifu_broadaddr に入る（ifa_broadaddr はそれを指すマクロで、Swift からは見えない）
#if canImport(Darwin)
            let broadcastAddress = entry.ifa_dstaddr
#else
            let broadcastAddress = entry.ifa_ifu.ifu_broadaddr
#endif
            var broadcast: IPv4Host?
            if entry.ifa_flags & UInt32(IFF_BROADCAST) != 0, let destination = broadcastAddress,
               destination.pointee.sa_family == sa_family_t(AF_INET) {
                broadcast = ipv4Host(destination)
            }
            result.append(IPv4Interface(
                name: String(cString: entry.ifa_name),
                index: if_nametoindex(entry.ifa_name),
                address: ipv4Host(address),
                netmask: entry.ifa_netmask.map(netmask),
                broadcast: broadcast,
                isUp: entry.ifa_flags & UInt32(IFF_UP) != 0,
                isLoopback: entry.ifa_flags & UInt32(IFF_LOOPBACK) != 0,
                isPointToPoint: entry.ifa_flags & UInt32(IFF_POINTOPOINT) != 0
            ))
        }
        return result
    }

    /// `ifa_netmask` のアドレス部分
    ///
    /// Darwin（BSD）のネットマスクの sockaddr は、後ろの 0 のバイトを省いた短いもの（`sa_len` が 8 未満）や、
    /// `sa_family` が 0 のものが来ることがある。`sa_len` の分だけ読み、足りないバイトは 0 とする。
    /// glibc は常に `sockaddr_in` の長さで AF_INET を入れてくる
    private static func netmask(_ pointer: UnsafeMutablePointer<sockaddr>) -> IPv4Host {
#if canImport(Darwin)
        let raw = UnsafeRawPointer(pointer)
        let length = Int(raw.load(as: UInt8.self))  // sa_len
        let offset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr) ?? 4
        var value: UInt32 = 0
        for index in 0..<4 {
            let byte = offset + index < length ? raw.load(fromByteOffset: offset + index, as: UInt8.self) : 0
            value = value << 8 | UInt32(byte)
        }
        return IPv4Host(numericValue: value)
#else
        return ipv4Host(pointer)
#endif
    }

    /// インターフェース名（例 `bridge100`）から引く
    public static func ipv4Interface(named name: String) -> IPv4Interface? {
        ipv4Interfaces().first { $0.name == name }
    }

    private static func ipv4Host(_ address: UnsafeMutablePointer<sockaddr>) -> IPv4Host {
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPv4Host($0.pointee.sin_addr) }
    }
}

public struct SocketError: Error, CustomStringConvertible {
    public let operation: String
    public let code: Int32

    public init(_ operation: String, code: Int32 = errno) {
        self.operation = operation
        self.code = code
    }

    public var description: String { "\(operation): \(String(cString: strerror(code))) (errno \(code))" }
}

/// データグラムがどう届いたか
public enum Arrival: Sendable, Equatable, CustomStringConvertible {
    case unicast
    case multicast
    case broadcast
    /// 宛先アドレスが取れなかった
    case unknown

    public var description: String {
        switch self {
        case .unicast: "unicast"
        case .multicast: "multicast"
        case .broadcast: "broadcast"
        case .unknown: "?"
        }
    }

    /// 一斉同報（マルチキャストかブロードキャスト）への応答は、少し間をおいて返す（ガイドライン §2.4.1）
    public var isGroup: Bool { self == .multicast || self == .broadcast }
}

public struct Datagram: Sendable {
    public var bytes: [UInt8]
    public var source: IPv4Endpoint
    /// 宛先アドレス（Darwin は `IP_RECVDSTADDR`、Linux は `IP_PKTINFO` の `ipi_addr`）。取れなければ nil
    public var destination: IPv4Host?
    /// 届いたインターフェースの番号（Darwin は `IP_RECVIF`、Linux は `IP_PKTINFO` の `ipi_ifindex`）。取れなければ nil
    public var interfaceIndex: UInt32?

    public init(bytes: [UInt8], source: IPv4Endpoint, destination: IPv4Host?, interfaceIndex: UInt32? = nil) {
        self.bytes = bytes
        self.source = source
        self.destination = destination
        self.interfaceIndex = interfaceIndex
    }

    /// `broadcastAddresses` は、受け取ったホストのインターフェースのブロードキャストアドレス（255.255.255.255 は常にブロードキャスト）
    public func arrival(broadcastAddresses: Set<IPv4Host> = []) -> Arrival {
        guard let destination else { return .unknown }
        if destination.isMulticast { return .multicast }
        if destination.isLimitedBroadcast || broadcastAddresses.contains(destination) { return .broadcast }
        return .unicast
    }
}

/// BSD の UDP ソケット（CLAUDE.md「実装上の制約」）
///
/// `reusePort` が true なら、`SO_REUSEADDR` と `SO_REUSEPORT` を付けて、ほかのソケットと同じポートを分け合う。
/// false ならどちらも付けず、同じポートにほかのソケットが1つでもいれば、bind が EADDRINUSE で失敗する。
/// `SO_REUSEADDR` だけでも分け合えてしまうので、付けない。Darwin では、特定のアドレスに bind したソケットの横に 0.0.0.0 で bind でき、
/// ユニキャストはその特定のアドレスのソケットに届く（2026-09-27、macOS で確認）。Linux では、同じアドレスとポートに重ねて bind できる。
/// 送信も同じソケットから行うので、送信元ポートは bind したポートになる。
/// 受信は `DispatchSource` で、届いたデータグラムを宛先アドレスとインターフェースの番号つきで渡す。
public final class UDPSocket: @unchecked Sendable {
    public let localPort: UInt16

    private enum State {
        case open
        case receiving(DispatchSourceRead)
        case closed
    }

    private let descriptor: Int32
    private let state = Locked<State>(initialState: .open)

    public init(port: UInt16 = IPv4Endpoint.echonetPort, host: IPv4Host = .any, reusePort: Bool = true) throws(SocketError) {
        let descriptor = socket(AF_INET, datagramSocket, udpProtocol)
        guard descriptor >= 0 else { throw SocketError("socket") }
        do throws(SocketError) {
            if reusePort {
                try Self.setOption(descriptor, SOL_SOCKET, SO_REUSEADDR, Int32(1), "SO_REUSEADDR")
                try Self.setOption(descriptor, SOL_SOCKET, SO_REUSEPORT, Int32(1), "SO_REUSEPORT")
            }
            try Self.setOption(descriptor, SOL_SOCKET, SO_RCVBUF, Int32(256 * 1024), "SO_RCVBUF")
#if canImport(Darwin)
            try Self.setOption(descriptor, ipLevel, IP_RECVDSTADDR, Int32(1), "IP_RECVDSTADDR")
            try Self.setOption(descriptor, ipLevel, IP_RECVIF, Int32(1), "IP_RECVIF")
#else
            // Linux には IP_RECVDSTADDR と IP_RECVIF が無い。IP_PKTINFO が宛先アドレスとインターフェースの番号をまとめて渡す
            try Self.setOption(descriptor, ipLevel, IP_PKTINFO, Int32(1), "IP_PKTINFO")
#endif
            guard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0 else {
                throw SocketError("fcntl(O_NONBLOCK)")
            }
            var address = Self.socketAddress(IPv4Endpoint(host: host, port: port))
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else { throw SocketError("bind \(host):\(port)") }
            var boundAddress = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let named = withUnsafeMutablePointer(to: &boundAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
            }
            guard named == 0 else { throw SocketError("getsockname") }
            localPort = UInt16(bigEndian: boundAddress.sin_port)
        } catch {
            closeDescriptor(descriptor)
            throw error
        }
        self.descriptor = descriptor
    }

    deinit {
        close()
    }

    /// `group` に `interface` のアドレスで join する。IGMP snooping のあるネットワークでは、join しないとマルチキャストが届かない
    public func joinMulticastGroup(_ group: IPv4Host = .echonetMulticast, interface: IPv4Host) throws(SocketError) {
        let request = ip_mreq(imr_multiaddr: group.inAddr, imr_interface: interface.inAddr)
        try setOption(ipLevel, IP_ADD_MEMBERSHIP, request, "IP_ADD_MEMBERSHIP \(group) on \(interface)")
    }

    /// マルチキャストを送り出すインターフェースを、そのアドレスで指定する
    public func setMulticastInterface(_ interface: IPv4Host) throws(SocketError) {
        try setOption(ipLevel, IP_MULTICAST_IF, interface.inAddr, "IP_MULTICAST_IF \(interface)")
    }

    /// 自分が送ったマルチキャストを自分でも受け取るか
    public func setMulticastLoopback(_ enabled: Bool) throws(SocketError) {
        // BSD は u_char を取る。Linux の ip(7) は int と定めている（u_char も受け付ける）
#if canImport(Darwin)
        let value = UInt8(enabled ? 1 : 0)
#else
        let value = Int32(enabled ? 1 : 0)
#endif
        try setOption(ipLevel, IP_MULTICAST_LOOP, value, "IP_MULTICAST_LOOP")
    }

    public func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) throws(SocketError) {
        let descriptor = descriptor
        // 閉じたかどうかの確認と sendto を同じロックの中で行い、close と入れ違いにならないようにする
        let result: Result<Int, SocketError> = state.withLock { state in
            if case .closed = state { return .failure(SocketError("sendto \(endpoint)", code: EBADF)) }
            var address = Self.socketAddress(endpoint)
            let sent = bytes.withUnsafeBytes { buffer in
                withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(descriptor, buffer.baseAddress, buffer.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            return sent == bytes.count ? .success(sent) : .failure(SocketError("sendto \(endpoint)"))
        }
        if case .failure(let error) = result { throw error }
    }

    /// 受信を始める。`handler` は `queue` の上で呼ばれる。受信中か閉じた後の呼び出しは無視する
    public func startReceiving(on queue: DispatchQueue, handler: @escaping @Sendable (Datagram) -> Void) {
        let descriptor = descriptor
        state.withLock { state in
            guard case .open = state else { return }
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler {
                while let datagram = Self.receive(descriptor) {
                    handler(datagram)
                }
            }
            source.resume()
            state = .receiving(source)
        }
    }

    /// 何度呼んでもよい。2回目以降は何もしない
    public func close() {
        let previous = state.withLock { state -> State in
            defer { state = .closed }
            return state
        }
        let descriptor = descriptor
        switch previous {
        case .receiving(let source):
            // ソースが止まってからファイルを閉じる。先に閉じると、同じ番号で開かれた別のファイルを読んでしまう
            source.setCancelHandler { closeDescriptor(descriptor) }
            source.cancel()
        case .open:
            closeDescriptor(descriptor)
        case .closed:
            break
        }
    }

    // MARK: - 下請け

    private static func receive(_ descriptor: Int32) -> Datagram? {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var source = sockaddr_in()
        var control = [UInt8](repeating: 0, count: 128)
        let (received, controlLength): (Int, Int) = buffer.withUnsafeMutableBytes { bufferPointer in
            control.withUnsafeMutableBytes { controlPointer in
                withUnsafeMutablePointer(to: &source) { sourcePointer in
                    var vector = iovec(iov_base: bufferPointer.baseAddress, iov_len: bufferPointer.count)
                    return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                        // msg_iovlen と msg_controllen の型が、Darwin（Int32 と socklen_t）と glibc（どちらも size_t）で違う。
                        // フィールドごとに代入して、型はそれぞれに合わせる
                        var message = msghdr()
                        message.msg_name = UnsafeMutableRawPointer(sourcePointer)
                        message.msg_namelen = socklen_t(MemoryLayout<sockaddr_in>.size)
                        message.msg_iov = vectorPointer
                        message.msg_iovlen = 1
                        message.msg_control = controlPointer.baseAddress
                        message.msg_controllen = .init(controlPointer.count)
                        message.msg_flags = 0
                        let count = recvmsg(descriptor, &message, 0)
                        // 制御メッセージの長さは recvmsg が書き戻す
                        return (count, Int(message.msg_controllen))
                    }
                }
            }
        }
        // EAGAIN（読み切った）か、エラー。どちらでもこの回の読み出しは終える
        guard received >= 0 else { return nil }
        let endpoint = IPv4Endpoint(host: IPv4Host(source.sin_addr), port: UInt16(bigEndian: source.sin_port))
        let info = ControlInfo(control.prefix(controlLength))
        return Datagram(
            bytes: Array(buffer.prefix(received)),
            source: endpoint,
            destination: info.destination,
            interfaceIndex: info.interfaceIndex
        )
    }

    private static func socketAddress(_ endpoint: IPv4Endpoint) -> sockaddr_in {
        var address = sockaddr_in()
#if canImport(Darwin)
        // Linux の sockaddr_in には sin_len が無い
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
#endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = endpoint.port.bigEndian
        address.sin_addr = endpoint.host.inAddr
        return address
    }

    private func setOption<Value: BitwiseCopyable & Sendable>(
        _ level: Int32, _ name: Int32, _ value: Value, _ label: String
    ) throws(SocketError) {
        let descriptor = descriptor
        let result: SocketError? = state.withLock { state in
            if case .closed = state { return SocketError("setsockopt \(label)", code: EBADF) }
            do throws(SocketError) {
                try Self.setOption(descriptor, level, name, value, label)
                return nil
            } catch {
                return error
            }
        }
        if let result { throw result }
    }

    private static func setOption<Value: BitwiseCopyable>(
        _ descriptor: Int32, _ level: Int32, _ name: Int32, _ value: Value, _ label: String
    ) throws(SocketError) {
        let result = withUnsafeBytes(of: value) {
            setsockopt(descriptor, level, name, $0.baseAddress, socklen_t($0.count))
        }
        guard result == 0 else { throw SocketError("setsockopt \(label)") }
    }
}

/// `recvmsg` の制御メッセージから、宛先アドレスと届いたインターフェースの番号を取り出す
///
/// Darwin: `IP_RECVDSTADDR`（`in_addr`）と `IP_RECVIF`（`sockaddr_dl`）の2つで来る。CMSG_* マクロは 4 バイト境界にそろえ、
/// `cmsghdr` は 12 バイト（`cmsg_len` が socklen_t）。
/// `IP_RECVIF` の中身は `sockaddr_dl` だが、カーネルは名前などを省いた短いもの（8 バイト）を渡すことがあるので、
/// 先頭から 2 バイト目の `sdl_index`（u_short）だけを読む。
///
/// Linux: `IP_PKTINFO`（`in_pktinfo`）1つで来る。CMSG_* マクロは size_t（8 バイト）境界にそろえ、
/// `cmsghdr` は 16 バイト（`cmsg_len` が size_t）。
/// `in_pktinfo` は `ipi_ifindex`（int）、`ipi_spec_dst`、`ipi_addr` の順で、宛先には IP ヘッダの宛先である `ipi_addr` を使う。
/// `ipi_spec_dst` はこのホストのアドレス（マルチキャストで届いても 224.0.23.0 にならない）なので使わない。
struct ControlInfo: Equatable {
    var destination: IPv4Host?
    var interfaceIndex: UInt32?

#if canImport(Darwin)
    private static let alignment = 4
#else
    private static let alignment = MemoryLayout<Int>.size
#endif

    init(_ control: some Collection<UInt8>) {
        let control = Array(control)
        let headerSize = MemoryLayout<cmsghdr>.size
        func align(_ length: Int) -> Int { (length + Self.alignment - 1) & ~(Self.alignment - 1) }
        var offset = 0
        while offset + headerSize <= control.count {
            let header = control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: cmsghdr.self) }
            let length = Int(header.cmsg_len)
            guard length >= headerSize, offset + length <= control.count else { return }
            let data = offset + align(headerSize)
            let end = offset + length
            if header.cmsg_level == ipLevel {
                read(type: header.cmsg_type, from: control, data: data, end: end)
            }
            offset += align(length)
        }
    }

    private mutating func read(type: Int32, from control: [UInt8], data: Int, end: Int) {
#if canImport(Darwin)
        guard data + 4 <= end else { return }
        if type == IP_RECVDSTADDR {
            destination = IPv4Host(control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: data, as: in_addr.self) })
        } else if type == IP_RECVIF {
            interfaceIndex = UInt32(control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: data + 2, as: UInt16.self) })
        }
#else
        // in_pktinfo: ipi_ifindex（int、0 バイト目から）、ipi_spec_dst（4 バイト目から）、ipi_addr（8 バイト目から）
        guard type == IP_PKTINFO, data + 12 <= end else { return }
        let index = control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: data, as: Int32.self) }
        interfaceIndex = UInt32(exactly: index)
        destination = IPv4Host(control.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: data + 8, as: in_addr.self) })
#endif
    }
}
#endif

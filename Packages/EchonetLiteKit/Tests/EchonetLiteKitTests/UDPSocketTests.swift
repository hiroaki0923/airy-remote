#if canImport(Darwin)
import Darwin
import os
#else
import Glibc
#endif
import Dispatch
@testable import EchonetLiteKit
import Testing

#if canImport(Darwin)
private let loopbackName = "lo0"
#else
private let loopbackName = "lo"
#endif

/// テストの中から開いたファイルを閉じる（`Darwin.close` と `Glibc.close` の違いを吸収する）
private func closeFile(_ descriptor: Int32) {
#if canImport(Darwin)
    Darwin.close(descriptor)
#else
    Glibc.close(descriptor)
#endif
}

/// ループバックで、送った内容と送信元・宛先が届くかを見る。ポートはエフェメラルにして、ほかのプロセスとぶつからないようにする
struct UDPSocketTests {
    @Test func deliversTheBytesWithSourceAndDestination() async throws {
        let loopback = try #require(IPv4Host("127.0.0.1"))
        let receiver = try UDPSocket(port: 0, host: loopback)
        let sender = try UDPSocket(port: 0, host: loopback)
        defer {
            receiver.close()
            sender.close()
        }
        let queue = DispatchQueue(label: "UDPSocketTests")

        let datagram: Datagram = try await withCheckedThrowingContinuation { continuation in
            let resumed = Resumed()
            receiver.startReceiving(on: queue) { datagram in
                if resumed.claim() { continuation.resume(returning: datagram) }
            }
            queue.asyncAfter(deadline: .now() + 2) {
                if resumed.claim() { continuation.resume(throwing: CancellationError()) }
            }
            do {
                try sender.send([0x10, 0x81, 0x00, 0x01], to: IPv4Endpoint(host: loopback, port: receiver.localPort))
            } catch {
                if resumed.claim() { continuation.resume(throwing: error) }
            }
        }

        #expect(datagram.bytes == [0x10, 0x81, 0x00, 0x01])
        #expect(datagram.source == IPv4Endpoint(host: loopback, port: sender.localPort))
        #expect(datagram.destination == loopback)
        #expect(datagram.interfaceIndex == if_nametoindex(loopbackName))
        #expect(datagram.arrival() == .unicast)
    }

    @Test func recognizesMulticastAddresses() {
        #expect(IPv4Host.echonetMulticast.isMulticast)
        #expect(IPv4Host.echonetMulticast.description == "224.0.23.0")
        #expect(IPv4Host("192.0.2.1")?.isMulticast == false)
        #expect(IPv4Host("not an address") == nil)
    }

    @Test func classifiesHowADatagramArrived() throws {
        let source = IPv4Endpoint(host: try #require(IPv4Host("192.0.2.10")), port: 3610)
        func arrival(_ destination: String?) -> Arrival {
            Datagram(bytes: [], source: source, destination: destination.flatMap(IPv4Host.init))
                .arrival(broadcastAddresses: [IPv4Host("192.0.2.255")!])
        }
        #expect(arrival("224.0.23.0") == .multicast)
        #expect(arrival("255.255.255.255") == .broadcast)
        #expect(arrival("192.0.2.255") == .broadcast)
        #expect(arrival("192.0.2.1") == .unicast)
        #expect(arrival(nil) == .unknown)
    }

    /// `reusePort: false` は、同じポートにほかのソケットがいれば、相手が相乗りを許していても（公式アプリは `SO_REUSEPORT` で bind しているらしい）、
    /// 相手が特定のアドレスに bind していても（公式アプリの「ネットワーク設定」の IP など）、相乗りせずに EADDRINUSE で失敗する。
    /// 相乗りすると、エアリーの応答は相手にしか届かない（2026-09-27、iPhone で確認。docs/investigation.md）。
    /// 0.0.0.0 への bind は失敗するはずのもので、ソケットは残らない
    @Test(arguments: [false, true], [false, true])
    func anExclusiveBindDoesNotShareThePort(onAnyAddress: Bool, otherReusesPort: Bool) throws {
        let loopback = try #require(IPv4Host("127.0.0.1"))
        let other = try UDPSocket(port: 0, host: loopback, reusePort: otherReusesPort)
        defer { other.close() }
        let error = #expect(throws: SocketError.self) {
            try UDPSocket(port: other.localPort, host: onAnyAddress ? .any : loopback, reusePort: false).close()
        }
        #expect(error?.code == EADDRINUSE)
    }

    @Test func closingTwiceLeavesOtherFilesAlone() throws {
        let socket = try UDPSocket(port: 0, host: try #require(IPv4Host("127.0.0.1")))
        socket.close()
        // 閉じた番号は、次に開いたファイルに使い回されうる
        let other = open("/dev/null", O_RDONLY)
        #expect(other >= 0)
        defer { closeFile(other) }
        socket.close()
        #expect(fcntl(other, F_GETFD) != -1)
        #expect(throws: SocketError.self) {
            try socket.send([0x00], to: IPv4Endpoint(host: IPv4Host("127.0.0.1")!, port: 9))
        }
    }

#if canImport(Darwin)
    @Test func readsDestinationAndInterfaceFromControlMessages() throws {
        // cmsghdr(len, level, type) のあとにデータが続き、次は 4 バイト境界から
        func message(type: Int32, data: [UInt8]) -> [UInt8] {
            var header = cmsghdr(cmsg_len: socklen_t(12 + data.count), cmsg_level: IPPROTO_IP, cmsg_type: type)
            var bytes = withUnsafeBytes(of: &header) { Array($0) } + data
            while bytes.count % 4 != 0 { bytes.append(0) }
            return bytes
        }
        let destination = message(type: IP_RECVDSTADDR, data: [192, 0, 2, 7])
        // sockaddr_dl の先頭 8 バイト: sdl_len、sdl_family、sdl_index（u_short）、sdl_type、sdl_nlen、sdl_alen、sdl_slen
        var index = UInt16(9)
        let link = message(type: IP_RECVIF, data: [8, UInt8(AF_LINK)] + withUnsafeBytes(of: &index) { Array($0) } + [0, 0, 0, 0])
        let info = ControlInfo(destination + link)
        #expect(info.destination == IPv4Host("192.0.2.7"))
        #expect(info.interfaceIndex == 9)
    }
#else
    @Test func readsDestinationAndInterfaceFromControlMessages() throws {
        // cmsghdr は 16 バイト（cmsg_len が size_t、cmsg_level、cmsg_type）。データはその後に続き、次は 8 バイト境界から
        func message(type: Int32, data: [UInt8]) -> [UInt8] {
            var length = UInt64(16 + data.count)
            var level = Int32(IPPROTO_IP)
            var type = type
            var bytes = withUnsafeBytes(of: &length) { Array($0) }
                + withUnsafeBytes(of: &level) { Array($0) }
                + withUnsafeBytes(of: &type) { Array($0) }
                + data
            while bytes.count % 8 != 0 { bytes.append(0) }
            return bytes
        }
        #expect(MemoryLayout<cmsghdr>.size == 16)
        // 先に長さが 8 の倍数でないメッセージ（IP_TTL、int 1つで cmsg_len 20）を置き、次の読み出し位置が 24 になるかも見る
        var ttl = Int32(1)
        let other = message(type: IP_TTL, data: withUnsafeBytes(of: &ttl) { Array($0) })
        // in_pktinfo: ipi_ifindex（int）、ipi_spec_dst（このホストのアドレス）、ipi_addr（IP ヘッダの宛先）
        var index = Int32(9)
        let packetInfo = message(
            type: IP_PKTINFO,
            data: withUnsafeBytes(of: &index) { Array($0) } + [192, 0, 2, 7] + [224, 0, 23, 0]
        )
        #expect(other.count == 24)
        let info = ControlInfo(other + packetInfo)
        #expect(info.destination == IPv4Host.echonetMulticast)
        #expect(info.interfaceIndex == 9)
    }
#endif
}

/// continuation を一度だけ再開するための印
private final class Resumed: Sendable {
    private let done = Locked(initialState: false)

    func claim() -> Bool {
        done.withLock { done in
            defer { done = true }
            return !done
        }
    }
}

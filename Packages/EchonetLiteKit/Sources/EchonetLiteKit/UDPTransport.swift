import Dispatch

/// `UDPSocket` を1本使う `EchonetTransport`（CLAUDE.md「実装上の制約」のソケット）
///
/// 既定では `0.0.0.0:3610` に `SO_REUSEADDR` と `SO_REUSEPORT` を付けて bind し、送信も同じソケットから行う。
/// 送信元ポートが 3610 になり（公式アプリと同じ）、応答が 3610 宛てでも送信元ポート宛てでも受け取れる。
/// 受信は `queue` の上で行い、届いたものをそのまま `datagrams` に流す。
///
/// Mac のホストで 3610 を bind するのは、シミュレータのアプリだけにする。テストはポート 0 とループバックを使う。
public final class UDPTransport: EchonetTransport {
    public let datagrams: AsyncStream<Datagram>
    private let socket: UDPSocket
    private let continuation: AsyncStream<Datagram>.Continuation

    /// 受け取る側が止まっていても、ここまでは溜めておく。溢れたら古いものから捨てる
    static let bufferLimit = 256

    public init(
        port: UInt16 = IPv4Endpoint.echonetPort, host: IPv4Host = .any, reusePort: Bool = true,
        queue: DispatchQueue = DispatchQueue(label: "EchonetLiteKit.UDPTransport")
    ) throws(SocketError) {
        socket = try UDPSocket(port: port, host: host, reusePort: reusePort)
        (datagrams, continuation) = AsyncStream.makeStream(
            of: Datagram.self, bufferingPolicy: .bufferingNewest(Self.bufferLimit)
        )
        let continuation = continuation
        socket.startReceiving(on: queue) { datagram in
            continuation.yield(datagram)
        }
    }

    deinit {
        close()
    }

    /// bind したポート（ポート 0 で作ったときは、割り当てられたポート）
    public var localPort: UInt16 { socket.localPort }

    /// `group` に、`interface`（この端末のそのインターフェースのアドレス）で join する
    ///
    /// 機器の状変アナウンス（INF）は 224.0.23.0 宛てのマルチキャストで届くので、受け取るにはこれが要る（`docs/airy-protocol.md` §7）。
    /// join しても、ユニキャストの送受信は変わらない。iPhone の実機では multicast entitlement が要る（CLAUDE.md「iOS の制約」）
    public func joinMulticastGroup(_ group: IPv4Host = .echonetMulticast, interface: IPv4Host) throws(SocketError) {
        try socket.joinMulticastGroup(group, interface: interface)
    }

    /// ソケットを閉じ、`datagrams` を終わらせる。何度呼んでもよい
    public func close() {
        socket.close()
        continuation.finish()
    }

    public func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        try socket.send(bytes, to: endpoint)
    }
}

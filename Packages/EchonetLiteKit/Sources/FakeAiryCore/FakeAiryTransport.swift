import EchonetLiteKit

/// プロセス内の偽のネットワーク。送ったフレームを `FakeAiry.handle` に渡し、返ってきたものを `datagrams` に流す。ソケットを使わない
///
/// UDP の FakeAiry（`fake-airy`）とは別物。アプリのデモと、テストで `EchonetClient` の裏に差し込む。
/// - 宛先が機器の IP ならユニキャスト、224.0.23.0 ならマルチキャスト、255.255.255.255 ならブロードキャストとして届ける。
///   一斉同報は、すべての機器に届く
/// - どの機器もいない IP に送ったものは、どこにも届かない（実機の無応答と同じ）
/// - 機器の応答はこちら（`local`）宛てのものだけを返す。機器が送るマルチキャスト（INF）は、こちらも受け取ったことにする
/// - `latency` を付けると、送ってから機器に届くまで、それだけ待つ（届いてからの応答はすぐ返る）
public final class FakeAiryTransport: EchonetTransport {
    /// 偽の機器を置く既定のアドレス（文書用の 192.0.2.0/24）
    public static let defaultDeviceHost = IPv4Host("192.0.2.1")!
    /// こちら（アプリ）の既定のアドレス
    public static let defaultLocal = IPv4Endpoint(host: IPv4Host("192.0.2.10")!, port: IPv4Endpoint.echonetPort)
    /// こちらの既定のインターフェース。`defaultLocal` を持つ 192.0.2.0/24 の Wi-Fi（`LocalNetwork.sweep` に渡して、デモやテストで聞いて回る）
    public static let defaultInterface = IPv4Interface(
        name: "en0", address: defaultLocal.host, netmask: IPv4Host("255.255.255.0")!, broadcast: IPv4Host("192.0.2.255")!
    )

    public let datagrams: AsyncStream<Datagram>
    public let local: IPv4Endpoint
    public let latency: Duration
    private let continuation: AsyncStream<Datagram>.Continuation
    private let network: FakeNetwork

    public init(devices: [IPv4Host: FakeAiry], local: IPv4Endpoint = defaultLocal, latency: Duration = .zero) {
        self.local = local
        self.latency = latency
        network = FakeNetwork(devices: devices)
        (datagrams, continuation) = AsyncStream.makeStream(of: Datagram.self)
    }

    public convenience init(
        _ fake: FakeAiry, at host: IPv4Host = defaultDeviceHost, local: IPv4Endpoint = defaultLocal, latency: Duration = .zero
    ) {
        self.init(devices: [host: fake], local: local, latency: latency)
    }

    deinit {
        continuation.finish()
    }

    public func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        if latency > .zero {
            try await Task.sleep(for: latency)
        }
        for datagram in await network.carry(bytes, to: endpoint, from: local) {
            continuation.yield(datagram)
        }
    }

    /// 送ったフレーム（読めたものだけ）を、送った順に
    public var sent: [SentFrame] {
        get async { await network.sent }
    }

    /// `host` にいる偽の機器のいまの状態
    public func device(at host: IPv4Host = defaultDeviceHost) async -> FakeAiry? {
        await network.devices[host]
    }

    /// `host` の機器が自分で値を変えたことにする（`FakeAiry.change`）。状変アナウンスの INF が出れば、こちらに届ける
    public func change(_ epc: UInt8, to edt: [UInt8], at host: IPv4Host = defaultDeviceHost) async {
        if let datagram = await network.change(epc, to: edt, at: host, local: local) {
            continuation.yield(datagram)
        }
    }

    /// 偽の機器がいるアドレス（アドレスの順）
    public var deviceHosts: [IPv4Host] {
        get async { await network.devices.keys.sorted() }
    }

    /// `host` の機器を `newHost` に動かす（DHCP でアドレスが変わったことにする）。`newHost` に機器がいれば置き換える。
    /// `host` に機器がいなければ何もしない
    public func move(from host: IPv4Host, to newHost: IPv4Host) async {
        await network.move(from: host, to: newHost)
    }

    /// `host` に偽の機器を置く。いれば置き換える
    public func place(_ fake: FakeAiry, at host: IPv4Host) async {
        await network.place(fake, at: host)
    }

    /// `host` の機器を取り除く（電源が切れた、LAN から外れた）
    public func remove(at host: IPv4Host) async {
        await network.remove(at: host)
    }

    /// 機器を通さずに、データグラムを受け取ったことにする（テストで、偽の機器が返さない応答を作るとき）
    public func deliver(_ datagram: Datagram) {
        continuation.yield(datagram)
    }

    /// `datagrams` を終わらせる
    public func finish() {
        continuation.finish()
    }
}

/// 送ったフレームと宛先
public struct SentFrame: Sendable, Equatable {
    public var frame: Frame
    public var destination: IPv4Endpoint

    public init(frame: Frame, destination: IPv4Endpoint) {
        self.frame = frame
        self.destination = destination
    }
}

/// 偽の機器の状態と、送ったものの記録
actor FakeNetwork {
    var devices: [IPv4Host: FakeAiry]
    private(set) var sent: [SentFrame] = []

    init(devices: [IPv4Host: FakeAiry]) {
        self.devices = devices
    }

    /// `bytes` を届け、こちらに返ってくるデータグラムを返す
    func carry(_ bytes: [UInt8], to endpoint: IPv4Endpoint, from local: IPv4Endpoint) -> [Datagram] {
        guard let frame = try? Frame(decoding: bytes) else { return [] }
        sent.append(SentFrame(frame: frame, destination: endpoint))
        let recipients: [IPv4Host]
        let arrival: Arrival
        if endpoint.host == .echonetMulticast {
            recipients = devices.keys.sorted()
            arrival = .multicast
        } else if endpoint.host.isLimitedBroadcast {
            recipients = devices.keys.sorted()
            arrival = .broadcast
        } else if devices[endpoint.host] != nil {
            recipients = [endpoint.host]
            arrival = .unicast
        } else {
            return []
        }
        return recipients.flatMap { host in
            let outgoings = devices[host]!.handle(frame, from: local, arrival: arrival)
            return outgoings.compactMap { Self.datagram($0, from: host, to: local.host) }
        }
    }

    func move(from host: IPv4Host, to newHost: IPv4Host) {
        guard let device = devices.removeValue(forKey: host) else { return }
        devices[newHost] = device
    }

    func place(_ fake: FakeAiry, at host: IPv4Host) {
        devices[host] = fake
    }

    func remove(at host: IPv4Host) {
        devices[host] = nil
    }

    func change(_ epc: UInt8, to edt: [UInt8], at host: IPv4Host, local: IPv4Endpoint) -> Datagram? {
        guard devices[host] != nil, let outgoing = devices[host]!.change(epc, to: edt) else { return nil }
        return Self.datagram(outgoing, from: host, to: local.host)
    }

    /// 機器が送るもののうち、こちらに届くもの。ほかのホスト宛てのユニキャストは届かない
    private static func datagram(_ outgoing: Outgoing, from host: IPv4Host, to local: IPv4Host) -> Datagram? {
        let destination: IPv4Host
        switch outgoing.destination {
        case .unicast(let endpoint):
            guard endpoint.host == local else { return nil }
            destination = endpoint.host
        case .multicast:
            destination = .echonetMulticast
        }
        return Datagram(
            bytes: outgoing.frame.encoded(),
            source: IPv4Endpoint(host: host, port: IPv4Endpoint.echonetPort),
            destination: destination
        )
    }
}

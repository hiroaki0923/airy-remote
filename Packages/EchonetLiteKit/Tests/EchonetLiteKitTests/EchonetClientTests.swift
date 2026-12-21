import Dispatch
@testable import EchonetLiteKit
import Testing

/// 送ったフレームを記録し、`respond` が返すデータグラムを受け取ったことにする偽のトランスポート（ソケットを使わない）
final class ScriptedTransport: EchonetTransport {
    struct Sent: Sendable {
        var frame: Frame
        var endpoint: IPv4Endpoint
        var at: ContinuousClock.Instant
    }

    let datagrams: AsyncStream<Datagram>
    private let continuation: AsyncStream<Datagram>.Continuation
    private let log = Locked<[Sent]>(initialState: [])
    private let respond: @Sendable (Frame, IPv4Endpoint) throws -> [Datagram]

    init(respond: @escaping @Sendable (Frame, IPv4Endpoint) throws -> [Datagram] = { _, _ in [] }) {
        self.respond = respond
        (datagrams, continuation) = AsyncStream.makeStream(of: Datagram.self)
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        let frame = try Frame(decoding: bytes)
        log.withLock { $0.append(Sent(frame: frame, endpoint: endpoint, at: .now)) }
        for datagram in try respond(frame, endpoint) {
            continuation.yield(datagram)
        }
    }

    func deliver(_ datagram: Datagram) {
        continuation.yield(datagram)
    }

    var sent: [Sent] { log.withLock { $0 } }

    /// `request` への応答を、`host` から届いたデータグラムにする。照合に使う項目は上書きできる
    static func reply(
        to request: Frame, esv: ESV, properties: [Property] = [], from host: IPv4Host,
        tid: UInt16? = nil, seoj: EOJ? = nil, deoj: EOJ? = nil
    ) -> Datagram {
        let frame = Frame(
            tid: tid ?? request.tid, seoj: seoj ?? request.deoj, deoj: deoj ?? request.seoj, esv: esv, properties: properties
        )
        return Datagram(bytes: frame.encoded(), source: IPv4Endpoint(host: host, port: 3610), destination: IPv4Host("192.0.2.10"))
    }
}

struct TestFailure: Error, Equatable {}

/// `condition` が満たされるまで待つ。2 秒で諦める
func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("2 秒待っても満たされなかった")
            return
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

struct EchonetClientTests {
    static let airy = IPv4Host("192.0.2.1")!
    static let other = IPv4Host("192.0.2.2")!
    static let fast = EchonetClient.Configuration(timeout: .milliseconds(150), minimumInterval: .zero)

    /// 正しい応答を返す相手
    static func answering(_ esv: ESV = .getRes) -> ScriptedTransport {
        ScriptedTransport { request, endpoint in
            [ScriptedTransport.reply(to: request, esv: esv, properties: [Property(epc: 0x80, edt: [0x30])], from: endpoint.host)]
        }
    }

    @Test func sendsFromTheControllerToPort3610WithIncreasingTIDs() async throws {
        let transport = Self.answering()
        let client = EchonetClient(transport: transport, configuration: .init(minimumInterval: .zero), firstTID: 0xFFFF)
        for _ in 0..<2 {
            _ = try await client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        }
        let sent = transport.sent
        #expect(sent.map(\.frame.tid) == [0xFFFF, 0x0000])
        #expect(sent.allSatisfy { $0.frame.seoj == EOJ(0x05, 0xFF, 0x01) })
        #expect(sent.allSatisfy { $0.endpoint == IPv4Endpoint(host: Self.airy, port: 3610) })
        #expect(sent[0].frame.encoded() == Hex.bytes("10 81 FF FF 05 FF 01 01 30 01 62 01 80 00"))
    }

    @Test func returnsOnlyTheMatchingReply() async throws {
        // TID、送信元、ESV、SEOJ、DEOJ のどれか1つだけが違う応答。最後の1つだけが当たる
        let transport = ScriptedTransport { request, endpoint in
            let host = endpoint.host
            return [
                ScriptedTransport.reply(to: request, esv: .getRes, from: host, tid: request.tid &+ 1),
                ScriptedTransport.reply(to: request, esv: .getRes, from: Self.other),
                ScriptedTransport.reply(to: request, esv: .setRes, from: host),
                ScriptedTransport.reply(to: request, esv: .getRes, from: host, seoj: EOJ(0x02, 0x7B, 0x01)),
                ScriptedTransport.reply(to: request, esv: .getRes, from: host, deoj: .nodeProfile),
                ScriptedTransport.reply(to: request, esv: .getRes, properties: [Property(epc: 0x80, edt: [0x30])], from: host),
            ]
        }
        let client = EchonetClient(transport: transport, configuration: Self.fast)
        let reply = try await client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        #expect(reply.esv == .getRes)
        #expect(reply.properties == [Property(epc: 0x80, edt: [0x30])])

        // 当たらなかったものは、届いた順に通知へ流れる
        var notifications = client.notifications.makeAsyncIterator()
        var ignored: [IncomingFrame] = []
        for _ in 0..<5 {
            ignored.append(try #require(await notifications.next()))
        }
        let tid = transport.sent[0].frame.tid
        #expect(ignored[0].frame.tid == tid &+ 1)
        #expect(ignored[1].source.host == Self.other)
        #expect(ignored[2].frame.esv == .setRes)
        #expect(ignored[3].frame.seoj == EOJ(0x02, 0x7B, 0x01))
        #expect(ignored[4].frame.deoj == .nodeProfile)
    }

    @Test(arguments: [
        (ESV.get, ESV.getRes, true), (.get, .getSNA, true), (.setC, .setRes, true), (.setC, .setCSNA, true),
        (.setI, .setISNA, true), (.infReq, .inf, true), (.infReq, .infSNA, true),
        (.setGet, .setGetRes, true), (.setGet, .setGetSNA, true),
        (.get, .setRes, false), (.get, .inf, false), (.setC, .getRes, false), (.setC, .getSNA, false), (.setI, .setRes, false),
    ])
    func pairsRequestsWithTheirReplies(_ request: ESV, _ reply: ESV, _ matches: Bool) {
        let sent = Frame(tid: 7, seoj: .controller, deoj: .homeAirConditioner(), esv: request, properties: [])
        let received = Frame(tid: 7, seoj: .homeAirConditioner(), deoj: .controller, esv: reply, properties: [])
        #expect(EchonetClient.isReply(received, to: sent) == matches)
    }

    @Test func instanceZeroMatchesAnyInstanceButOneDoesNotMatchAnother() async throws {
        let transport = ScriptedTransport { request, endpoint in
            [ScriptedTransport.reply(to: request, esv: .getRes, from: endpoint.host, seoj: .homeAirConditioner(instance: 2))]
        }
        let client = EchonetClient(transport: transport, configuration: Self.fast)
        let reply = try await client.request(.get, to: EOJ(0x01, 0x30, 0x00), at: Self.airy, properties: [Property(epc: 0x80)])
        #expect(reply.seoj == .homeAirConditioner(instance: 2))
        await #expect(throws: EchonetClientError.timeout(host: Self.airy, esv: .get, deoj: .homeAirConditioner(instance: 1))) {
            try await client.request(.get, to: .homeAirConditioner(instance: 1), at: Self.airy, properties: [Property(epc: 0x80)])
        }
    }

    @Test(arguments: [(ESV.get, ESV.getSNA), (.setC, .setCSNA)])
    func notAvailableCompletesAtOnce(_ request: ESV, _ reply: ESV) async throws {
        let transport = Self.answering(reply)
        let client = EchonetClient(transport: transport, configuration: .init(timeout: .seconds(10)))
        let started = ContinuousClock.now
        let frame = try await client.request(request, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80, edt: [0x30])])
        #expect(frame.esv == reply)
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func timesOutAndPassesALateReplyOn() async throws {
        let transport = ScriptedTransport()
        let client = EchonetClient(transport: transport, configuration: Self.fast)
        let started = ContinuousClock.now
        await #expect(throws: EchonetClientError.timeout(host: Self.airy, esv: .get, deoj: .homeAirConditioner())) {
            try await client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        }
        #expect(ContinuousClock.now - started >= .milliseconds(150))

        let request = try #require(transport.sent.first?.frame)
        transport.deliver(ScriptedTransport.reply(to: request, esv: .getRes, from: Self.airy))
        var notifications = client.notifications.makeAsyncIterator()
        #expect(await notifications.next()?.frame.tid == request.tid)
    }

    /// サブネットを聞いて回るときは、クライアントを作り直さずに、要求ごとに短く待つ
    @Test func aRequestCanWaitLessThanTheConfiguredTimeout() async throws {
        let transport = ScriptedTransport()
        let client = EchonetClient(transport: transport, configuration: .init(timeout: .milliseconds(600), minimumInterval: .zero))
        var started = ContinuousClock.now
        await #expect(throws: EchonetClientError.timeout(host: Self.airy, esv: .get, deoj: .nodeProfile)) {
            try await client.request(.get, to: .nodeProfile, at: Self.airy, properties: [Property(epc: 0xD6)], timeout: .milliseconds(50))
        }
        #expect(ContinuousClock.now - started >= .milliseconds(50))
        #expect(ContinuousClock.now - started < .milliseconds(450))

        // 渡さなければ、これまでどおり設定の時間だけ待つ
        started = ContinuousClock.now
        await #expect(throws: EchonetClientError.self) {
            try await client.request(.get, to: .nodeProfile, at: Self.other, properties: [Property(epc: 0xD6)])
        }
        #expect(ContinuousClock.now - started >= .milliseconds(600))
        #expect(EchonetClient.Configuration().timeout == .seconds(3))

        // 短く待っても、間に合った応答は受け取る
        let answering = Self.answering()
        let quick = EchonetClient(transport: answering, configuration: .init(minimumInterval: .zero))
        let reply = try await quick.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)],
                                            timeout: .milliseconds(200))
        #expect(reply.esv == .getRes)
    }

    @Test func sendsOneRequestAtATimeToAHost() async throws {
        let transport = ScriptedTransport()
        let client = EchonetClient(transport: transport, configuration: .init(timeout: .seconds(5), minimumInterval: .zero))
        async let first = client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        async let second = client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0xB0)])

        try await waitUntil { transport.sent.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.sent.count == 1)
        transport.deliver(ScriptedTransport.reply(to: transport.sent[0].frame, esv: .getRes, from: Self.airy))
        try await waitUntil { transport.sent.count == 2 }
        transport.deliver(ScriptedTransport.reply(to: transport.sent[1].frame, esv: .getRes, from: Self.airy))

        let replies = try await [first, second]
        #expect(Set(replies.map(\.tid)) == Set(transport.sent.map(\.frame.tid)))
        #expect(transport.sent[0].frame.tid != transport.sent[1].frame.tid)
    }

    @Test func differentHostsDoNotWaitForEachOther() async throws {
        let transport = ScriptedTransport()
        let client = EchonetClient(transport: transport, configuration: .init(timeout: .seconds(5), minimumInterval: .zero))
        async let first = client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        async let second = client.request(.get, to: .homeAirConditioner(), at: Self.other, properties: [Property(epc: 0x80)])

        try await waitUntil { transport.sent.count == 2 }
        for sent in transport.sent {
            transport.deliver(ScriptedTransport.reply(to: sent.frame, esv: .getRes, from: sent.endpoint.host))
        }
        _ = try await [first, second]
    }

    @Test func leavesTheMinimumIntervalPerHost() async throws {
        let transport = Self.answering()
        let client = EchonetClient(transport: transport, configuration: .init(minimumInterval: .milliseconds(300)))
        for host in [Self.airy, Self.airy, Self.other] {
            _ = try await client.request(.get, to: .homeAirConditioner(), at: host, properties: [Property(epc: 0x80)])
        }
        let times = transport.sent.map(\.at)
        #expect(times[1] - times[0] >= .milliseconds(300))
        // 別の IP には、間隔を空けずに送る
        #expect(times[2] - times[1] < .milliseconds(250))
    }

    @Test func passesUnsolicitedFramesToNotifications() async throws {
        let client = EchonetClient(transport: {
            let transport = ScriptedTransport()
            let clock = Frame(tid: 0x0102, seoj: .homeAirConditioner(), deoj: .nodeProfile, esv: .inf,
                              properties: [Property(epc: 0x97, edt: [0x0A, 0x05])])
            transport.deliver(Datagram(bytes: [0x00, 0x01], source: IPv4Endpoint(host: Self.airy, port: 3610), destination: nil))
            transport.deliver(Datagram(bytes: clock.encoded(), source: IPv4Endpoint(host: Self.airy, port: 3610),
                                       destination: .echonetMulticast))
            return transport
        }())
        var notifications = client.notifications.makeAsyncIterator()
        // 読めないデータグラムは捨て、INF だけが流れる
        let incoming = try #require(await notifications.next())
        #expect(incoming.frame.esv == .inf)
        #expect(incoming.frame.properties == [Property(epc: 0x97, edt: [0x0A, 0x05])])
        #expect(incoming.source.host == Self.airy)
        #expect(incoming.destination == .echonetMulticast)
    }

    @Test func refusesToSendAResponse() async throws {
        let client = EchonetClient(transport: ScriptedTransport())
        await #expect(throws: EchonetClientError.notARequest(.getRes)) {
            try await client.request(.getRes, to: .homeAirConditioner(), at: Self.airy, properties: [])
        }
    }

    @Test func throwsWhatTheTransportThrowsAndFreesTheHost() async throws {
        let calls = Locked(initialState: 0)
        let transport = ScriptedTransport { request, endpoint in
            let call = calls.withLock { count in
                defer { count += 1 }
                return count
            }
            if call == 0 { throw TestFailure() }
            return [ScriptedTransport.reply(to: request, esv: .getRes, from: endpoint.host)]
        }
        let client = EchonetClient(transport: transport, configuration: .init(timeout: .seconds(5), minimumInterval: .zero))
        await #expect(throws: TestFailure()) {
            try await client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        }
        let reply = try await client.request(.get, to: .homeAirConditioner(), at: Self.airy, properties: [Property(epc: 0x80)])
        #expect(reply.esv == .getRes)
    }
}

/// 本物の UDP ソケットで、ループバックの相手とやりとりする。3610 は使わない
struct UDPTransportTests {
    @Test func exchangesAFrameOverLoopback() async throws {
        let loopback = try #require(IPv4Host("127.0.0.1"))
        let responder = try UDPSocket(port: 0, host: loopback)
        defer { responder.close() }
        let received = Locked<[Datagram]>(initialState: [])
        responder.startReceiving(on: DispatchQueue(label: "UDPTransportTests.responder")) { datagram in
            received.withLock { $0.append(datagram) }
            guard let request = try? Frame(decoding: datagram.bytes) else { return }
            let reply = Frame(tid: request.tid, seoj: request.deoj, deoj: request.seoj, esv: .getRes,
                              properties: [Property(epc: 0x80, edt: [0x30])])
            try? responder.send(reply.encoded(), to: datagram.source)
        }

        let transport = try UDPTransport(port: 0, host: loopback)
        defer { transport.close() }
        let client = EchonetClient(transport: transport, configuration: .init(timeout: .seconds(2), port: responder.localPort))
        let reply = try await client.request(.get, to: .homeAirConditioner(), at: loopback, properties: [Property(epc: 0x80)])
        #expect(reply.esv == .getRes)
        #expect(reply.properties == [Property(epc: 0x80, edt: [0x30])])
        // 送信も受信と同じソケットから行う
        #expect(received.withLock { $0.first?.source } == IPv4Endpoint(host: loopback, port: transport.localPort))
    }

#if canImport(Darwin)
    /// 224.0.23.0 に join すると、マルチキャストで届いた状変アナウンス（INF）が `notifications` に出る。
    /// 送るのはループバックの中だけ（`IP_MULTICAST_IF` を 127.0.0.1 にする）で、ポートもエフェメラルにする。
    /// Linux の lo にはマルチキャストの旗が立っていないので、Darwin でだけ確かめる
    @Test func receivesAMulticastAnnouncementAfterJoining() async throws {
        let loopback = try #require(IPv4Host("127.0.0.1"))
        let transport = try UDPTransport(port: 0)
        defer { transport.close() }
        try transport.joinMulticastGroup(interface: loopback)
        let client = EchonetClient(transport: transport)
        let sender = try UDPSocket(port: 0, host: loopback)
        defer { sender.close() }
        try sender.setMulticastInterface(loopback)

        // 壁のリモコンで設定温度を変えたときに、実機が送ってきた形（docs/airy-protocol.md §7）
        let f1: [UInt8] = [
            0x30, 0x19, 0x41, 0x30, 0x00, 0x00, 0x30, 0x31, 0x18, 0x41, 0x30, 0x00, 0x00, 0x31,
            0x31, 0x17, 0x41, 0x30, 0x00, 0x00, 0x31, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ]
        let announcement = Frame(tid: 0x0001, seoj: .homeAirConditioner(), deoj: .nodeProfile, esv: .inf,
                                 properties: [Property(epc: 0xF1, edt: f1)])
        try sender.send(announcement.encoded(), to: IPv4Endpoint(host: .echonetMulticast, port: transport.localPort))

        let incoming = try await withThrowingTaskGroup(of: IncomingFrame?.self) { group in
            group.addTask {
                var notifications = client.notifications.makeAsyncIterator()
                return await notifications.next()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(2))
                return nil
            }
            defer { group.cancelAll() }
            return try #require(try await group.next() ?? nil, "マルチキャストの INF が届かなかった")
        }
        #expect(incoming.frame == announcement)
        #expect(incoming.source == IPv4Endpoint(host: loopback, port: sender.localPort))
        #expect(incoming.destination == .echonetMulticast)
    }
#endif
}

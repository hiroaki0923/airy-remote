import EchonetLiteKit
import FakeAiryCore
import Testing

struct FakeAiryTransportTests {
    static let airy = FakeAiryTransport.defaultDeviceHost
    static let second = IPv4Host("192.0.2.2")!
    static let port = IPv4Endpoint.echonetPort

    static func get(_ epc: UInt8, to deoj: EOJ = .homeAirConditioner(), tid: UInt16 = 0x0100) -> [UInt8] {
        Frame(tid: tid, seoj: .controller, deoj: deoj, esv: .get, properties: [Property(epc: epc)]).encoded()
    }

    /// 送った後に流れを閉じ、届いていたものを全部取り出す
    static func drain(_ transport: FakeAiryTransport) async -> [Datagram] {
        transport.finish()
        var received: [Datagram] = []
        for await datagram in transport.datagrams {
            received.append(datagram)
        }
        return received
    }

    @Test func answersAUnicastRequestFromTheDevice() async throws {
        let transport = FakeAiryTransport(try FakeAiry())
        try await transport.send(Self.get(0x8A), to: IPv4Endpoint(host: Self.airy, port: Self.port))
        let received = await Self.drain(transport)
        #expect(received.count == 1)
        #expect(received.first?.source == IPv4Endpoint(host: Self.airy, port: Self.port))
        #expect(received.first?.destination == FakeAiryTransport.defaultLocal.host)
        let reply = try Frame(decoding: try #require(received.first).bytes)
        #expect(reply.esv == .getRes)
        #expect(reply.tid == 0x0100)
        #expect(reply.properties == [Property(epc: 0x8A, edt: [0x00, 0x00, 0x88])])
        #expect(await transport.sent.map(\.destination) == [IPv4Endpoint(host: Self.airy, port: Self.port)])
    }

    @Test func multicastReachesEveryDeviceAsMulticast() async throws {
        let quiet = try FakeAiry(options: FakeAiryOptions(ignoreMulticastRequests: true))
        let transport = FakeAiryTransport(devices: [Self.airy: try FakeAiry(), Self.second: quiet])
        try await transport.send(Self.get(0xD6, to: .nodeProfile), to: IPv4Endpoint(host: .echonetMulticast, port: Self.port))
        // 2台目はマルチキャストを無視する設定なので、ユニキャストにだけ応答する
        try await transport.send(Self.get(0xD6, to: .nodeProfile), to: IPv4Endpoint(host: Self.second, port: Self.port))
        let received = await Self.drain(transport)
        #expect(received.map(\.source.host) == [Self.airy, Self.second])
    }

    @Test func nothingAnswersAnEmptyAddress() async throws {
        let transport = FakeAiryTransport(try FakeAiry())
        try await transport.send(Self.get(0x80), to: IPv4Endpoint(host: IPv4Host("192.0.2.99")!, port: Self.port))
        #expect(await Self.drain(transport).isEmpty)
        #expect(await transport.sent.count == 1)
    }

    @Test func deliversTheSetResponseThenTheAnnouncement() async throws {
        let transport = FakeAiryTransport(try FakeAiry())
        // 主電源を切って入れ直す。入れると全系統が動き出し、その 0xF1 の INF が出る（切ったときは出ない）
        for (tid, power) in [(UInt16(1), UInt8(0x31)), (2, 0x30)] {
            let setC = Frame(tid: tid, seoj: .controller, deoj: .homeAirConditioner(), esv: .setC,
                             properties: [Property(epc: 0x80, edt: [power])])
            try await transport.send(setC.encoded(), to: IPv4Endpoint(host: Self.airy, port: Self.port))
        }
        let received = await Self.drain(transport)
        #expect(try received.map { try Frame(decoding: $0.bytes).esv } == [.setRes, .setRes, .inf])
        #expect(received.map(\.destination) == [FakeAiryTransport.defaultLocal.host, FakeAiryTransport.defaultLocal.host, .echonetMulticast])
        #expect(await transport.device()?.objects[FakeAiry.deviceEOJ]?.values[0x80] == [0x30])
    }

    @Test func aChangeByTheDeviceIsAnnouncedOnlyWhenItShouldBe() async throws {
        let transport = FakeAiryTransport(try FakeAiry())
        // 2025 年に機器が自分から送ってきた keep の 0xF1（docs/airy-protocol.md §3）
        let keep = Hex.bytes("301B4130000030321B41300000313017413000003000000000000000")!
        await transport.change(0xF1, to: keep)
        await transport.change(0xF1, to: keep)  // 変わっていない
        await transport.change(0xFA, to: Hex.bytes("1C1C17FF351D06")!)  // FA はアナウンスの対象外
        let received = await Self.drain(transport)
        #expect(received.count == 1)
        let announcement = try Frame(decoding: try #require(received.first).bytes)
        #expect(announcement.esv == .inf)
        #expect(announcement.properties == [Property(epc: 0xF1, edt: keep)])
        #expect(await transport.device()?.objects[FakeAiry.deviceEOJ]?.values[0xF1] == keep)
    }

    /// DHCP でアドレスが変わったことにする。前のアドレスは黙り、新しいアドレスが応答する
    @Test func aDeviceCanMoveAndLeave() async throws {
        let transport = FakeAiryTransport(devices: [Self.airy: try FakeAiry.numbered(1), Self.second: try FakeAiry(snapshot: .otherAirConditioner)])
        let moved = IPv4Host("192.0.2.77")!
        #expect(await transport.deviceHosts == [Self.airy, Self.second])
        await transport.move(from: Self.airy, to: moved)
        #expect(await transport.deviceHosts == [Self.second, moved])
        try await transport.send(Self.get(0x8D, tid: 1), to: IPv4Endpoint(host: Self.airy, port: Self.port))
        try await transport.send(Self.get(0x8D, tid: 2), to: IPv4Endpoint(host: moved, port: Self.port))
        await transport.remove(at: Self.second)
        await transport.place(try FakeAiry.numbered(3), at: Self.airy)
        #expect(await transport.deviceHosts == [Self.airy, moved])
        #expect(await transport.device(at: moved)?.objects[FakeAiry.deviceEOJ]?.values[0x8D] == Array("000000000001".utf8))
        let received = await Self.drain(transport)
        #expect(received.map(\.source.host) == [moved])
        #expect(try Frame(decoding: try #require(received.first).bytes).tid == 2)
    }

    /// デモやテストで聞いて回るときの、こちらのインターフェース
    @Test func theDefaultInterfaceIsTheDocumentationSubnet() {
        let interface = FakeAiryTransport.defaultInterface
        #expect(interface.address == FakeAiryTransport.defaultLocal.host)
        #expect(interface.isLAN)
        let sweep = LocalNetwork.sweep([interface])
        #expect(sweep.subnets.map(\.description) == ["192.0.2.0/24"])
        #expect(sweep.hosts.contains(FakeAiryTransport.defaultDeviceHost))
        #expect(!sweep.hosts.contains(FakeAiryTransport.defaultLocal.host))
    }

    @Test func waitsForTheLatency() async throws {
        let transport = FakeAiryTransport(try FakeAiry(), latency: .milliseconds(50))
        let started = ContinuousClock.now
        try await transport.send(Self.get(0x80), to: IPv4Endpoint(host: Self.airy, port: Self.port))
        #expect(ContinuousClock.now - started >= .milliseconds(50))
        #expect(await Self.drain(transport).count == 1)
    }
}

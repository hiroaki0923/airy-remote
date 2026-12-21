@testable import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing

/// サブネットを聞いて回って探す（`AiryDiscovery`）。相手はプロセス内の `FakeAiryTransport` で、ソケットは使わない
struct AiryDiscoveryTests {
    static func host(_ last: Int) -> IPv4Host { IPv4Host(numericValue: 0xC000_0200 | UInt32(last)) }  // 192.0.2.x

    /// 聞く相手: 192.0.2.1 から 192.0.2.`count` まで
    static func hosts(_ count: Int) -> [IPv4Host] { (1...count).map(host) }

    /// クライアントの既定は長く待つ。聞いて回るときの `timeout` が使われていなければ、テストが遅くなる
    static func client(_ transport: any EchonetTransport) -> EchonetClient {
        EchonetClient(transport: transport, configuration: .init(timeout: .seconds(10), minimumInterval: .zero))
    }

    static let fast: Duration = .milliseconds(150)

    @Test func findsOnlyTheAiryAmongOtherMakersAndSilentAddresses() async throws {
        let transport = FakeAiryTransport(devices: [
            Self.host(1): try FakeAiry.numbered(1),
            Self.host(2): try AiryProbeTests.otherAirConditioner(),
        ])
        let reports = Reports<AiryScanProgress>()
        let started = ContinuousClock.now
        let found = await AiryDiscovery.scan(
            hosts: Self.hosts(20), client: Self.client(transport), timeout: Self.fast,
            progress: { reports.add($0) }
        )
        #expect(ContinuousClock.now - started < .seconds(3), "the scan's own timeout, not the client's 10 seconds")
        #expect(found == [AiryIdentity(
            host: Self.host(1), eoj: .homeAirConditioner(), serialNumber: Array("000000000001".utf8)
        )])

        let last = try #require(reports.all.last)
        #expect(last == AiryScanProgress(done: 20, total: 20, found: 1, answered: 2, unsent: 0))
        #expect(reports.all.map(\.done) == Array(1...20))

        let sent = await transport.sent
        // 誰もいないアドレスには、0xD6 の Get を1回だけ送る（送り直さない）
        for silent in 3...20 {
            let frames = sent.filter { $0.destination.host == Self.host(silent) }.map(\.frame)
            #expect(frames.count == 1)
            #expect(frames.first?.deoj == .nodeProfile)
            #expect(frames.first?.properties.map(\.epc) == [0xD6])
        }
        // ほかのメーカーのエアコンからは、製造番号も識別番号も読まない
        #expect(sent.filter { $0.destination.host == Self.host(2) }.map { $0.frame.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F]])
        // 読むだけで、書かない
        #expect(sent.allSatisfy { $0.frame.esv == .get })
    }

    @Test func handsOverEachAiryAsItAnswersAndSortsThemByAddress() async throws {
        let transport = FakeAiryTransport(devices: [
            Self.host(30): try FakeAiry.numbered(2),
            Self.host(9): try FakeAiry.numbered(1),
        ])
        let handed = Reports<AiryIdentity>()
        let found = await AiryDiscovery.scan(
            hosts: Self.hosts(40), client: Self.client(transport), timeout: Self.fast, found: { handed.add($0) }
        )
        #expect(found.map(\.host) == [Self.host(9), Self.host(30)])
        #expect(Set(handed.all) == Set(found))
        #expect(found[0].settingsKey != found[1].settingsKey)
        #expect(found.allSatisfy { $0.keySource == .serialNumber })
    }

    @Test func stopsAtTheFirstAiryItIsToldTo() async throws {
        let transport = FakeAiryTransport(devices: [
            Self.host(5): try FakeAiry.numbered(1),
            Self.host(50): try FakeAiry.numbered(2),
        ])
        let hosts = Self.hosts(60)
        let found = await AiryDiscovery.scan(
            hosts: hosts, client: Self.client(transport), concurrency: 4, timeout: Self.fast, until: { _ in true }
        )
        #expect(found.map(\.host) == [Self.host(5)])
        let asked = Set(await transport.sent.map(\.destination.host))
        #expect(asked.count < hosts.count, "the rest of the subnet is not asked")
        #expect(!asked.contains(Self.host(50)))
    }

    /// DHCP でアドレスが変わったエアリーを、製造番号から作ったキーで探し直す。ほかのエアリーとは取り違えない
    @Test func findsTheSameAiryAfterItMoved() async throws {
        let transport = FakeAiryTransport(devices: [
            Self.host(1): try FakeAiry.numbered(1),
            Self.host(30): try FakeAiry.numbered(2),
        ])
        let client = Self.client(transport)
        let saved = try #require(try await AiryConnection.probe(Self.host(1), client: client).first)
        #expect(saved.keySurvivesAddressChange)

        await transport.move(from: Self.host(1), to: Self.host(77))
        let hosts = LocalNetwork.sweep(near: saved.host, on: [FakeAiryTransport.defaultInterface]).hosts
        #expect(hosts.count == 253)
        let moved = try #require(await AiryDiscovery.find(key: saved.settingsKey, among: hosts, client: client, timeout: Self.fast))
        #expect(moved.host == Self.host(77))
        #expect(moved.settingsKey == saved.settingsKey)
        #expect(moved.eoj == saved.eoj)

        let nobody = await AiryDiscovery.find(key: "s0000000000000000", among: Self.hosts(40), client: client, timeout: Self.fast)
        #expect(nobody == nil)
    }

    /// 0x8D の読めないエアリーは、ノードプロファイルの 0x83 から作ったキーで探し直せる
    @Test func findsAnAiryWithoutASerialNumberByItsIdentificationNumber() async throws {
        let blank = Snapshot.sanitized.replacing(0x8D, with: nil)
        let transport = FakeAiryTransport(devices: [
            Self.host(1): try FakeAiry(snapshot: blank, identificationNumber: FakeAiry.identificationNumber(0x21)),
            Self.host(2): try FakeAiry(snapshot: blank, identificationNumber: FakeAiry.identificationNumber(0x22)),
        ])
        let client = Self.client(transport)
        let found = await AiryDiscovery.scan(hosts: Self.hosts(10), client: client, timeout: Self.fast)
        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.keySource == .identificationNumber })
        #expect(found[0].settingsKey != found[1].settingsKey)

        await transport.move(from: Self.host(1), to: Self.host(8))
        let moved = await AiryDiscovery.find(key: found[0].settingsKey, among: Self.hosts(10), client: client, timeout: Self.fast)
        #expect(moved?.host == Self.host(8))
    }

    /// 聞いて回るときの最初の Get は送り直さない。ノードが応答した後の Get は、`probe` と同じく1回だけ送り直す
    @Test func onlyTheFirstGetToAnAddressGoesUnrepeated() async throws {
        // 最初の 0xD6 を落とすと、そのアドレスは誰もいないものとして終わる
        let firstDropped = InterceptingTransport(FakeAiryTransport(try FakeAiry.numbered(1))) { frame, _ in
            frame.properties.map(\.epc) == [0xD6] ? .drop : .pass
        }
        let missed = await AiryDiscovery.scan(hosts: [Self.host(1)], client: Self.client(firstDropped), timeout: Self.fast)
        #expect(missed.isEmpty)
        #expect(await firstDropped.attempts.count == 1)

        // 0x8D の最初の Get を落としても、送り直して製造番号からキーを作る（IP から作ったキーでは、探し直しで一致しない）
        let serialDropped = InterceptingTransport(FakeAiryTransport(try FakeAiry.numbered(1))) { frame, index in
            frame.properties.map(\.epc) == [0x8D] && index == 2 ? .drop : .pass
        }
        let found = await AiryDiscovery.scan(hosts: [Self.host(1)], client: Self.client(serialDropped), timeout: Self.fast)
        #expect(found.first?.keySource == .serialNumber)
        #expect(await serialDropped.attempts.map { $0.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F], [0x8D], [0x8D]])
    }

    /// 0x8D が 0x9F にあるのに、送り直しても答えなければ、0x83 や IP から作った別のキーでは覚えない。
    /// そのエアリーは今回は応答しなかったものとして扱う（探し直しで保存したキーと一致しなくなり、名前も別のキーの下に入るので）
    @Test func aSerialNumberThatGoesUnansweredIsNotReplacedByAnotherKey() async throws {
        let transport = InterceptingTransport(FakeAiryTransport(try FakeAiry.numbered(1))) { frame, _ in
            frame.properties.map(\.epc) == [0x8D] ? .drop : .pass
        }
        let client = Self.client(transport)
        let found = await AiryDiscovery.scan(hosts: [Self.host(1)], client: client, timeout: Self.fast)
        #expect(found.isEmpty)
        #expect(await transport.attempts.map { $0.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F], [0x8D], [0x8D]])

        let saved = AiryIdentity(host: Self.host(9), eoj: .homeAirConditioner(), serialNumber: Array("000000000001".utf8))
        #expect(await AiryDiscovery.find(key: saved.settingsKey, among: [Self.host(1)], client: client, timeout: Self.fast) == nil)
    }

    /// ノードの 0x83 も同じ: 送り直しても答えなければ、IP から作ったキーにはしない
    @Test func anIdentificationNumberThatGoesUnansweredIsNotReplacedByTheAddress() async throws {
        let blank = Snapshot.sanitized.replacing(0x8D, with: nil)
        let transport = InterceptingTransport(FakeAiryTransport(try FakeAiry(snapshot: blank, identificationNumber: FakeAiry.identificationNumber(0x21)))) { frame, _ in
            frame.properties.map(\.epc) == [0x83] ? .drop : .pass
        }
        let found = await AiryDiscovery.scan(hosts: [Self.host(1)], client: Self.client(transport), timeout: Self.fast)
        #expect(found.isEmpty)
        #expect(await transport.attempts.map { $0.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F], [0x8D], [0x83], [0x83]])
    }

    /// 探し直し（`find`）は1回しか探さないので、最初の 0xD6 が落ちても送り直して見つける（`scan` の既定は送り直さない）
    @Test func findingAgainAsksEachAddressTwiceBeforeGivingUp() async throws {
        let saved = AiryIdentity(host: Self.host(1), eoj: .homeAirConditioner(), serialNumber: Array("000000000001".utf8))
        /// 10 件のアドレスへの最初の 0xD6（最初の 10 件）を落とす
        func firstRoundDropped() throws -> InterceptingTransport {
            InterceptingTransport(FakeAiryTransport(devices: [Self.host(7): try FakeAiry.numbered(1)])) { frame, index in
                frame.properties.map(\.epc) == [0xD6] && index < 10 ? .drop : .pass
            }
        }
        let scanned = try firstRoundDropped()
        #expect(await AiryDiscovery.scan(hosts: Self.hosts(10), client: Self.client(scanned), timeout: Self.fast).isEmpty)
        #expect(await scanned.attempts.count == 10)

        let looked = try firstRoundDropped()
        let moved = await AiryDiscovery.find(key: saved.settingsKey, among: Self.hosts(10), client: Self.client(looked), timeout: Self.fast)
        #expect(moved?.host == Self.host(7))
    }

    /// 同時に聞くのは `concurrency` 件まで。誰もいないアドレスは、それぞれ `timeout` 1回分かかる
    @Test func asksNoMoreThanTheConcurrencyAtOnce() async throws {
        let transport = FakeAiryTransport(devices: [:])
        let client = Self.client(transport)
        let started = ContinuousClock.now
        let scan = Task {
            await AiryDiscovery.scan(hosts: Self.hosts(12), client: client, concurrency: 4, timeout: .milliseconds(300))
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await transport.sent.count == 4)
        let found = await scan.value
        #expect(found.isEmpty)
        #expect(ContinuousClock.now - started >= .milliseconds(900), "three rounds of four")
        #expect(await transport.sent.count == 12)
    }

    /// 送れなければ（ローカルネットワークの許可が無いときなど）、待たずに次へ進み、送れなかった数を知らせる
    @Test func countsAddressesItCouldNotSendTo() async throws {
        let transport = RefusingTransport()
        let reports = Reports<AiryScanProgress>()
        let started = ContinuousClock.now
        let found = await AiryDiscovery.scan(
            hosts: Self.hosts(30), client: Self.client(transport), timeout: .seconds(5), progress: { reports.add($0) }
        )
        #expect(found.isEmpty)
        #expect(reports.all.last == AiryScanProgress(done: 30, total: 30, found: 0, answered: 0, unsent: 30))
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func stopsAskingWhenCancelled() async throws {
        let transport = FakeAiryTransport(devices: [:])
        let client = Self.client(transport)
        let scan = Task {
            await AiryDiscovery.scan(hosts: Self.hosts(40), client: client, concurrency: 4, timeout: .milliseconds(200))
        }
        try await Task.sleep(for: .milliseconds(100))
        scan.cancel()
        #expect(await scan.value.isEmpty)
        #expect(await transport.sent.count == 4, "what was sent is waited out; nothing new is sent")
    }

    @Test func nothingToAskIsNothingFound() async throws {
        let transport = FakeAiryTransport(try FakeAiry())
        let client = Self.client(transport)  // 1つのトランスポートにクライアントは1つ
        let reports = Reports<AiryScanProgress>()
        #expect(await AiryDiscovery.scan(hosts: [], client: client, progress: { reports.add($0) }).isEmpty)
        #expect(reports.all.isEmpty)
        // 同じアドレスは1回だけ聞く
        let found = await AiryDiscovery.scan(
            hosts: [Fixture.airyHost, Fixture.airyHost], client: client, timeout: Self.fast, progress: { reports.add($0) }
        )
        #expect(found.count == 1)
        #expect(reports.all.last?.total == 1)
    }

    @Test func neverSpellsOutTheIdentifyingNumbers() async throws {
        let identification = FakeAiry.identificationNumber(0x5A)
        let transport = FakeAiryTransport(try FakeAiry(snapshot: Snapshot.sanitized.replacing(0x8D, with: nil), identificationNumber: identification))
        let identity = try #require(await AiryDiscovery.scan(hosts: [Fixture.airyHost], client: Self.client(transport), timeout: Self.fast).first)
        let encoded = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
        for text in [identity.description, identity.settingsKey, encoded, "\(identity)"] {
            #expect(!text.uppercased().contains(Hex.string(identification)))
        }
    }
}

/// どこへも送れないトランスポート（ローカルネットワークの許可が無い iPhone の代わり）
private final class RefusingTransport: EchonetTransport {
    let datagrams: AsyncStream<Datagram>

    init() {
        datagrams = AsyncStream { _ in }
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        throw SocketError("sendto \(endpoint)", code: 65)  // EHOSTUNREACH（Darwin）。値は何でもよい
    }
}

/// `@Sendable` の閉包から集めたもの
private final class Reports<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    func add(_ item: Element) { lock.withLock { items.append(item) } }
    var all: [Element] { lock.withLock { items } }
}

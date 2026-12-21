@testable import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Testing

/// IP を手で入れたときの確かめ方（CLAUDE.md「発見」の 1）
struct AiryProbeTests {
    static let otherHost = IPv4Host("192.0.2.2")!

    /// ほかのメーカーの普通のエアコン（`Snapshot.otherAirConditioner`。値は推測で作った）。
    /// 0x8A は架空のコードで、0x9F に 0xF0–0xFE が無い
    static func otherAirConditioner() throws -> FakeAiry {
        try FakeAiry(snapshot: .otherAirConditioner, identificationNumber: FakeAiry.identificationNumber(0x02, manufacturer: [0xFF, 0xFF, 0xFE]))
    }

    @Test func findsTheAiry() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        #expect(found == [AiryIdentity(
            host: Fixture.airyHost, eoj: .homeAirConditioner(), serialNumber: Array("000000000000".utf8)
        )])
        let sent = await transport.sent.map(\.frame)
        #expect(sent.map(\.deoj) == [.nodeProfile, .homeAirConditioner(), .homeAirConditioner()])
        #expect(sent.map { $0.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F], [0x8D]])
        #expect(sent.allSatisfy { $0.esv == .get && $0.seoj == .controller })
    }

    @Test func tellsAnotherMakersAirConditionerApart() async throws {
        let transport = FakeAiryTransport(devices: [
            Fixture.airyHost: try Fixture.fake(), Self.otherHost: try Self.otherAirConditioner(),
        ])
        let client = Fixture.client(transport)
        await #expect(throws: AiryError.notAnAiry) {
            try await AiryConnection.probe(Self.otherHost, client: client)
        }
        // エアリーではないものの製造番号は読まない
        #expect(await transport.sent.filter { $0.destination.host == Self.otherHost }.count == 2)
        #expect(try await AiryConnection.probe(Fixture.airyHost, client: client).count == 1)
    }

    @Test func needsBothTheMakerAndTheProperties() {
        let airyMap = PropertyMap.encode(Hex.bytes(
            "8081828485868788898A8C8D8F97999A9D9E9FA0AAB0B3B4B9BABBBECDF0F1F2F3F4F5F6F7F8F9FAFBFCFDFE"
        )!)
        #expect(AiryConnection.isAiry(manufacturer: [0x00, 0x00, 0x88], getMap: airyMap))
        #expect(!AiryConnection.isAiry(manufacturer: [0x00, 0x00, 0x06], getMap: airyMap))
        #expect(!AiryConnection.isAiry(manufacturer: nil, getMap: airyMap))
        // メーカーコードが同じでも、0xF1 と 0xFA が無ければエアリーではない（推測で作ったマップ）
        #expect(!AiryConnection.isAiry(manufacturer: [0x00, 0x00, 0x88], getMap: PropertyMap.encode([0x80, 0x8A, 0x9F, 0xF1])))
        #expect(!AiryConnection.isAiry(manufacturer: [0x00, 0x00, 0x88], getMap: [0x05, 0x80]))
        #expect(!AiryConnection.isAiry(manufacturer: [0x00, 0x00, 0x88], getMap: nil))
    }

    @Test func readsTheInstanceList() {
        #expect(AiryConnection.instanceList([0x01, 0x01, 0x30, 0x01]) == [.homeAirConditioner()])
        #expect(AiryConnection.instanceList([0x02, 0x01, 0x30, 0x01, 0x02, 0x7B, 0x01]) == [.homeAirConditioner(), EOJ(0x02, 0x7B, 0x01)])
        #expect(AiryConnection.instanceList([0x00]) == [])
        #expect(AiryConnection.instanceList([0x02, 0x01, 0x30, 0x01]) == nil)
        #expect(AiryConnection.instanceList([]) == nil)
    }

    @Test func silenceIsNoResponse() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        await #expect(throws: AiryError.noResponse) {
            try await AiryConnection.probe(IPv4Host("192.0.2.99")!, client: Fixture.client(transport, timeout: .milliseconds(100)))
        }
        // Get は1回だけ送り直す
        #expect(await transport.sent.count == 2)
    }

    @Test func aNodeWithoutAnAirConditionerIsNotAnAiry() async throws {
        var fake = try Fixture.fake()
        _ = fake.change(0xD6, to: [0x01, 0x02, 0x7B, 0x01], of: .nodeProfile)
        let transport = FakeAiryTransport(fake)
        await #expect(throws: AiryError.notAnAiry) {
            try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        }
        #expect(await transport.sent.count == 1)
    }

    @Test func anUnreadableInstanceListFallsBackToInstanceOne() async throws {
        var fake = try Fixture.fake()
        _ = fake.change(0xD6, to: [0x02, 0x01, 0x30, 0x01], of: .nodeProfile)  // 数と長さが合わない
        let transport = FakeAiryTransport(fake)
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        #expect(found.map(\.eoj) == [.homeAirConditioner(instance: 1)])
    }

    @Test func anInstanceCanBeGivenInsteadOfReadingTheList() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport), instance: 0x01)
        #expect(found.count == 1)
        #expect(await transport.sent.allSatisfy { $0.frame.deoj != .nodeProfile })
        // 無いインスタンスは応答しない
        await #expect(throws: AiryError.noResponse) {
            try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport, timeout: .milliseconds(100)), instance: 0x02)
        }
    }

    /// 0x8D が読めなければ、ノードプロファイルの 0x83 からキーを作る。IP が変わっても同じキーになる
    @Test func withoutASerialNumberTheKeyComesFromTheIdentificationNumber() async throws {
        let snapshot = Snapshot.sanitized.replacing(0x8D, with: nil)  // Get マップにはあるが値が無い → Get_SNA
        let identification = FakeAiry.identificationNumber(0x07)
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot, identificationNumber: identification))
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        let identity = try #require(found.first)
        #expect(identity.keySource == .identificationNumber)
        #expect(identity == AiryIdentity(
            host: Fixture.airyHost, eoj: .homeAirConditioner(), serialNumber: nil, identificationNumber: identification
        ))
        #expect(identity.settingsKey == AiryIdentity(
            host: AiryProbeTests.otherHost, eoj: .homeAirConditioner(), serialNumber: nil, identificationNumber: identification
        ).settingsKey)
        let sent = await transport.sent.map(\.frame)
        #expect(sent.map { $0.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F], [0x8D], [0x83]])
        #expect(sent.last?.deoj == .nodeProfile)
    }

    /// 0x8D が空白だけ（番号を入れていない機器）でも、0x83 に回す
    @Test func aBlankSerialNumberIsPassedOver() async throws {
        let snapshot = Snapshot.sanitized.replacing(0x8D, with: [UInt8](repeating: 0x20, count: 12))
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot, identificationNumber: FakeAiry.identificationNumber(0x07)))
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        #expect(found.first?.keySource == .identificationNumber)
    }

    /// 0x9F に 0x8D が無ければ、0x8D は読まずに 0x83 に回す
    @Test func aSerialNumberMissingFromTheGetMapIsNotAskedFor() async throws {
        // スナップショットの 0x9F は、件数の後に EPC を並べた形（FakeAiry が規格どおりの形に直す）
        let map = try #require(try Snapshot.sanitized.deviceProperties()[0x9F])
        let listed = map.dropFirst().filter { $0 != 0x8D }
        #expect(listed.count == map.count - 2)
        let withoutSerial = [UInt8(listed.count)] + listed
        let snapshot = Snapshot.sanitized.replacing(0x9F, with: withoutSerial).replacing(0x8D, with: nil)
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot, identificationNumber: FakeAiry.identificationNumber(0x07)))
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        #expect(found.first?.keySource == .identificationNumber)
        #expect(await transport.sent.map { $0.frame.properties.map(\.epc) } == [[0xD6], [0x8A, 0x9F], [0x83]])
    }

    /// 0x8D に送り直しても答えなければ、ほかのキーで見つけたことにはせず、応答が無いとする
    @Test func anUnansweredSerialNumberIsNoResponse() async throws {
        let transport = InterceptingTransport(FakeAiryTransport(try Fixture.fake())) { frame, _ in
            frame.properties.map(\.epc) == [0x8D] ? .drop : .pass
        }
        await #expect(throws: AiryError.noResponse) {
            try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport, timeout: .milliseconds(100)))
        }
        #expect(await transport.attempts.map { $0.properties.map(\.epc) }.contains([0x83]) == false)
    }

    @Test func withNeitherNumberTheKeyComesFromTheAddress() async throws {
        let snapshot = Snapshot.sanitized.replacing(0x8D, with: nil)
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot, identificationNumber: nil))
        let found = try await AiryConnection.probe(Fixture.airyHost, client: Fixture.client(transport))
        #expect(found.first?.keySource == .address)
        #expect(found.first?.settingsKey == AiryIdentity(host: Fixture.airyHost, eoj: .homeAirConditioner(), serialNumber: nil).settingsKey)
    }
}

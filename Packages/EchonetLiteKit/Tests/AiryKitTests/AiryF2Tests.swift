import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Testing

struct AiryF2Tests {
    /// 実機の 0xF2 の先頭の 5 バイト（ASCII の `03310`。docs/airy-protocol.md §5）。その先は載せない（`F2[40..51]` が製造番号）
    static let head: [UInt8] = [0x30, 0x33, 0x33, 0x31, 0x30]

    @Test func theSecondToFifthCharactersAreTheKindsOfTheSystems() {
        let f2 = AiryF2(Self.head)
        #expect((0..<4).map { f2.kind(of: $0) } == [0x33, 0x33, 0x31, 0x30])
        #expect((0..<4).map { f2.isBase($0) } == [false, false, true, false])
        #expect(f2.kind(of: 4) == nil)
        #expect(f2.kind(of: -1) == nil)
    }

    @Test func officialAppTreatsTheSystemMarkedOneAsTheBase() {
        // 0xF2 が `01330` のとき、公式アプリ（iOS 版）は系統 A の運転とおすすめタイマーを薄くし、系統 C をふつうに出した（2026-12-21）
        let swapped = AiryF2(Array("01330".utf8))
        #expect((0..<3).map { swapped.isBase($0) } == [true, false, false])
    }

    @Test func keepsOnlyTheHead() {
        // 全体を渡しても、製造番号のあるところは持たない
        let whole = Self.head + [UInt8](repeating: 0xEE, count: 48)
        #expect(AiryF2(whole).head == Self.head)
        let unit = AiryUnit(identity: Fixture.identity, properties: [0xF2: whole])
        #expect(unit.properties[0xF2] == Self.head)
    }

    @Test func aShortOrMissingValueHasNoBase() {
        #expect(!AiryF2([0x30, 0x31]).isBase(1))
        #expect(AiryF2([0x30, 0x31]).isBase(0))
        #expect(!AiryUnit(identity: Fixture.identity, properties: [:]).isBase(2))
    }

    @Test func theBaseRestsOnlyInCooling() {
        func unit(_ mode: UInt8) -> AiryUnit {
            AiryUnit(identity: Fixture.identity, properties: [0xF2: Self.head, 0xB0: [mode]])
        }
        #expect(unit(0x42).isRestingBase(2))
        #expect(!unit(0x42).isRestingBase(1))
        #expect(!unit(0x43).isRestingBase(2))  // 暖房
        #expect(!unit(0x44).isRestingBase(2))  // 除湿（系統 C は動く。docs/airy-protocol.md §6）
    }

    @Test func theConnectionReadsItOnce() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport)
        #expect(!(try await connection.poll()).isBase(2))  // 定期の読み出しには入っていない
        let first = try await connection.readLayout()
        #expect(first.isBase(2))
        #expect(first.properties[0xF2] == Self.head)
        #expect(first.channels.count == 3)  // 読んであった値は残る
        #expect(try await connection.readLayout().isBase(2))
        #expect(try await connection.poll().isBase(2))  // 定期の読み出しで消えない
        let gets = await transport.sent.map(\.frame).filter { $0.esv == .get }.map { $0.properties.map(\.epc) }
        #expect(gets == [AiryEPC.pollSet, [0xF2, 0xF4, 0xF5], AiryEPC.pollSet])  // 公式アプリと同じ `F2 F4 F5`
    }

    @Test func aDeviceWithoutF2HasNoBaseAndIsNotAskedAgain() async throws {
        let transport = FakeAiryTransport(try FakeAiry(snapshot: Snapshot.sanitized.replacing(0xF2, with: nil)))
        let connection = Fixture.connection(transport)
        _ = try await connection.poll()
        let first = try await connection.readLayout()
        #expect(!first.isBase(2))
        #expect(first.channels.count == 3)  // ほかは読めている
        _ = try await connection.readLayout()
        #expect(await transport.sent.map(\.frame).filter { $0.properties.map(\.epc).contains(0xF2) }.count == 1)
    }

    @Test func anAnnouncementCannotBringInTheWholeValue() async throws {
        let connection = Fixture.connection(FakeAiryTransport(try Fixture.fake()))
        let whole = Self.head + [UInt8](repeating: 0xEE, count: 48)
        let inf = Frame(tid: 1, seoj: .homeAirConditioner(), deoj: .nodeProfile, esv: .inf, properties: [Property(epc: 0xF2, edt: whole)])
        let unit = await connection.update(with: IncomingFrame(frame: inf, source: IPv4Endpoint(host: Fixture.airyHost, port: 3610), destination: nil))
        #expect(unit?.properties[0xF2] == nil)
    }
}

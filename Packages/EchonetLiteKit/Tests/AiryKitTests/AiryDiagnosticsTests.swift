import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Testing

/// 診断情報: 何を読み、何を落とすか
struct AiryDiagnosticsTests {
    /// 製造番号のつもりの値（作りもの）。診断情報のどこにも出てはいけない
    static let serial = "414243444546474849303132"
    /// 0xF2 の全体（作りもの）。先頭の 5 バイトの後ろに、製造番号のつもりの値を置く
    static let layout = "3033333130" + String(repeating: "00", count: 35) + serial + "00"

    static func fake() throws -> FakeAiry {
        try Fixture.fake(["8D": serial, "8C": "4D4F44454C2D58585858FFFF", "F2": layout, "F6": "DEADBEEF"])
    }

    static func entry(_ epc: UInt8, in diagnostics: AiryDiagnostics) -> AiryDiagnostics.Value? {
        diagnostics.entries.first { $0.epc == epc }?.value
    }

    @Test func identifyingPropertiesAreNeverAskedFor() async throws {
        let transport = FakeAiryTransport(try Self.fake())
        _ = try await Fixture.connection(transport).diagnose()
        let asked = Set(await transport.sent.map(\.frame).filter { $0.deoj == .homeAirConditioner() }.flatMap { $0.properties.map(\.epc) })
        // 設置場所、識別番号、製造番号、製造年月日、積算運転時間
        #expect(asked.isDisjoint(with: [0x81, 0x83, 0x8D, 0x8E, 0x9A]))
        #expect(asked.contains(0xF1))
        // ノードプロファイルからは、インスタンスリストだけ
        let node = await transport.sent.map(\.frame).filter { $0.deoj == .nodeProfile }.flatMap { $0.properties.map(\.epc) }
        #expect(node == [0xD6])
    }

    @Test func readsAtMostTwelvePropertiesInOneGet() async throws {
        let transport = FakeAiryTransport(try Self.fake())
        _ = try await Fixture.connection(transport).diagnose()
        let sizes = await transport.sent.map(\.frame).filter { $0.esv == .get }.map(\.properties.count)
        #expect(sizes.allSatisfy { $0 <= 12 })
    }

    @Test func layoutKeepsOnlyItsHeadAndUnknownPropertiesOnlyTheirLength() async throws {
        let transport = FakeAiryTransport(try Self.fake())
        let diagnostics = try await Fixture.connection(transport).diagnose()
        #expect(Self.entry(0xF2, in: diagnostics) == .head(Hex.bytes("3033333130")!, length: 53))
        #expect(Self.entry(0xF6, in: diagnostics) == .lengthOnly(4))
        #expect(Self.entry(0xF8, in: diagnostics) == .lengthOnly(240))
        #expect(Self.entry(0x8D, in: diagnostics) == .unread)
        // 商品コード（型式）は、そのまま出す
        #expect(Self.entry(0x8C, in: diagnostics) == .whole(Hex.bytes("4D4F44454C2D58585858FFFF")!))
        #expect(Self.entry(0x9A, in: diagnostics) == .unread)
        #expect(Self.entry(0x86, in: diagnostics) == .whole(Hex.bytes("03000088000000")!))
        #expect(Self.entry(0xF1, in: diagnostics) == .whole(Vectors.received2025))
        #expect(Self.entry(0xFA, in: diagnostics) == .whole(Vectors.roomTemperatures2025))
        #expect(Self.entry(0x80, in: diagnostics) == .whole([0x30]))
        #expect(diagnostics.instanceList == [0x01, 0x01, 0x30, 0x01])
    }

    @Test func nothingIdentifyingSurvivesAnywhereInTheResult() async throws {
        let transport = FakeAiryTransport(try Self.fake())
        let diagnostics = try await Fixture.connection(transport).diagnose()
        // 値として持っているバイトを全部つなげても、製造番号のつもりの値も、0xF6 の中身も出てこない
        var kept: [UInt8] = diagnostics.instanceList ?? []
        for entry in diagnostics.entries {
            switch entry.value {
            case .whole(let bytes), .head(let bytes, _): kept += [0xFF, 0xFE] + bytes
            case .lengthOnly, .unread, .missing: break
            }
        }
        let text = Hex.string(kept).uppercased()
        #expect(!text.contains(Self.serial))
        #expect(!text.contains("DEADBEEF"))
    }

    @Test func aPropertyTheDeviceDoesNotReturnIsReportedAsMissing() async throws {
        var snapshot = Snapshot.sanitized
        snapshot.deviceObject["F5"] = nil  // 0x9F には載っているが、値を返さない
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot))
        let diagnostics = try await Fixture.connection(transport).diagnose()
        #expect(Self.entry(0xF5, in: diagnostics) == .missing)
        #expect(Self.entry(0xF4, in: diagnostics) != .missing)
    }

    @Test func diagnosingDoesNotChangeWhatTheConnectionRemembers() async throws {
        let transport = FakeAiryTransport(try Self.fake())
        let connection = Fixture.connection(transport)
        _ = try await connection.diagnose()
        #expect(await connection.unit.properties.isEmpty)
    }

    @Test func noAnswerIsReportedAsNoResponse() async throws {
        let transport = InterceptingTransport(FakeAiryTransport(try Self.fake())) { _, _ in .drop }
        await #expect(throws: AiryError.noResponse) {
            _ = try await Fixture.connection(transport).diagnose()
        }
    }

    @Test func unknownManufacturerPropertiesAreLengthOnlyByDefault() {
        // 中身が分かっているものだけを出す。新しく読むようになった EPC を、うっかり丸ごと出さないための歯止め
        let whole = (0xF0...0xFF).filter { AiryDiagnostics.disclosure(of: UInt8($0)) == .whole }
        #expect(whole == [0xF0, 0xF1, 0xF3, 0xF4, 0xF5, 0xFA])
        #expect(AiryDiagnostics.disclosure(of: 0xF2) == .head(5))
    }
}

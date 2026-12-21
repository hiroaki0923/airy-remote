import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// 診断情報: 書き出す文字に、入れると言ったものが入り、入れないと言ったものが入らないこと
@MainActor
struct DiagnosticsTests {
    static let context = DiagnosticsReport.Context(
        created: Date(timeIntervalSince1970: 1_797_840_000), app: "1.0 (7)", device: "iPhone17,3 / iOS 26.2", demo: false,
        updates: "定期的な読み込みで反映", setpointRange: 16...30
    )

    static func diagnostics(_ values: [UInt8: [UInt8]], listed: Set<UInt8>? = nil) -> AiryDiagnostics {
        AiryDiagnostics(
            identity: AiryIdentity(host: FakeAiryTransport.defaultDeviceHost, eoj: .homeAirConditioner(), settingsKey: "s0123456789abcdef"),
            instanceList: [0x01, 0x01, 0x30, 0x01], listed: listed ?? Set(values.keys), values: values
        )
    }

    @Test func theTextListsEachPropertyWithItsLength() {
        let text = DiagnosticsReport.text(Self.diagnostics([0x80: [0x30], 0xFA: Hex.bytes("1C1C17FF351D06")!]), Self.context)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.contains("80 (1) 30"))
        #expect(lines.contains("FA (7) 1C1C17FF351D06"))
        #expect(lines.contains("D6 (4) 01013001"))
        #expect(lines.contains("アプリ: 1.0 (7)"))
        #expect(lines.contains("機器オブジェクト: 0x013001"))
        #expect(lines.contains("設定温度の範囲: 16〜30℃"))
    }

    @Test func withheldValuesAreSaidAsWithheld() {
        let layout = Hex.bytes("3033333130")! + [UInt8](repeating: 0x5A, count: 48)
        let text = DiagnosticsReport.text(
            Self.diagnostics([0xF2: layout, 0xF8: [UInt8](repeating: 0x5A, count: 240)], listed: [0x8D, 0xF2, 0xF5, 0xF8]),
            Self.context
        )
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.contains("8D 読み込んでいません"))
        #expect(lines.contains("F2 (53) 3033333130 … 先頭の 5 バイトだけ"))
        #expect(lines.contains("F5 値が返りませんでした"))
        #expect(lines.contains("F8 (240) 長さだけ"))
        #expect(!text.contains("5A5A"))
    }

    @Test func theTextCarriesNeitherTheAddressNorTheSettingsKey() {
        let text = DiagnosticsReport.text(Self.diagnostics([0x80: [0x30]]), Self.context)
        #expect(!text.contains(FakeAiryTransport.defaultDeviceHost.description))
        #expect(!text.contains("s0123456789abcdef"))
        #expect(!text.contains("192."))
    }

    @Test func theTimestampDoesNotDependOnTheRegion() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        #expect(DiagnosticsReport.timestamp(Date(timeIntervalSince1970: 1_797_840_000), timeZone: tokyo) == "2026-12-21 17:00")
    }

    @Test func theModelMakesTheTextFromTheDemoWithoutNamesOrSerial() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        model.setUnitName("なまえのゾーン")
        model.setChannelName("なまえの系統", for: 1)
        let before = model.unit

        guard case .ready(let text) = await model.makeDiagnostics() else {
            Issue.record("診断情報を作れなかった")
            return
        }
        #expect(text.contains("接続先: デモ"))
        #expect(text.contains("F1 (28) 301B4130000030311B41300000313017413000003000000000000000"))
        #expect(text.contains("8D 読み込んでいません"))
        #expect(text.contains("8C (12) 000000000000000000000000"))  // 商品コードは入れる（偽のエアリーの値は 0）
        #expect(!text.contains("なまえ"))
        #expect(!text.contains("303030303030303030303030"))  // 偽のエアリーの 0x8D
        #expect(!text.contains(FakeAiryTransport.defaultDeviceHost.description))
        #expect(model.unit == before)  // 画面の状態は変えない
        // 偽のエアリーに送ったのは Get だけ
        let sent = try #require(bench.demoTransport)
        #expect(await sent.sent.map(\.frame).allSatisfy { $0.esv == .get })
    }

    @Test func withoutAConnectionItSaysSoInsteadOfFailingSilently() async {
        let bench = Bench()
        defer { bench.throwAway() }
        let outcome = await bench.model().makeDiagnostics()
        guard case .failed(let message) = outcome else {
            Issue.record("つながっていないのに作れた")
            return
        }
        #expect(message.contains("つながっていません"))
    }
}

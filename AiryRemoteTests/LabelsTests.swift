import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// 画面に出す言葉と、切り替えのどちら側を選んで出すか
struct LabelsTests {
    /// 系統のタイルの「運転」の切り替えは、通常運転のときだけ ON。キープは OFF の側に出す（公式アプリの「OFF／キープ」と同じまとめ方）。
    /// 知らない値も OFF の側に出す（切り替えには2つの位置しかない）。札は生の値のまま
    @Test func keepAndUnknownValuesAreShownOnTheOffSideOfTheRunSwitch() {
        #expect(AiryOperation.on.runSwitchIsOn)
        #expect(!AiryOperation.off.runSwitchIsOn)
        #expect(!AiryOperation.keep.runSwitchIsOn)
        #expect(!AiryOperation.unknown(0x33).runSwitchIsOn)
        #expect(AiryOperation.keep.text == "キープ")
        #expect(AiryOperation.unknown(0x33).text == "不明（0x33）")
    }

    /// 全体のタイルと帯、VoiceOver、全体のシートの注記に出す運転モード
    @Test(arguments: Self.modeTexts)
    func theModeIsSaidWithTheDehumidifyingStrength(_ properties: [UInt8: [UInt8]], _ expected: String) {
        #expect(unit(properties).modeText == expected)
    }

    static let modeTexts: [([UInt8: [UInt8]], String)] = [
        ([:], "—"),
        ([0xB0: [0x42]], "冷房"),
        ([0xB0: [0x43]], "暖房"),
        ([0xB0: [0x44], 0xB4: [0x3C]], "除湿（中）"),
        ([0xB0: [0x44], 0xB4: [0x28]], "除湿（40%）"),
        ([0xB0: [0x44]], "除湿（—）"),
        ([0xB0: [0x41]], "自動"),
        ([0xB0: [0x45]], "送風"),
        ([0xB0: [0x40]], "その他（0x40）"),
    ]

    /// 全体のタイルは、名前を大きく、括弧に入れる言葉を小さく出す。
    /// 除湿の強さと、名前の無い値の生の値は、名前と分けておく（「除湿 中」と括弧なしで並べない。「その他（0x…」と切らない）
    @Test(arguments: Self.modeParts)
    func theTileSplitsTheModeIntoNameAndBracketedDetail(_ properties: [UInt8: [UInt8]], _ expected: ModePartsCase) {
        let parts = unit(properties).modeParts
        #expect(parts.name == expected.name)
        #expect(parts.detail == expected.detail)
    }

    struct ModePartsCase: Sendable {
        let name: String
        let detail: String?
    }

    static let modeParts: [([UInt8: [UInt8]], ModePartsCase)] = [
        ([:], ModePartsCase(name: "—", detail: nil)),
        ([0xB0: [0x42]], ModePartsCase(name: "冷房", detail: nil)),
        ([0xB0: [0x44], 0xB4: [0x3C]], ModePartsCase(name: "除湿", detail: "中")),
        ([0xB0: [0x44], 0xB4: [0x37]], ModePartsCase(name: "除湿", detail: "55%")),
        ([0xB0: [0x44]], ModePartsCase(name: "除湿", detail: "—")),
        ([0xB0: [0x41]], ModePartsCase(name: "自動", detail: nil)),
        ([0xB0: [0x40]], ModePartsCase(name: "その他", detail: "0x40")),
    ]

    /// 設定画面の「更新」。どのモードでも、定期の読み出しを続けていることを言う
    @Test func everyUpdateModeSaysThatPollingGoesOn() {
        let modes: [UpdateMode] = [.polling, .couldNotJoin, .waiting, .announced(Date(timeIntervalSince1970: 0))]
        for mode in modes {
            #expect(mode.explanation(pollSeconds: 30).contains("30 秒ごと"))
        }
        #expect(UpdateMode.polling.text == "定期的な読み込みで反映")
        #expect(UpdateMode.couldNotJoin.text == "定期的な読み込みで反映")
        #expect(UpdateMode.waiting.text == "通知を待っています")
        #expect(UpdateMode.announced(Date(timeIntervalSince1970: 0)).text == "通知ですぐに反映")
    }

    private func unit(_ properties: [UInt8: [UInt8]]) -> AiryUnit {
        let identity = AiryIdentity(host: FakeAiryTransport.defaultDeviceHost, eoj: .homeAirConditioner(), settingsKey: "labels")
        return AiryUnit(identity: identity, properties: properties)
    }

    /// 失敗の文言は、調べるときの言葉（「書き込み」「0xF1 を読めません」）ではなく、使う人の言葉で出す。番号は末尾に添えるだけ
    @Test func failuresAreWordedForThePersonUsingTheApp() {
        #expect(AiryError.rejected(epcs: [0xF1]).userText == "快適エアリーに受け付けられませんでした（0xF1）")
        #expect(AiryError.notApplied(epcs: [0xF4, 0xF5]).userText == "送りましたが、快適エアリーの設定は変わりませんでした（0xF4 0xF5）")
        #expect(AiryError.unreadable(epc: 0xF3).userText == "快適エアリーの状態を読み込めませんでした（0xF3）")
        #expect(AiryError.setpointOutOfRange(31, 16...30).userText == "設定温度 31℃ は、設定した範囲（16〜30℃）の外です")
        for error in [AiryError.noResponse, .rejected(epcs: [0x80]), .unconfirmed(epcs: [0xB0]), .malformed(epc: 0xF0), .unwritableValue] {
            #expect(!error.userText.contains("書き込み"))
            #expect(!error.userText.contains("書け"))
        }
    }
}

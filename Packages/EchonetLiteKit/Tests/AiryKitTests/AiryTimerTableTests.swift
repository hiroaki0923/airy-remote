@testable import AiryKit
import EchonetLiteKit
import Testing

/// おすすめタイマーの時間帯（0xF4、0xF5）の読み方と、1項目だけを変える書き方（docs/airy-protocol.md §5）
struct AiryTimerTableTests {
    /// 実機から読んだ、手を入れていない系統の項目 1、2、3。暖房の一日中型、夜型、朝夜型
    static let heating = ["00 FC 0F 0F FF 3F", "00 00 00 00 C0 3F", "00 FC 0F 00 FF 3F"].map { Hex.bytes($0)! }
    /// 冷房の項目 1、2、3。公式アプリが冷房のときに書いた生活パターンと同じ
    static let cooling = ["00 00 00 0F FF 3F", "00 00 00 00 C0 3F", "00 00 00 00 FF 3F"].map { Hex.bytes($0)! }
    /// 2025 年のスナップショットの 0xF4。系統 A も B も手を入れていない値（{暖房, 冷房} が2回）
    static let received2025 = Array((heating + cooling + heating + cooling).joined())

    @Test func readsTheItemsAsHalfHourSlots() throws {
        // 暖房の 1 一日中型: 05:00–10:00、12:00–14:00、16:00–23:00
        #expect(try #require(AiryTimerSchedule(bytes: Self.heating[0])).onRanges == [10..<20, 24..<28, 32..<46])
        // 2 夜型: 19:00–23:00
        #expect(try #require(AiryTimerSchedule(bytes: Self.heating[1])).onRanges == [38..<46])
        // 冷房の 1 一日中型: 12:00–14:00、16:00–23:00（公式アプリの書き込みではマス 24–27、32–45）
        #expect(try #require(AiryTimerSchedule(bytes: Self.cooling[0])).onSlots == Array(24...27) + Array(32...45))
        #expect(AiryTimerSchedule.minutes(at: 38) == 19 * 60)
        #expect(AiryTimerSchedule.minutes(at: 46) == 23 * 60)
    }

    @Test func buildsTheSameBytesFromSlots() {
        #expect(AiryTimerSchedule(on: Array(10..<20) + Array(24..<28) + Array(32..<46)).bytes == Self.heating[0])
        #expect(AiryTimerSchedule(on: 32..<46).bytes == Self.cooling[2])
        #expect(AiryTimerSchedule.allKeep.bytes == [0, 0, 0, 0, 0, 0])
        #expect(AiryTimerSchedule(on: 0..<48).bytes == [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        // 範囲の外のマスは無視する
        #expect(AiryTimerSchedule(on: [-1, 48, 100]) == .allKeep)
    }

    @Test func changesOnlyTheSlotsAskedFor() throws {
        let night = try #require(AiryTimerSchedule(bytes: Self.heating[1]))
        // 19:00–23:00 を 18:00 からにする
        #expect(night.setting(36..<38, on: true).onRanges == [36..<46])
        // 22:00 で終える
        #expect(night.setting(44..<46, on: false).onRanges == [38..<44])
        #expect(night.setting([38], on: true) == night)
        #expect(!night.isOn(37) && night.isOn(38) && night.isOn(45) && !night.isOn(46))
        #expect(!night.isOn(-1) && !night.isOn(48))
    }

    @Test func refusesAnItemThatIsNotSixBytes() {
        #expect(AiryTimerSchedule(bytes: [0, 0, 0, 0, 0]) == nil)
        #expect(AiryTimerSchedule(bytes: [UInt8](repeating: 0, count: 7)) == nil)
    }

    @Test func readsEachSetAndItem() throws {
        let block = AiryTimerBlock(Self.received2025)
        #expect(block.setCount == 4)
        for set in 0..<4 {
            for item in 0..<3 {
                let expected = (set % 2 == 0 ? Self.heating : Self.cooling)[item]
                #expect(block.schedule(set: set, item: item)?.bytes == expected)
            }
        }
        #expect(block.schedule(set: 4, item: 0) == nil)
        #expect(block.schedule(set: 0, item: 3) == nil)
        #expect(block.schedule(set: -1, item: 0) == nil)
    }

    /// 公式アプリは、冷房のときに系統 A のタイマーを変えると `F4[18..23]` だけを書き換えた
    @Test func writesOnlyTheSixBytesOfOneItem() throws {
        let block = AiryTimerBlock(Self.received2025)
        let night = try #require(AiryTimerSchedule(bytes: Self.cooling[1]))
        let written = try #require(block.setting(night, set: 1, item: 0))
        #expect(written.bytes.count == 72)
        #expect(Array(written.bytes[18..<24]) == Self.cooling[1])
        #expect(Array(written.bytes[..<18]) == Array(Self.received2025[..<18]))
        #expect(Array(written.bytes[24...]) == Array(Self.received2025[24...]))
        #expect(block.setting(night, set: 4, item: 0) == nil)
        #expect(block.setting(night, set: 0, item: 3) == nil)
    }

    /// 長さが 18 の倍数でなくても、読んだ長さのまま書く（端数はそのまま残す）
    @Test func keepsTheLengthItRead() throws {
        let odd = Self.received2025 + [0xAB, 0xCD]
        let block = AiryTimerBlock(odd)
        #expect(block.setCount == 4)
        let written = try #require(block.setting(.allKeep, set: 3, item: 2))
        #expect(written.bytes.count == 74)
        #expect(Array(written.bytes.suffix(2)) == [0xAB, 0xCD])
        #expect(Array(written.bytes[66..<72]) == [0, 0, 0, 0, 0, 0])
        #expect(AiryTimerBlock([]).setCount == 0)
    }

    // MARK: - 画面が使うもの

    @Test func thePresetsAreTheValuesReadFromTheAiry() {
        #expect(AiryTimerPreset.allCases.map { $0.schedule(for: .heating).bytes } == Self.heating)
        #expect(AiryTimerPreset.allCases.map { $0.schedule(for: .cooling).bytes } == Self.cooling)
        for mode in AiryTimerMode.allCases {
            for preset in AiryTimerPreset.allCases {
                #expect(AiryTimerPreset.matching(preset.schedule(for: mode), for: mode) == preset)
            }
        }
        #expect(AiryTimerPreset.matching(.allKeep, for: .heating) == nil)
        // 暖房の朝夜型は、冷房ではどの生活パターンでもない
        #expect(AiryTimerPreset.matching(AiryTimerPreset.morningAndNight.schedule(for: .heating), for: .cooling) == nil)
    }

    @Test func theTimerModeFollowsTheOperationMode() {
        #expect(AiryTimerMode(.heating) == .heating)
        #expect(AiryTimerMode(.cooling) == .cooling)
        #expect(AiryTimerMode(.dehumidify) == .cooling)
        #expect(AiryTimerMode(.other(0x41)) == nil)
    }

    // MARK: - 系統ごとの表

    /// 0xF4 が系統 A と B、0xF5 が系統 C と D。系統ごとに暖房の組、冷房の組の順で、動くのは1つ目の項目
    ///
    /// 実機で確かめた置き場所（docs/airy-protocol.md §5）: 系統 A の冷房は `F4[18..23]`（公式アプリの書き込み）、
    /// 系統 B の暖房は `F4[36..41]`（2026-12-20 に書いた時刻で切り替わった）、冷房は `F4[54..59]`（運転状態の履歴）、
    /// 系統 C の暖房は `F5[0..5]`（公式アプリの書き込み）
    @Test(arguments: [
        (0, AiryTimerMode.heating, UInt8(0xF4), 0), (0, .cooling, 0xF4, 18),
        (1, .heating, 0xF4, 36), (1, .cooling, 0xF4, 54),
        (2, .heating, 0xF5, 0), (2, .cooling, 0xF5, 18),
        (3, .heating, 0xF5, 36), (3, .cooling, 0xF5, 54),
    ])
    func eachChannelAndModeHasItsOwnSixBytes(channel: Int, mode: AiryTimerMode, epc: UInt8, offset: Int) throws {
        let table = AiryTimerTable(f4: Self.received2025, f5: Self.received2025)
        let target = AiryTimerTarget(channel: channel, mode: mode)
        #expect(table.schedule(for: target)?.bytes == (mode == .heating ? Self.heating : Self.cooling)[0])

        let marked = AiryTimerSchedule(on: [channel, 40])
        let written = try #require(table.setting(marked, for: target))
        #expect(written.schedule(for: target) == marked)
        for other in [UInt8(0xF4), 0xF5] {
            let bytes = try #require(written.blocks[other]?.bytes)
            let changed = bytes.indices.filter { bytes[$0] != Self.received2025[$0] }
            #expect(other == epc ? changed.allSatisfy((offset..<offset + 6).contains) && !changed.isEmpty : changed.isEmpty)
        }
    }

    @Test func aChannelWhosePropertyWasNotReadHasNoSchedule() {
        let onlyF4 = AiryTimerTable(f4: Self.received2025, f5: nil)
        #expect(onlyF4.schedule(for: AiryTimerTarget(channel: 1, mode: .heating)) != nil)
        #expect(onlyF4.schedule(for: AiryTimerTarget(channel: 2, mode: .heating)) == nil)
        #expect(onlyF4.setting(.allKeep, for: AiryTimerTarget(channel: 2, mode: .heating)) == nil)
        // 系統 B の分まで届いていなければ、系統 B は読めないし書けない
        let short = AiryTimerTable(f4: Array(Self.received2025.prefix(36)), f5: nil)
        #expect(short.schedule(for: AiryTimerTarget(channel: 0, mode: .cooling)) != nil)
        #expect(short.schedule(for: AiryTimerTarget(channel: 1, mode: .heating)) == nil)
        #expect(short.setting(.allKeep, for: AiryTimerTarget(channel: 1, mode: .heating)) == nil)
        // 系統は A から D まで
        #expect(onlyF4.schedule(for: AiryTimerTarget(channel: 4, mode: .heating)) == nil)
        #expect(onlyF4.schedule(for: AiryTimerTarget(channel: -1, mode: .heating)) == nil)
    }

    @Test func theUnitReadsTheTableFromBothProperties() throws {
        var f5 = Self.received2025
        f5.replaceSubrange(0..<6, with: Self.heating[1])
        let unit = AiryUnit(identity: Fixture.identity, properties: [0xF4: Self.received2025, 0xF5: f5])
        #expect(unit.timerTable.schedule(for: AiryTimerTarget(channel: 1, mode: .heating))?.bytes == Self.heating[0])
        #expect(unit.timerTable.schedule(for: AiryTimerTarget(channel: 2, mode: .heating))?.bytes == Self.heating[1])
    }
}

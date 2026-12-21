import Testing
@testable import AiryKit

/// 時間帯をひとまとまりずつ扱う。値はプリセット（docs/airy-protocol.md §5）から
struct AiryTimerSpanTests {
    /// 暖房の一日中型: 05:00–10:00、12:00–14:00、16:00–23:00
    static let allDay = AiryTimerPreset.allDay.schedule(for: .heating)
    static let morning = AiryTimerSpan(start: 10, count: 10)
    static let noon = AiryTimerSpan(start: 24, count: 4)
    static let evening = AiryTimerSpan(start: 32, count: 14)

    @Test func aPresetIsThreeSpans() {
        #expect(Self.allDay.spans == [Self.morning, Self.noon, Self.evening])
        #expect(AiryTimerSchedule(spans: Self.allDay.spans) == Self.allDay)
        #expect(Self.evening.end == 46)
        #expect(AiryTimerSchedule.allKeep.spans.isEmpty)
    }

    @Test func aSpanAcrossMidnightIsOne() {
        // 22:00 から翌 06:00 と、12:00–14:00
        let schedule = AiryTimerSchedule(on: Array(44..<48) + Array(0..<12) + Array(24..<28))
        let night = AiryTimerSpan(start: 44, count: 16)
        #expect(schedule.spans == [Self.noon, night])
        #expect(night.end == 12)
        #expect(AiryTimerSchedule(spans: schedule.spans) == schedule)
        #expect(schedule.replacing(night, with: nil).spans == [Self.noon])
        // 24:00 ちょうどに終わるものと、一日中は、またがない
        #expect(AiryTimerSchedule(on: 44..<48).spans == [AiryTimerSpan(start: 44, count: 4)])
        #expect(AiryTimerSchedule(on: 44..<48).spans[0].end == 0)
        #expect(AiryTimerSchedule(on: 0..<48).spans == [AiryTimerSpan(start: 0, count: 48)])
    }

    @Test func anEdgeStopsOneSlotBeforeItsNeighbour() {
        let s = Self.allDay
        #expect(s.moving(.end, of: Self.morning, by: 2) == AiryTimerSpan(start: 10, count: 12))
        #expect(s.moving(.end, of: Self.morning, by: 40) == AiryTimerSpan(start: 10, count: 13))  // 11:30 まで
        #expect(s.moving(.end, of: Self.morning, by: -40) == AiryTimerSpan(start: 10, count: 1))
        #expect(s.moving(.start, of: Self.noon, by: -40) == AiryTimerSpan(start: 21, count: 7))  // 10:30 から
        #expect(s.moving(.start, of: Self.noon, by: 40) == AiryTimerSpan(start: 27, count: 1))
        // 朝の始まりは、日付をまたいで前の晩の 23:30 まで戻せる
        #expect(s.moving(.start, of: Self.morning, by: -40) == AiryTimerSpan(start: 47, count: 21))
        // 動かした後も、時間帯の数は変わらない
        for span in s.spans {
            for part in [AiryTimerSpan.Part.start, .end, .whole] {
                for slots in -48...48 {
                    #expect(s.replacing(span, with: s.moving(part, of: span, by: slots)).spans.count == 3)
                }
            }
        }
    }

    @Test func movingTheWholeKeepsItsLength() {
        #expect(Self.allDay.moving(.whole, of: Self.noon, by: 1) == AiryTimerSpan(start: 25, count: 4))
        #expect(Self.allDay.moving(.whole, of: Self.noon, by: 9) == AiryTimerSpan(start: 27, count: 4))
        #expect(Self.allDay.moving(.whole, of: Self.noon, by: -9) == AiryTimerSpan(start: 21, count: 4))
        // 1つしか無ければ、一周できる
        let alone = AiryTimerSchedule(spans: [Self.noon])
        #expect(alone.moving(.whole, of: Self.noon, by: 30) == AiryTimerSpan(start: 6, count: 4))
        #expect(alone.moving(.end, of: Self.noon, by: 99).count == 47)
    }

    @Test func aFullDayCanOnlyShrink() {
        let full = AiryTimerSchedule(on: 0..<48), span = AiryTimerSpan(start: 0, count: 48)
        #expect(full.moving(.end, of: span, by: 3) == span)
        #expect(full.moving(.end, of: span, by: -2) == AiryTimerSpan(start: 0, count: 46))
        #expect(full.spanToAdd(for: .heating) == nil)
        #expect(full.spanToAdd(around: 10) == nil)
    }

    // MARK: - 足す

    @Test func aNewSpanGoesAroundThePressedTime() {
        let s = Self.allDay
        // 02:10 のあたりを押すと、01:00–03:00
        #expect(s.spanToAdd(around: 4.3) == AiryTimerSpan(start: 2, count: 4))
        // 隣の近くを押しても、1 マス空ける。日付をまたぐ隙間でも同じ
        #expect(s.spanToAdd(around: 9.9) == AiryTimerSpan(start: 5, count: 4))
        #expect(s.spanToAdd(around: 46.1) == AiryTimerSpan(start: 47, count: 4))
        // 10:00–12:00 と 14:00–16:00 の隙間には 1 時間しか入らない
        #expect(s.spanToAdd(around: 22) == AiryTimerSpan(start: 21, count: 2))
        #expect(s.spanToAdd(around: 31.9) == AiryTimerSpan(start: 29, count: 2))
        // 通常運転のところと、1 時間の隙間には足さない
        #expect(s.spanToAdd(around: 12) == nil)
        #expect(AiryTimerSchedule(on: Array(0..<20) + Array(22..<48)).spanToAdd(around: 21) == nil)
        #expect(AiryTimerSchedule(on: Array(0..<20) + Array(23..<48)).spanToAdd(around: 20) == AiryTimerSpan(start: 21, count: 1))
        // 一日中キープなら、どこでも
        #expect(AiryTimerSchedule.allKeep.spanToAdd(around: 0.2) == AiryTimerSpan(start: 46, count: 4))
    }

    /// 場所を決めずに足すときは、一日中型の時間帯のうち空いているものを、早い順に
    @Test func aNewSpanWithoutAPlaceIsAUsualOne() {
        #expect(AiryTimerPreset.night.schedule(for: .heating).spanToAdd(for: .heating) == Self.morning)
        #expect(AiryTimerPreset.morningAndNight.schedule(for: .heating).spanToAdd(for: .heating) == Self.noon)
        #expect(AiryTimerSchedule(spans: [Self.morning, Self.noon]).spanToAdd(for: .heating) == Self.evening)
        #expect(AiryTimerSchedule.allKeep.spanToAdd(for: .heating) == Self.morning)
        #expect(AiryTimerSchedule.allKeep.spanToAdd(for: .cooling) == Self.noon)
        // 隣にくっつくものは飛ばす（10:00 から動いていれば、05:00–10:00 は入れない）
        #expect(AiryTimerSchedule(on: 20..<22).spanToAdd(for: .heating) == Self.noon)
        // どれも空いていなければ、いちばん長い隙間（23:00–05:00）の真ん中
        #expect(Self.allDay.spanToAdd(for: .heating) == AiryTimerSpan(start: 2, count: 4))
        // 2 時間の隙間には 1 時間、それより狭ければ足さない
        #expect(AiryTimerSchedule(on: Array(0..<20) + Array(24..<48)).spanToAdd(for: .heating) == AiryTimerSpan(start: 21, count: 2))
        #expect(AiryTimerSchedule(on: Array(0..<21) + Array(24..<48)).spanToAdd(for: .heating) == nil)
    }

    /// どう足しても、ほかの時間帯とくっつかない
    @Test func aNewSpanNeverTouchesItsNeighbours() {
        for mode in AiryTimerMode.allCases {
            for preset in AiryTimerPreset.allCases {
                var schedule = preset.schedule(for: mode)
                while let added = schedule.spanToAdd(for: mode) {
                    let before = schedule.spans.count
                    schedule = schedule.setting(added.slots, on: true)
                    #expect(schedule.spans.count == before + 1)
                }
                schedule = preset.schedule(for: mode)
                for slot in stride(from: 0.25, to: 48, by: 0.5) {
                    guard let added = schedule.spanToAdd(around: slot) else { continue }
                    #expect(schedule.setting(added.slots, on: true).spans.count == schedule.spans.count + 1)
                    #expect(added.slots.contains(Int(slot)) || added.count < 4 || schedule.isOn(AiryTimerSpan.wrap(Int(slot) - 1)) || schedule.isOn(AiryTimerSpan.wrap(Int(slot) + 1)))
                }
            }
        }
    }
}

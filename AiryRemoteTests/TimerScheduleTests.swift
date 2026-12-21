import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// おすすめタイマーの時間帯の画面が使うもの。偽のエアリー（プロセス内）を相手にする
@MainActor
struct TimerScheduleTests {
    // MARK: - 送る

    @Test func savingInTheDemoWritesOnlyTheChangedSchedule() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let before = try #require(model.unit?.timerTable)
        let b = AiryTimerTarget(channel: 1, mode: .cooling)
        #expect(before.schedule(for: b)?.name(for: .cooling) == "一日中型")

        let cooling = AiryTimerSchedule(on: 14..<42)
        let task = model.setTimerSchedules([b: cooling])
        #expect(model.inFlight.contains(.timerSchedule))
        await task.value
        #expect(model.failures.isEmpty)
        #expect(model.unit?.timerTable == before.setting(cooling, for: b))
        // ほかの系統と、同じ系統の暖房は変わらない
        for channel in 0..<3 {
            let heating = AiryTimerTarget(channel: channel, mode: .heating)
            #expect(model.unit?.timerTable.schedule(for: heating) == before.schedule(for: heating))
        }
        // 公式アプリと同じく、0xF4 と 0xF5 を同じ SetC で送る
        let setCs = await bench.demoTransport?.sent.filter { $0.frame.esv == .setC }
        #expect(setCs?.map { $0.frame.properties.map(\.epc) } == [[0xF4, 0xF5]])
    }

    /// 本物のエアリーにも送る。系統 C の時間帯は 0xF5 に入っている（docs/airy-protocol.md §5）
    @Test func savingToARealAiryPatchesTheChannelsOwnBytes() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(try FakeAiry())
        bench.transport = transport
        let model = bench.model()
        model.address = AppModelTests.airyAddress
        await model.probe()
        guard case .found(let found) = model.probeOutcome else {
            Issue.record("見つからなかった")
            return
        }
        await model.use(found[0])
        let c = AiryTimerTarget(channel: 2, mode: .heating)
        let before = try #require(model.unit?.timerTable)
        #expect(before.schedule(for: c) == AiryTimerPreset.allDay.schedule(for: .heating))

        let night = AiryTimerPreset.night.schedule(for: .heating)
        await model.setTimerSchedules([c: night]).value
        #expect(model.failures.isEmpty)
        let setCs = await transport.sent.filter { $0.frame.esv == .setC }
        #expect(setCs.count == 1)
        let sent = try #require(setCs.first?.frame.properties)
        #expect(sent.map(\.epc) == [0xF4, 0xF5])
        #expect(sent[0].edt == before.blocks[0xF4]?.bytes)
        #expect(Array(sent[1].edt.prefix(6)) == night.bytes)
        #expect(Array(sent[1].edt.dropFirst(6)) == Array(try #require(before.blocks[0xF5]).bytes.dropFirst(6)))
        #expect(model.unit?.timerTable.schedule(for: c) == night)
    }

    /// 何も変えていなければ送らない
    @Test func nothingIsSentWithoutAChange() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        await model.setTimerSchedules([:]).value
        #expect(await bench.demoTransport?.sent.allSatisfy { $0.frame.esv == .get } == true)
    }

    // MARK: - いつ使われるか

    @Test func theNoteSaysWhenTheScheduleIsUsed() {
        let on = (name: "系統 B", timer: AiryToggle.on), off = (name: "系統 A", timer: AiryToggle.off)
        #expect(TimerScheduleScreen.usageText(channel: on, mode: .heating, running: .heating) == "系統 B は、暖房のとき、この時間帯で動きます。")
        #expect(TimerScheduleScreen.usageText(channel: on, mode: .cooling, running: .heating)
            == "いまの運転は暖房です。系統 B は、冷房・除湿にしたときに、この時間帯で動きます。")
        // 自動や送風など、どちらの時間帯とも言えない運転のとき
        #expect(TimerScheduleScreen.usageText(channel: on, mode: .cooling, running: nil) == "系統 B は、冷房・除湿のとき、この時間帯で動きます。")
        #expect(TimerScheduleScreen.usageText(channel: off, mode: .heating, running: .heating)?.hasPrefix("系統 A はおすすめタイマーが OFF なので") == true)
        #expect(TimerScheduleScreen.usageText(channel: nil, mode: .heating, running: .heating) == nil)
    }

    // MARK: - 時計

    /// 暖房の一日中型: 05:00–10:00、12:00–14:00、16:00–23:00
    static let allDay = AiryTimerPreset.allDay.schedule(for: .heating)
    static let morning = AiryTimerSpan(start: 10, count: 10)
    static let layout = ScheduleClockLayout(side: 300)

    @Test func theClockStartsAtTheTopAndTurnsClockwise() {
        let layout = Self.layout, middle = CGFloat(150)
        func isNear(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.001 }
        #expect(isNear(layout.point(at: 0), CGPoint(x: middle, y: middle - layout.radius)))
        #expect(isNear(layout.point(at: 12), CGPoint(x: middle + layout.radius, y: middle)))
        #expect(isNear(layout.point(at: 24), CGPoint(x: middle, y: middle + layout.radius)))
        for slot in stride(from: 0.25, to: 48, by: 0.5) {
            #expect(abs(layout.slot(at: layout.point(at: slot)) - slot) < 0.001)
        }
    }

    @Test func theClockPicksUpTheHandlesThenTheBands() {
        let layout = Self.layout, noon = AiryTimerSpan(start: 24, count: 4)
        func target(_ slot: Double, radius: CGFloat? = nil, selection: AiryTimerSpan? = Self.morning) -> ScheduleClockLayout.Target? {
            layout.target(at: layout.point(at: slot, radius: radius), in: Self.allDay, selection: selection)
        }
        #expect(target(10) == .drag(.start))
        #expect(target(20) == .drag(.end))
        #expect(target(9) == .drag(.start))  // 帯の外でも、つまみの上なら拾う
        #expect(target(15) == .drag(.whole))
        #expect(target(26) == .select(noon))
        #expect(target(15, selection: nil) == .select(Self.morning))
        // キープのところは、押した時刻を中心に足す。足す余地の無い隙間では拾わない
        #expect(target(2) == .add(AiryTimerSpan(start: 0, count: 4)))
        #expect(target(30, selection: noon) == .add(AiryTimerSpan(start: 29, count: 2)))
        let narrow = AiryTimerSchedule(on: Array(0..<20) + Array(22..<48))
        #expect(layout.target(at: layout.point(at: 21), in: narrow, selection: nil) == nil)
        // 輪の内側と外は、スクロールに任せる
        #expect(target(15, radius: 60) == nil)
        #expect(target(15, radius: 200) == nil)
    }

    @Test func aDragFollowsHowFarTheFingerTurned() {
        // つまみの少し横に触れても、触れただけでは動かない
        var drag = ScheduleClockDrag(.end, of: Self.morning, in: Self.allDay, from: 20.4)
        #expect(drag.move(to: 20.4) == Self.morning)
        #expect(drag.move(to: 22.4) == AiryTimerSpan(start: 10, count: 12))
        // 隣の手前で止まり、行き過ぎた分を戻すと、指についてくる
        #expect(drag.move(to: 35) == AiryTimerSpan(start: 10, count: 13))
        #expect(drag.move(to: 21.4) == AiryTimerSpan(start: 10, count: 11))
    }

    @Test func aDragCrossesMidnight() {
        let night = AiryTimerSpan(start: 38, count: 8), schedule = AiryTimerSchedule(spans: [night])
        var drag = ScheduleClockDrag(.end, of: night, in: schedule, from: 46)
        #expect(drag.move(to: 47.5) == AiryTimerSpan(start: 38, count: 10))
        let late = drag.move(to: 2)
        #expect(late == AiryTimerSpan(start: 38, count: 12))
        #expect(late.text == "19:00–翌01:00")
        #expect(drag.move(to: 46) == night)
    }

    // MARK: - リスト

    /// 選べる時刻は、隣の時間帯と 1 マス空くところまで。選んだときの時間帯も、選べる範囲に収まる
    @Test func theListOffersTimesUpToTheNeighbours() {
        let starts = Self.morning.steps(of: .start, in: Self.allDay)
        #expect(starts.first?.span.startText == "23:30")
        #expect(starts.last?.span.startText == "09:30")
        #expect(starts.allSatisfy { $0.span.end == Self.morning.end && $0.slot == $0.span.start })
        let ends = Self.morning.steps(of: .end, in: Self.allDay)
        #expect(ends.first?.span.endText == "05:30")
        #expect(ends.last?.span.endText == "11:30")
        #expect(ends.allSatisfy { $0.span.start == Self.morning.start && $0.slot == $0.span.end })
        // 1つしか無くても、同じ時刻は2度出ない
        let alone = AiryTimerSchedule(spans: [Self.morning])
        for part in [AiryTimerSpan.Part.start, .end] {
            let slots = Self.morning.steps(of: part, in: alone).map(\.slot)
            #expect(slots.count == 47)
            #expect(Set(slots).count == 47)
        }
    }

    // MARK: - 言葉

    @Test func aScheduleIsSaidAsItsSpans() {
        #expect(Self.allDay.summary == "05:00–10:00、12:00–14:00、16:00–23:00")
        #expect(Self.allDay.totalText == "14時間")
        #expect(AiryTimerSchedule.allKeep.summary == "一日中キープ")
        #expect(AiryTimerSchedule.allKeep.totalText == "なし")
        #expect(AiryTimerSchedule(on: 0..<48).summary == "一日中通常運転")
        // 24:00 ちょうどに終わるものと、日付をまたぐもの
        #expect(AiryTimerSchedule(on: 47..<48).summary == "23:30–24:00")
        #expect(AiryTimerSchedule(on: Array(44..<48) + Array(0..<12)).summary == "22:00–翌06:00")
        #expect(AiryTimerSchedule.durationText(1) == "30分")
        #expect(AiryTimerSchedule.durationText(3) == "1時間30分")
        #expect(AiryTimerSchedule.allKeep.name(for: .heating) == "オリジナル")
        #expect(AiryTimerPreset.night.schedule(for: .cooling).name(for: .cooling) == "夜型")
    }
}

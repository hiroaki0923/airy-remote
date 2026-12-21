import EchonetLiteKit
import FakeAiryCore
import Testing

/// 偽のエアリーが、実機と同じように自分で系統の運転状態を変えること（docs/airy-protocol.md §3、§5、§6、§7。2026-12-21 の実機の記録）
struct FakeAiryBehaviourTests {
    static let phone = IPv4Endpoint(host: IPv4Host("192.0.2.10")!, port: 3610)

    /// 2026-12-21 の朝の実機と同じ状態: 暖房、系統 A は off でおすすめタイマー OFF、系統 B と C は on でおすすめタイマー ON
    static let morning = Hex.bytes("30194130000030 31174130000031 31174130000031 00000000000000")!
    static let nightOwl = Hex.bytes("00000000C03F")!  // 夜型（19:00–23:00）

    /// 暖房の 07:45。時間帯は手を入れていない値（暖房の項目 1 は 05:00–10:00 が通常運転、冷房の項目 1 は 12:00 から）
    /// `base` はベースの系統。nil なら値のまま（系統 C）、`.some(nil)` なら無し
    static func heating(options: FakeAiryOptions = .init(), base: Int?? = nil) throws -> FakeAiry {
        let snapshot = Snapshot.sanitized
            .replacing(0xB0, with: [0x43]).replacing(0xF1, with: morning).replacing(0x97, with: [7, 45])
        return try FakeAiry(snapshot: base.map { snapshot.settingBase($0) } ?? snapshot, options: options)
    }

    /// SetC を1回送り、返ってきたもののうち 0xF1 の INF の値（無ければ nil）
    static func write(_ fake: inout FakeAiry, _ epc: UInt8, _ edt: [UInt8]) -> [UInt8]? {
        let setC = Frame(tid: 1, seoj: .controller, deoj: .homeAirConditioner(), esv: .setC, properties: [Property(epc: epc, edt: edt)])
        let out = fake.handle(setC, from: phone, arrival: .unicast)
        #expect(out.first?.frame.esv == .setRes)
        let announced = out.dropFirst().map(\.frame)
        #expect(announced.allSatisfy { $0.esv == .inf && $0.properties.map(\.epc) == [0xF1] })
        return announced.last?.properties.first?.edt
    }

    static func states(_ fake: FakeAiry) -> [UInt8] {
        let f1 = fake.objects[FakeAiry.deviceEOJ]?.values[0xF1] ?? []
        return [0, 7, 14].map { f1[$0] }
    }

    @Test func powerOffStopsEverySystemWithoutAnAnnouncement() throws {
        var fake = try Self.heating()
        #expect(Self.write(&fake, 0x80, [0x31]) == nil)
        #expect(Self.states(fake) == [0x30, 0x30, 0x30])
    }

    @Test func powerOnStartsEverySystemAndAnnouncesIt() throws {
        var fake = try Self.heating()
        _ = Self.write(&fake, 0x80, [0x31])
        let announced = Self.write(&fake, 0x80, [0x30])
        #expect(Self.states(fake) == [0x31, 0x31, 0x31])  // 止めてあった系統 A も動き出す
        #expect(announced == fake.objects[FakeAiry.deviceEOJ]?.values[0xF1])
        // 設定温度、風量、おすすめタイマーと、4つ目のグループは変わらない
        #expect(announced == Hex.bytes("31194130000030 31174130000031 31174130000031 00000000000000")!)
    }

    @Test func coolingStopsTheBaseSystem() throws {
        var fake = try Self.heating()
        _ = Self.write(&fake, 0xB0, [0x42])
        // 系統 C（ベース）は off。系統 B は、冷房の項目 1 では 07:45 がキープ
        #expect(Self.states(fake) == [0x30, 0x32, 0x30])
        // 除湿は冷房の項目で動く。ベースは動き出して、すぐキープになる
        _ = Self.write(&fake, 0xB0, [0x44])
        #expect(Self.states(fake) == [0x30, 0x32, 0x32])
        let announced = Self.write(&fake, 0xB0, [0x43])
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
        #expect(announced == Self.morning)
    }

    @Test func aHouseWithoutABaseSystemKeepsRunningInCooling() throws {
        var fake = try Self.heating(base: .some(nil))
        _ = Self.write(&fake, 0xB0, [0x42])
        #expect(Self.states(fake) == [0x30, 0x32, 0x32])
    }

    @Test func theBaseSystemIsTheOneMarkedInF2() throws {
        // 0xF2 の 2〜5 文字目が系統 A〜D の種類で、`1` がベース（公式アプリの見分け方。docs/airy-protocol.md §5）
        #expect(Snapshot.sanitized.deviceObject["F2"]?.prefix(10) == "3033333130")
        #expect(Snapshot.sanitized.settingBase(0).deviceObject["F2"]?.prefix(10) == "3031333330")
        #expect(Snapshot.sanitized.settingBase(nil).deviceObject["F2"]?.prefix(10) == "3033333330")

        // 系統 B をベースにすると、冷房で止まるのは系統 B
        var fake = try Self.heating(base: 1)
        _ = Self.write(&fake, 0xB0, [0x42])
        #expect(Self.states(fake)[1] == 0x30)
        #expect(Self.states(fake)[2] != 0x30)
    }

    @Test func awayKeepsTheRunningSystems() throws {
        var fake = try Self.heating()
        #expect(Self.write(&fake, 0xF0, [0x30, 0x31, 0x30, 0x30]) != nil)
        #expect(Self.states(fake) == [0x30, 0x32, 0x32])  // off の系統 A は off のまま
        #expect(Self.write(&fake, 0xF0, [0x30, 0x30, 0x30, 0x30]) == Self.morning)
    }

    @Test func aScheduleWrittenOverTheCurrentSlotAppliesAtOnce() throws {
        var fake = try Self.heating()
        let before = try #require(fake.objects[FakeAiry.deviceEOJ]?.values[0xF5])
        // 系統 C の暖房の項目 1（F5[0..5]）を夜型にする。07:45 はキープ
        let announced = Self.write(&fake, 0xF5, Self.nightOwl + before.dropFirst(6))
        #expect(Self.states(fake) == [0x30, 0x31, 0x32])
        #expect(announced != nil)
        _ = Self.write(&fake, 0xF5, before)
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
    }

    @Test func eachSystemFollowsItsOwnSchedule() throws {
        var fake = try Self.heating()
        let f4 = try #require(fake.objects[FakeAiry.deviceEOJ]?.values[0xF4])
        // 系統 A の暖房（F4[0..5]）を夜型にしても、おすすめタイマーが OFF の系統 A は変わらず、B と C も変わらない
        #expect(Self.write(&fake, 0xF4, Self.nightOwl + f4.dropFirst(6)) == nil)
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
        // 系統 B の暖房（F4[36..41]）を夜型にすると、B だけがキープになる
        _ = Self.write(&fake, 0xF4, Array(f4.prefix(36)) + Self.nightOwl + f4.dropFirst(42))
        #expect(Self.states(fake) == [0x30, 0x32, 0x31])
    }

    @Test func theSystemsSwitchWhenTheClockPassesABoundary() throws {
        var fake = try Self.heating()
        #expect(fake.tick(hour: 9, minute: 59).map(\.frame.properties.first?.epc) == [0x97])
        // 10:00 で、暖房の一日中型の朝の時間帯が終わる
        let out = fake.tick(hour: 10, minute: 0)
        #expect(out.map(\.frame.properties.first?.epc) == [0x97, 0xF1])
        #expect(Self.states(fake) == [0x30, 0x32, 0x32])
        #expect(fake.tick(hour: 12, minute: 0).count == 2)
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
    }

    @Test func theClockCanComeFromOutside() throws {
        var fake = try Self.heating()
        fake.timeOfDay = { (hour: 11, minute: 0) }  // 入れた時点では何も変えない
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
        // 次に何かを受け取ったときに境目をまたいでいれば、応答の前に合わせる
        fake.timeOfDay = { (hour: 23, minute: 5) }
        fake.timeOfDay = { (hour: 12, minute: 30) }
        let get = Frame(tid: 2, seoj: .controller, deoj: .homeAirConditioner(), esv: .get, properties: [Property(epc: 0xF1)])
        #expect(fake.handle(get, from: Self.phone, arrival: .unicast).map(\.frame.esv) == [.getRes])
        fake.timeOfDay = nil
        _ = fake.tick(hour: 14, minute: 0)
        #expect(Self.states(fake) == [0x30, 0x32, 0x32])
    }

    @Test func canBeSettledToTheCurrentTimeFromTheStart() throws {
        var fake = try Self.heating()
        fake.timeOfDay = { (hour: 23, minute: 30) }
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
        fake.settle()
        #expect(Self.states(fake) == [0x30, 0x32, 0x32])
    }

    @Test func turningASystemOnDuringItsKeepHoursLeavesItInKeep() throws {
        var fake = try Self.heating()
        _ = fake.tick(hour: 10, minute: 30)
        // 系統 A を on にし、おすすめタイマーも ON にする。10:30 は暖房の一日中型ではキープ
        var f1 = try #require(fake.objects[FakeAiry.deviceEOJ]?.values[0xF1])
        f1[0] = 0x31
        f1[6] = 0x31
        let announced = Self.write(&fake, 0xF1, f1)
        #expect(Self.states(fake) == [0x32, 0x32, 0x32])
        #expect(announced?.first == 0x32)
    }

    @Test func aSetpointWriteDoesNotTouchTheStates() throws {
        var fake = try Self.heating()
        // 人感センサーで系統 B が keep になっている
        var f1 = Self.morning
        f1[7] = 0x32
        _ = fake.change(0xF1, to: f1)
        f1[1] = 0x1A  // 系統 A の設定温度
        #expect(Self.write(&fake, 0xF1, f1) == nil)
        #expect(Self.states(fake) == [0x30, 0x32, 0x31])
    }

    @Test func canBeToldNotToReact() throws {
        var fake = try Self.heating(options: FakeAiryOptions(reacts: false))
        #expect(Self.write(&fake, 0x80, [0x31]) == nil)
        #expect(Self.write(&fake, 0xB0, [0x42]) == nil)
        #expect(fake.tick(hour: 23, minute: 30).count == 1)
        #expect(Self.states(fake) == [0x30, 0x31, 0x31])
    }
}

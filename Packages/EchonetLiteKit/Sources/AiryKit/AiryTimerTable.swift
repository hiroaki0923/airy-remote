/// おすすめタイマーの時間帯の項目1つ分。24 時間を 30 分ずつに区切った 48 マス（docs/airy-protocol.md §5）
///
/// 6 バイトのビットマップで、`bytes[n / 8]` のビット `n % 8`（LSB から）がマス n。マス n は n × 30 分からの 30 分。
/// ビット 1 が通常運転、0 がキープ（どちらも実機で確かめた）
public struct AiryTimerSchedule: Sendable, Hashable {
    public static let slotCount = 48
    public static let byteCount = 6
    /// 1マスの長さ（分）
    public static let slotMinutes = 30

    /// 6 バイトのビットマップ
    public let bytes: [UInt8]

    /// 6 バイトでなければ nil
    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// 通常運転にするマスから作る。0..<48 の外のマスは無視する
    public init(on slots: some Sequence<Int>) {
        var bytes = [UInt8](repeating: 0, count: Self.byteCount)
        for slot in slots where Self.slots.contains(slot) {
            bytes[slot / 8] |= 1 << UInt8(slot % 8)
        }
        self.bytes = bytes
    }

    /// 一日中キープ
    public static let allKeep = AiryTimerSchedule(on: [])

    static let slots = 0..<slotCount

    /// マス `slot` が通常運転か。0..<48 の外は false
    public func isOn(_ slot: Int) -> Bool {
        guard Self.slots.contains(slot) else { return false }
        return bytes[slot / 8] >> UInt8(slot % 8) & 1 == 1
    }

    /// 通常運転のマス（小さい順）
    public var onSlots: [Int] { Self.slots.filter(isOn) }

    /// 通常運転が続く範囲（マスの番号。小さい順で、隣り合う範囲はまとめる）
    public var onRanges: [Range<Int>] {
        var ranges: [Range<Int>] = []
        for slot in onSlots {
            if let last = ranges.last, last.upperBound == slot {
                ranges[ranges.count - 1] = last.lowerBound..<slot + 1
            } else {
                ranges.append(slot..<slot + 1)
            }
        }
        return ranges
    }

    /// `slots` のマスを通常運転（`on`）かキープにした時間帯。ほかのマスはそのまま
    public func setting(_ slots: some Sequence<Int>, on: Bool) -> AiryTimerSchedule {
        var bytes = bytes
        for slot in slots where Self.slots.contains(slot) {
            let bit: UInt8 = 1 << UInt8(slot % 8)
            if on { bytes[slot / 8] |= bit } else { bytes[slot / 8] &= ~bit }
        }
        return AiryTimerSchedule(bytes: bytes)!
    }

    /// マスが始まる時刻（0:00 からの分）。マス 48 は 24:00
    public static func minutes(at slot: Int) -> Int { slot * slotMinutes }
}

/// 0xF4 か 0xF5 の生バイト。系統2つ分の時間帯（docs/airy-protocol.md §5）
///
/// 6 バイトの項目（`AiryTimerSchedule`）が3つで1組になり、系統ごとに暖房の組、冷房の組の順に並ぶ（実機は 72 バイト = 4 組 = 2 系統）。
/// 0xF4 が系統 A と B、0xF5 が系統 C と D。
/// 読んだバイトをそのまま持つ。書くときは、対象の項目の 6 バイトだけを変えた、同じ長さのバイト列を作る（0xF1 と同じ考え方）
public struct AiryTimerBlock: Sendable, Hashable {
    /// 1組の項目の数。おすすめタイマーが ON の系統は、1つ目の項目で動く。2つ目と3つ目の使い道は分かっていない
    public static let itemsPerSet = 3
    static let setLength = itemsPerSet * AiryTimerSchedule.byteCount

    /// 読んだとおりのバイト列
    public let bytes: [UInt8]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// 18 バイトそろっている組の数。端数のバイトはどの組にも入らず、書くときもそのまま残る
    public var setCount: Int { bytes.count / Self.setLength }

    /// 組 `set` の `item` 番目の項目（0、1、2）の時間帯
    public func schedule(set: Int, item: Int) -> AiryTimerSchedule? {
        offset(set: set, item: item).flatMap { start in
            AiryTimerSchedule(bytes: Array(bytes[start..<start + AiryTimerSchedule.byteCount]))
        }
    }

    /// 組 `set` の `item` 番目の項目の 6 バイトだけを `schedule` にしたもの。その項目が無ければ nil
    public func setting(_ schedule: AiryTimerSchedule, set: Int, item: Int) -> AiryTimerBlock? {
        guard let start = offset(set: set, item: item) else { return nil }
        var bytes = bytes
        bytes.replaceSubrange(start..<start + AiryTimerSchedule.byteCount, with: schedule.bytes)
        return AiryTimerBlock(bytes)
    }

    private func offset(set: Int, item: Int) -> Int? {
        guard set >= 0, set < setCount, item >= 0, item < Self.itemsPerSet else { return nil }
        return set * Self.setLength + item * AiryTimerSchedule.byteCount
    }
}

/// おすすめタイマーの時間帯を分ける運転モード。系統ごとに、暖房の組、冷房の組の順に並ぶ（docs/airy-protocol.md §5）
public enum AiryTimerMode: Sendable, Hashable, CaseIterable {
    case heating
    /// 冷房と除湿（説明書では、時間帯は「暖房」と「冷房・除湿」の2つ）
    case cooling

    /// 運転モードに当たる時間帯。自動や送風など、どちらとも言えないモードなら nil
    public init?(_ mode: AiryMode) {
        switch mode {
        case .heating: self = .heating
        case .cooling, .dehumidify: self = .cooling
        case .other: return nil
        }
    }
}

/// 時間帯1つの宛先: どの系統の、どの運転モードのものか
public struct AiryTimerTarget: Sendable, Hashable {
    /// 系統（0xF1 のグループ。0、1、2、3 が A、B、C、D）
    public var channel: Int
    public var mode: AiryTimerMode

    public init(channel: Int, mode: AiryTimerMode) {
        self.channel = channel
        self.mode = mode
    }

    /// 入っている EPC と、その中の組
    ///
    /// 0xF4 が系統 A と B、0xF5 が系統 C と D。系統 B の暖房と冷房は実機の切り替わりで、系統 A の冷房と系統 C の暖房は公式アプリの書き込みで確かめた。
    /// ほかは並びからの推定（docs/airy-protocol.md §5）
    var place: (epc: UInt8, set: Int)? {
        guard (0..<AiryTimerTable.channelCount).contains(channel) else { return nil }
        let epc = channel < AiryTimerTable.channelsPerBlock ? AiryEPC.timerSchedulesAB : AiryEPC.timerSchedulesCD
        return (epc, channel % AiryTimerTable.channelsPerBlock * 2 + (mode == .heating ? 0 : 1))
    }
}

/// おすすめタイマーの時間帯の表。0xF4（系統 A、B）と 0xF5（系統 C、D）を合わせたもの
///
/// 系統ごと、運転モードごとに別の時間帯を持つ。おすすめタイマーが ON（0xF1 のバイトが `0x31`）の系統は、いまの運転モードの1つ目の項目で動く。
/// 公式アプリの生活パターンも、選んだ系統の1つ目の項目に書く。ここで読み書きするのも1つ目の項目だけ
public struct AiryTimerTable: Sendable, Hashable {
    static let channelsPerBlock = 2
    static let channelCount = 4

    /// EPC ごとの生バイト。読めていない EPC は入っていない
    public private(set) var blocks: [UInt8: AiryTimerBlock]

    public init(f4: [UInt8]?, f5: [UInt8]?) {
        blocks = [:]
        blocks[AiryEPC.timerSchedulesAB] = f4.map(AiryTimerBlock.init)
        blocks[AiryEPC.timerSchedulesCD] = f5.map(AiryTimerBlock.init)
    }

    /// `target` の時間帯。その EPC が読めていないか、項目が無ければ nil
    public func schedule(for target: AiryTimerTarget) -> AiryTimerSchedule? {
        guard let place = target.place else { return nil }
        return blocks[place.epc]?.schedule(set: place.set, item: 0)
    }

    /// `target` の 6 バイトだけを `schedule` にしたもの。その項目が無ければ nil
    public func setting(_ schedule: AiryTimerSchedule, for target: AiryTimerTarget) -> AiryTimerTable? {
        guard let place = target.place, let changed = blocks[place.epc]?.setting(schedule, set: place.set, item: 0) else { return nil }
        var table = self
        table.blocks[place.epc] = changed
        return table
    }
}

/// 生活パターン（公式アプリのタイマー設定にある 1 一日中型、2 夜型、3 朝夜型）
///
/// 冷房の値は公式アプリ（Windows 版）が書いたもの、暖房の 1 と 2 は公式アプリ（iOS 版）が実機に書いたもの。
/// 暖房の 3 は、実機の3つ目の項目に入っていた値（docs/airy-protocol.md §5）
public enum AiryTimerPreset: Sendable, Hashable, CaseIterable {
    /// 1 一日中型
    case allDay
    /// 2 夜型
    case night
    /// 3 朝夜型
    case morningAndNight

    public func schedule(for mode: AiryTimerMode) -> AiryTimerSchedule {
        let bytes: [UInt8] = switch (mode, self) {
        case (.heating, .allDay): [0x00, 0xFC, 0x0F, 0x0F, 0xFF, 0x3F]
        case (.heating, .night): [0x00, 0x00, 0x00, 0x00, 0xC0, 0x3F]
        case (.heating, .morningAndNight): [0x00, 0xFC, 0x0F, 0x00, 0xFF, 0x3F]
        case (.cooling, .allDay): [0x00, 0x00, 0x00, 0x0F, 0xFF, 0x3F]
        case (.cooling, .night): [0x00, 0x00, 0x00, 0x00, 0xC0, 0x3F]
        case (.cooling, .morningAndNight): [0x00, 0x00, 0x00, 0x00, 0xFF, 0x3F]
        }
        return AiryTimerSchedule(bytes: bytes)!
    }

    /// `schedule` がどれかの生活パターンと同じなら、それ
    public static func matching(_ schedule: AiryTimerSchedule, for mode: AiryTimerMode) -> AiryTimerPreset? {
        allCases.first { $0.schedule(for: mode) == schedule }
    }
}

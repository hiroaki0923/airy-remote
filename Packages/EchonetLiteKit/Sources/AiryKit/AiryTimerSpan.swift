/// 通常運転が続く、ひとまとまりの時間。毎日くり返すので、日付をまたぐもの（22:00 から翌 06:00 など）も1つとして扱う
public struct AiryTimerSpan: Sendable, Hashable {
    /// 始まりのマス（0..<48）
    public let start: Int
    /// マスの数（1...48）。48 は一日中
    public let count: Int

    /// `start` は一周して 0..<48 に、`count` は 1...48 に収める
    public init(start: Int, count: Int) {
        self.start = Self.wrap(start)
        self.count = min(max(count, 1), AiryTimerSchedule.slotCount)
    }

    /// 終わりの時刻のマス（0..<48）。ちょうど 24:00 に終わるものは 0
    public var end: Int { Self.wrap(start + count) }

    /// 含むマス（0..<48）
    public var slots: [Int] { (0..<count).map { Self.wrap(start + $0) } }

    /// 一周して 0..<48 に収めたマスの番号
    public static func wrap(_ slot: Int) -> Int {
        let rest = slot % AiryTimerSchedule.slotCount
        return rest < 0 ? rest + AiryTimerSchedule.slotCount : rest
    }

    /// 動かすところ
    public enum Part: Sendable, Hashable {
        case start
        case end
        /// 長さを変えずに、全体を
        case whole
    }
}

extension AiryTimerSchedule {
    public init(spans: [AiryTimerSpan]) {
        self.init(on: spans.flatMap(\.slots))
    }

    /// 通常運転の時間帯（始まりの早い順）。日付をまたぐものは1つにまとめるので、いちばん後ろに来る
    public var spans: [AiryTimerSpan] {
        var ranges = onRanges
        var spans: [AiryTimerSpan] = []
        if ranges.count > 1, let first = ranges.first, let last = ranges.last,
           first.lowerBound == 0, last.upperBound == Self.slotCount {
            ranges.removeFirst()
            ranges.removeLast()
            spans = [AiryTimerSpan(start: last.lowerBound, count: last.count + first.count)]
        }
        return ranges.map { AiryTimerSpan(start: $0.lowerBound, count: $0.count) } + spans
    }

    /// `span` を `new` に置き換えた時間帯。nil なら消す
    public func replacing(_ span: AiryTimerSpan, with new: AiryTimerSpan?) -> AiryTimerSchedule {
        setting(span.slots, on: false).setting(new?.slots ?? [], on: true)
    }

    /// `span` の `part` を `slots` マスだけ後ろ（負なら前）に動かしたもの。動かせるところまでで止める
    ///
    /// 隣の時間帯とは 1 マス空ける（くっつくと1つになり、どれを動かしていたのか分からなくなる）。1つしか無ければ、自分の反対の端と 1 マス空ける。
    /// 長さは 1 マスより短くしない
    public func moving(_ part: AiryTimerSpan.Part, of span: AiryTimerSpan, by slots: Int) -> AiryTimerSpan {
        let earlier = room(from: span.start - 1, step: -1, for: span)
        let later = room(from: span.start + span.count, step: 1, for: span)
        switch part {
        case .start:
            let moved = min(max(slots, -earlier), span.count - 1)
            return AiryTimerSpan(start: span.start + moved, count: span.count - moved)
        case .end:
            return AiryTimerSpan(start: span.start, count: span.count + min(max(slots, 1 - span.count), later))
        case .whole:
            // 1つしか無ければ、ぐるりと一周できる
            let moved = spans.count == 1 ? slots : min(max(slots, -earlier), later)
            return AiryTimerSpan(start: span.start + moved, count: span.count)
        }
    }

    /// `span` の外側に、隣の時間帯と 1 マス空けて広げられるマスの数
    private func room(from first: Int, step: Int, for span: AiryTimerSpan) -> Int {
        let outside = Self.slotCount - span.count
        let free = (0..<outside).prefix { !isOn(AiryTimerSpan.wrap(first + $0 * step)) }.count
        return max(free - 1, 0)
    }

    /// キープのところ（日付をまたぐものも1つ）
    private var gaps: [AiryTimerSpan] { AiryTimerSchedule(on: Self.slots.filter { !isOn($0) }).spans }

    /// `slot`（0..<48 の小数）を中心に足せる時間帯。2 時間で、両隣と 1 マス空けて入らなければ、入る長さに縮める
    ///
    /// `slot` が通常運転か、隙間が 1 時間以下（1 マスも入らない）なら nil
    public func spanToAdd(around slot: Double) -> AiryTimerSpan? {
        let pressed = AiryTimerSpan.wrap(Int(slot.rounded(.down)))
        guard let gap = gaps.first(where: { $0.slots.contains(pressed) }) else { return nil }
        // 一日中キープなら、隣が無い
        guard gap.count < Self.slotCount else { return AiryTimerSpan(start: Int((slot - 2).rounded()), count: 4) }
        let count = min(gap.count - 2, 4)
        guard count >= 1 else { return nil }
        let offset = Double(AiryTimerSpan.wrap(pressed - gap.start)) + slot - slot.rounded(.down)
        let lead = min(max(Int((offset - Double(count) / 2).rounded()), 1), gap.count - 1 - count)
        return AiryTimerSpan(start: gap.start + lead, count: count)
    }

    /// 場所を決めずに足すときの時間帯。一日中型（生活パターン）の時間帯のうち、まだ空いているものを早い順に。どれも空いていなければ、いちばん長い隙間に入れる
    ///
    /// 隙間の長さだけで決めると、たいてい夜中になる。一日中型なら、朝、昼、夜の、ふつう動かしたい時間に入る
    public func spanToAdd(for mode: AiryTimerMode) -> AiryTimerSpan? {
        let usual = AiryTimerPreset.allDay.schedule(for: mode).spans.first { span in
            // 両隣と 1 マス空くものだけ
            !(-1...span.count).contains { isOn(AiryTimerSpan.wrap(span.start + $0)) }
        }
        return usual ?? spanInWidestGap
    }

    /// いちばん長く空いているところの真ん中に置く時間帯（広ければ 2 時間、狭ければ 1 時間）。2 時間より狭い隙間しか無ければ nil
    var spanInWidestGap: AiryTimerSpan? {
        // 同じ長さなら早いほう
        guard let gap = gaps.max(by: { $0.count < $1.count }), gap.count >= 4 else { return nil }
        let count = gap.count >= 8 ? 4 : 2
        var lead = (gap.count - count) / 2
        // できれば、ちょうどの時刻から始める（前の時間帯とは 1 マス空けたまま）
        if (gap.start + lead) % 2 == 1, lead > 1 { lead -= 1 }
        return AiryTimerSpan(start: gap.start + lead, count: count)
    }
}

import AiryKit
import SwiftUI

/// 時間帯を1行ずつ並べ、押した行の下で始まりと終わりの時刻を選ぶ（時計で合わせにくい 30 分単位の調整のため）
struct ScheduleList: View {
    @Binding var schedule: AiryTimerSchedule
    /// 開いている時間帯
    @Binding var selection: AiryTimerSpan?
    let isEditable: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            // 時刻を変えても同じ行だと分かるように、値ではなく番号で見分ける
            ForEach(Array(schedule.spans.enumerated()), id: \.offset) { index, span in
                if index > 0 { Divider() }
                row(span, index: index)
                if span == selection {
                    editor(span)
                }
            }
            if schedule.spans.isEmpty {
                Text("一日中キープ")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            }
        }
        .disabled(!isEditable)
    }

    private func row(_ span: AiryTimerSpan, index: Int) -> some View {
        let isOpen = span == selection
        return Button {
            withAnimation(.snappy) { selection = isOpen ? nil : span }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 10, height: 10)
                // 大きな文字では、長さを時刻の下に置く
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Text(span.text)
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(isOpen ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(span.durationText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(span.text)、\(span.durationText)")
        .accessibilityHint(isOpen ? "閉じます" : "時刻を変えます")
        .accessibilityIdentifier("span-\(index)")
    }

    private func editor(_ span: AiryTimerSpan) -> some View {
        HStack(spacing: 4) {
            if span.count < AiryTimerSchedule.slotCount {
                wheel("始まり", of: span, part: .start)
                Text("から")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                wheel("終わり", of: span, part: .end)
            } else {
                Spacer()
            }
            Button(role: .destructive) {
                withAnimation(.snappy) {
                    schedule = schedule.replacing(span, with: nil)
                    selection = nil
                }
            } label: {
                Image(systemName: "trash")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .accessibilityLabel("この時間帯を削除")
            .accessibilityIdentifier("delete-span")
        }
        // 2つの輪とボタンを1行に並べるので、入る大きさで止める（選んだ時刻は、上の行に大きな文字でも出ている）
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// 選べる時刻は、隣の時間帯と 1 マス空くところまで
    private func wheel(_ title: String, of span: AiryTimerSpan, part: AiryTimerSpan.Part) -> some View {
        let steps = span.steps(of: part, in: schedule)
        return Picker(title, selection: Binding<Int>(
            get: { part == .start ? span.start : span.end },
            set: { slot in
                guard let step = steps.first(where: { $0.slot == slot }), step.span != span else { return }
                schedule = schedule.replacing(span, with: step.span)
                selection = step.span
            }
        )) {
            ForEach(steps, id: \.slot) { step in
                Text(part == .start ? step.span.startText : step.span.endText)
                    .monospacedDigit()
                    .tag(step.slot)
            }
        }
        .pickerStyle(.wheel)
        .frame(maxWidth: .infinity)
        .frame(height: 120)
        .clipped()
        .accessibilityIdentifier(part == .start ? "wheel-start" : "wheel-end")
    }
}

extension AiryTimerSpan {
    /// `part`（始まりか終わり）に選べる時刻のマスと、それを選んだときの時間帯。時刻の順
    func steps(of part: Part, in schedule: AiryTimerSchedule) -> [(slot: Int, span: AiryTimerSpan)] {
        let first = schedule.moving(part, of: self, by: -AiryTimerSchedule.slotCount)
        let last = schedule.moving(part, of: self, by: AiryTimerSchedule.slotCount)
        // 始まりは遅いほど、終わりは早いほど短い
        let lengths = min(first.count, last.count)...max(first.count, last.count)
        switch part {
        case .start:
            return lengths.reversed().map { count in
                let span = AiryTimerSpan(start: start + self.count - count, count: count)
                return (span.start, span)
            }
        case .end, .whole:
            return lengths.map { count in
                let span = AiryTimerSpan(start: start, count: count)
                return (span.end, span)
            }
        }
    }
}

/// 24 時間を1本の帯にしたもの。通常運転の時間を塗る。読み上げは、置いた側が言葉で行う
struct ScheduleBar: View {
    let schedule: AiryTimerSchedule
    /// これだけを濃く出す（リストで開いている時間帯）
    var selection: AiryTimerSpan?
    var height: CGFloat = 12
    /// 通常運転の色。おすすめタイマーが OFF の系統は、使われていない時間帯なので灰色で出す
    var tint: Color = .green
    /// 下に 0、6、12、18、24 の目盛りを付けるか
    var showsHours = false

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { proxy in
                let slotWidth = proxy.size.width / CGFloat(AiryTimerSchedule.slotCount)
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color(.tertiarySystemFill))
                    ForEach(schedule.onRanges, id: \.lowerBound) { range in
                        Rectangle()
                            .fill(tint.opacity(isDimmed(range) ? 0.4 : 1))
                            .frame(width: slotWidth * CGFloat(range.count))
                            .offset(x: slotWidth * CGFloat(range.lowerBound))
                    }
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: height / 3, style: .continuous))
            if showsHours {
                // 6、12、18 は帯の上の位置に中央をそろえ、0 と 24 は帯の端にそろえる
                HStack {
                    Text("0")
                    Spacer()
                    Text("24")
                }
                .overlay {
                    GeometryReader { proxy in
                        ForEach([6, 12, 18], id: \.self) { hour in
                            Text("\(hour)")
                                .fixedSize()
                                .position(x: proxy.size.width * CGFloat(hour) / 24, y: proxy.size.height / 2)
                        }
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
        .accessibilityHidden(true)
    }

    private func isDimmed(_ range: Range<Int>) -> Bool {
        guard let selection else { return false }
        return !selection.slots.contains(range.lowerBound)
    }
}

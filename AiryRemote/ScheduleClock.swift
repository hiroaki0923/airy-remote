import AiryKit
import SwiftUI

/// 24 時間の時計。上が 0 時、下が 12 時で、通常運転の時間を輪の上の帯で出す（iPhone の睡眠スケジュールと同じ見方）
///
/// 帯を押すと選び、選んだ帯の両端のつまみで始まりと終わりを、帯の真ん中を持って全体を動かす。30 分ごとに止まる。
/// キープ（灰色）のところを押すと、そこに時間帯を足す。押すのはスクロールの邪魔をしないので、灰色のところからも画面を動かせる。
/// 輪の外と内側では何も拾わない。`isEditable` が false なら見るだけ
struct ScheduleClock: View {
    @Binding var schedule: AiryTimerSchedule
    @Binding var selection: AiryTimerSpan?
    let isEditable: Bool

    @State private var drag: ScheduleClockDrag?

    var body: some View {
        GeometryReader { proxy in
            let layout = ScheduleClockLayout(side: min(proxy.size.width, proxy.size.height))
            ZStack {
                dial(layout)
                ForEach(schedule.spans, id: \.self) { span in
                    ClockArc(span: span, radius: layout.radius)
                        .stroke(
                            Color.green.opacity(selection == nil || selection == span ? 1 : 0.4),
                            style: StrokeStyle(lineWidth: ScheduleClockLayout.band)
                        )
                }
                now(layout)
                if isEditable, let selection, selection.count < AiryTimerSchedule.slotCount {
                    handle.position(layout.point(at: Double(selection.start)))
                    handle.position(layout.point(at: Double(selection.start + selection.count)))
                }
                center
                    .frame(width: layout.radius * 1.15)
                accessibleEdges(layout)
            }
            .frame(width: layout.side, height: layout.side)
            .overlay {
                if isEditable {
                    ClockTouches(
                        target: { layout.target(at: $0, in: schedule, selection: selection) },
                        onSelect: { selection = $0 },
                        onAdd: { added in
                            schedule = schedule.setting(added.slots, on: true)
                            selection = added
                        },
                        onDrag: { part, point in
                            guard let selection else { return }
                            drag = ScheduleClockDrag(part, of: selection, in: schedule, from: layout.slot(at: point))
                        },
                        onMove: { move(to: layout.slot(at: $0)) },
                        onEnd: { drag = nil }
                    )
                    .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 300)
        .sensoryFeedback(.selection, trigger: schedule) { _, _ in isEditable }
    }

    private func move(to slot: Double) {
        guard let span = drag?.move(to: slot), let base = drag, span != selection else { return }
        schedule = base.schedule.replacing(base.span, with: span)
        selection = span
    }

    // MARK: - 絵

    private func dial(_ layout: ScheduleClockLayout) -> some View {
        ZStack {
            Circle()
                .stroke(Color(.tertiarySystemFill), lineWidth: ScheduleClockLayout.band)
                .frame(width: layout.radius * 2, height: layout.radius * 2)
            let edge = layout.radius - ScheduleClockLayout.band / 2
            Path { path in
                for hour in 0..<24 {
                    path.move(to: layout.point(at: Double(hour * 2), radius: edge - 5))
                    path.addLine(to: layout.point(at: Double(hour * 2), radius: edge - (hour % 6 == 0 ? 11 : 8)))
                }
            }
            .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text("\(hour)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .position(layout.point(at: Double(hour * 2), radius: edge - 21))
            }
            Image(systemName: "moon.stars.fill")
                .foregroundStyle(.indigo)
                .font(.caption)
                .position(layout.point(at: 0, radius: edge - 40))
            Image(systemName: "sun.max.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .position(layout.point(at: 24, radius: edge - 40))
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityHidden(true)
    }

    /// いまの時刻（この端末の時計で。`AppClock`）
    private func now(_ layout: ScheduleClockLayout) -> some View {
        TimelineView(.everyMinute) { context in
            let time = Calendar.current.dateComponents([.hour, .minute], from: AppClock.shifted(context.date))
            let slot = Double((time.hour ?? 0) * 60 + (time.minute ?? 0)) / Double(AiryTimerSchedule.slotMinutes)
            Path { path in
                path.move(to: layout.point(at: slot, radius: layout.radius - ScheduleClockLayout.band / 2))
                path.addLine(to: layout.point(at: slot, radius: layout.radius + ScheduleClockLayout.band / 2))
            }
            .stroke(Color.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .accessibilityHidden(true)
    }

    private var handle: some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(Color.green, lineWidth: 3))
            .frame(width: 28, height: 28)
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            .accessibilityHidden(true)
    }

    /// 選んだ時間帯の時刻と長さ。選んでいなければ合計
    private var center: some View {
        VStack(spacing: 2) {
            Text(selection?.text ?? schedule.totalText)
                .font(.headline.monospacedDigit())
                .contentTransition(.numericText())
            Text(selection?.durationText ?? "通常運転の合計")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityHidden(true)
    }

    /// VoiceOver では、どの時間帯の始まりと終わりも、上下のスワイプで 30 分ずつ動かせる
    private func accessibleEdges(_ layout: ScheduleClockLayout) -> some View {
        ForEach(Array(schedule.spans.enumerated()), id: \.offset) { index, span in
            edge(.start, of: span, index: index)
                .position(layout.point(at: Double(span.start)))
            edge(.end, of: span, index: index)
                .position(layout.point(at: Double(span.start + span.count)))
        }
    }

    @ViewBuilder
    private func edge(_ part: AiryTimerSpan.Part, of span: AiryTimerSpan, index: Int) -> some View {
        let element = Color.clear
            .frame(width: 44, height: 44)
            .accessibilityElement()
            .accessibilityLabel("\(index + 1)つ目の時間帯の\(part == .start ? "始まり" : "終わり")")
            .accessibilityValue(part == .start ? span.startText : span.endText)
            .accessibilityIdentifier("edge-\(index)-\(part == .start ? "start" : "end")")
        if isEditable {
            element.accessibilityAdjustableAction { direction in
                let moved = schedule.moving(part, of: span, by: direction == .increment ? 1 : -1)
                schedule = schedule.replacing(span, with: moved)
                selection = moved
            }
        } else {
            element
        }
    }
}

/// 時計の上の位置とマス。マスは 0 が上（0 時）で、時計回りに 48 で一周
struct ScheduleClockLayout: Equatable {
    /// 輪の太さ
    static let band: CGFloat = 34
    /// つまみを拾う半径（直径で 44pt 以上）
    static let handleReach: CGFloat = 24

    let side: CGFloat
    /// 輪の真ん中の半径。つまみが輪からはみ出さない太さなので、外側の余白は少しでよい
    var radius: CGFloat { side / 2 - Self.band / 2 - 2 }

    func point(at slot: Double, radius: CGFloat? = nil) -> CGPoint {
        let angle = slot / Double(AiryTimerSchedule.slotCount) * 2 * .pi
        let radius = radius ?? self.radius
        return CGPoint(x: side / 2 + radius * sin(angle), y: side / 2 - radius * cos(angle))
    }

    /// `point` の向きのマス（0..<48 の小数）
    func slot(at point: CGPoint) -> Double {
        let angle = atan2(point.x - side / 2, side / 2 - point.y)
        let slot = angle / (2 * .pi) * Double(AiryTimerSchedule.slotCount)
        return slot < 0 ? slot + Double(AiryTimerSchedule.slotCount) : slot
    }

    enum Target: Equatable {
        /// 選んでいる時間帯の、つまみか帯。触れたらすぐ動かせる
        case drag(AiryTimerSpan.Part)
        /// 選んでいない時間帯の帯。押すと選ぶ
        case select(AiryTimerSpan)
        /// キープのところ。押すと、この時間帯を足す
        case add(AiryTimerSpan)
    }

    /// `point` で拾うもの。輪の外と内側、足す余地の無い隙間では nil
    func target(at point: CGPoint, in schedule: AiryTimerSchedule, selection: AiryTimerSpan?) -> Target? {
        if let selection, selection.count < AiryTimerSchedule.slotCount {
            let start = distance(point, self.point(at: Double(selection.start)))
            let end = distance(point, self.point(at: Double(selection.start + selection.count)))
            if min(start, end) <= Self.handleReach { return .drag(start < end ? .start : .end) }
        }
        // 輪より少し広く拾う（44pt 以上）
        guard abs(distance(point, CGPoint(x: side / 2, y: side / 2)) - radius) <= Self.band / 2 + 6 else { return nil }
        let slot = self.slot(at: point)
        guard let span = schedule.spans.first(where: { $0.slots.contains(AiryTimerSpan.wrap(Int(slot))) }) else {
            return schedule.spanToAdd(around: slot).map(Target.add)
        }
        return span == selection ? .drag(.whole) : .select(span)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

/// 時計の上のドラッグ1回分
///
/// 触れたところからどれだけ回したかで動かす（触れただけでは動かない）。0 時をまたいでも、行き過ぎて止まってから戻しても、指についてくる
struct ScheduleClockDrag {
    let part: AiryTimerSpan.Part
    /// 動かす前の時間帯
    let span: AiryTimerSpan
    let schedule: AiryTimerSchedule
    private var last: Double
    private var turned = 0.0

    init(_ part: AiryTimerSpan.Part, of span: AiryTimerSpan, in schedule: AiryTimerSchedule, from slot: Double) {
        self.part = part
        self.span = span
        self.schedule = schedule
        last = slot
    }

    /// 指が `slot` の向きに来たときの時間帯
    mutating func move(to slot: Double) -> AiryTimerSpan {
        let turn = Double(AiryTimerSchedule.slotCount)
        // 近いほうの回り方で数える
        turned += (slot - last).remainder(dividingBy: turn)
        last = slot
        return schedule.moving(part, of: span, by: Int(turned.rounded()))
    }
}

/// 時間帯1つ分の弧
private struct ClockArc: Shape {
    let span: AiryTimerSpan
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        func angle(_ slot: Int) -> Angle { .degrees(Double(slot) / Double(AiryTimerSchedule.slotCount) * 360 - 90) }
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY), radius: radius,
            startAngle: angle(span.start), endAngle: angle(span.start + span.count), clockwise: false
        )
        return path
    }
}

/// 時計の上のタッチを受ける。拾うものが無いところのタッチは下に通す
///
/// SwiftUI の `DragGesture` は、`ScrollView` の中では、触れた場所を見て断ることも、スクロールより先に始めることもできないので、UIKit の認識を使う
private struct ClockTouches: UIViewRepresentable {
    let target: (CGPoint) -> ScheduleClockLayout.Target?
    let onSelect: (AiryTimerSpan) -> Void
    let onAdd: (AiryTimerSpan) -> Void
    let onDrag: (AiryTimerSpan.Part, CGPoint) -> Void
    let onMove: (CGPoint) -> Void
    let onEnd: () -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.target = target
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        // 触れた瞬間に始めて、スクロール、シートを下げる、前の画面に戻る、より先に取る
        let drag = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.dragged))
        drag.minimumPressDuration = 0
        drag.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(drag)
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.target = target
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class TouchView: UIView {
        var target: (CGPoint) -> ScheduleClockLayout.Target? = { _ in nil }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { target(point) != nil }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ClockTouches

        init(parent: ClockTouches) {
            self.parent = parent
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            switch parent.target(recognizer.location(in: recognizer.view)) {
            case .select(let span): parent.onSelect(span)
            case .add(let span): parent.onAdd(span)
            case .drag, nil: break
            }
        }

        @objc func dragged(_ recognizer: UILongPressGestureRecognizer) {
            let point = recognizer.location(in: recognizer.view)
            switch recognizer.state {
            case .began:
                if case .drag(let part) = parent.target(point) { parent.onDrag(part, point) }
            case .changed:
                parent.onMove(point)
            case .ended, .cancelled, .failed:
                parent.onEnd()
            default:
                break
            }
        }

        /// 選んでいる時間帯だけを動かす。ほかの帯と、キープのところから始めたときは、スクロールに任せる
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if case .drag = parent.target(touch.location(in: recognizer.view)) { return true }
            return false
        }
    }
}

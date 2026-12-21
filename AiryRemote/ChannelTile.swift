import AiryKit
import SwiftUI

/// 系統1つのタイル。上から、見出し（記号と名前）、運転状態の札と運転の切り替え、設定温度（−/+）、室温、風量、おすすめタイマー
///
/// 系統の操作はすべてここで行い、シートは開かない。余白をタップしても何も起きない。
/// 主電源が切れているときはタイルを薄く出すが、操作は止めない（`AppModel` も、主電源が切れているときの操作を止めていない）。
///
/// ベースの系統（床下の基礎を温める系統。`AiryUnit.isBase`）は、冷房の間、エアリーが止める（基礎を冷やす運転は無い）。
/// その間だけ、札を「冷房では停止」にして、運転（止まっているとき）とおすすめタイマーの切り替えを押せなくする。
/// 暖房と除湿では、ほかの系統と同じ（ユーザーの決定。2026-12-21。公式アプリは、ベースの系統のこの2つをいつも薄く出す）
struct ChannelTile: View {
    let channel: AiryChannel
    /// 主電源が切れているときは薄く出す（系統の値は 0xF1 のまま）
    let poweredOff: Bool
    /// 冷房の間のベースの系統（`AiryUnit.isRestingBase`）
    var resting = false
    /// 見出しの高さ（`TileOverview.headerHeight`）
    let headerHeight: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChannelTileHeader(channel: channel, resting: resting, headerHeight: headerHeight)
            ChannelTileRun(channel: channel, resting: resting)
                .padding(.top, 10)
            TileSetpoint(channel: channel)
                .padding(.top, 10)
            TileRoomTemperature(channel: channel)
                .padding(.top, 2)
            Spacer(minLength: 12)
            TileFan(channel: channel)
            TileTimer(channel: channel, resting: resting)
                .padding(.top, 10)
        }
        .tile()
        .opacity(poweredOff ? 0.55 : 1)
    }
}

/// 系統のタイルの見出しの行。記号と名前だけを置き、名前に残りの幅をすべて渡す
///
/// 名前は利用者が付けるので長いことがある。そのため室温などを横に並べず、名前は2行まで折り返す
/// （同じ言葉で始まる名前どうしを、1行目だけで切らずに見分けられるように）。それでも入らなければ末尾を切る（VoiceOver は名前を全部読む）。
/// 送っている間と失敗したときの印は、記号に出す（`ChannelBadge`）。名前の横に置くと、印が出たり消えたりするたびに
/// 名前の折り返しが変わり、見出しをそろえているほかのタイルまで上下に動くので。
/// VoiceOver では見出しとして、系統、運転状態、室温、途中経過（失敗した操作があれば、その文言も）をまとめて読む
private struct ChannelTileHeader: View {
    @Environment(AppModel.self) private var model
    let channel: AiryChannel
    var resting = false
    let headerHeight: CGFloat?

    var body: some View {
        // 記号と名前の間は、全体のタイルの見出しと同じ
        HStack(spacing: 8) {
            ChannelBadge(channel: channel)
            Text(model.channelName(channel.index) ?? channel.defaultName)
                .font(.headline)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .tileHeader(height: headerHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("channel-\(channel.label)")
    }

    /// 運転の切り替え、設定温度、風量、おすすめタイマーの値は、それぞれの操作が自分で読むので、ここには入れない。
    /// 室温はここで読む（ほかに出すところでは VoiceOver に読ませず、二度読まない）
    private var summary: String {
        var parts = [channel.defaultName]
        if let name = model.channelName(channel.index) {
            parts.append(name)
        }
        parts += [
            channel.operation.text(resting: resting),
            "室温 \(celsius(channel.roomTemperature))",
        ]
        let controls = TileStatus.controls(of: channel.index)
        if let status = TileStatus.spoken(for: controls, in: model) {
            parts.append(status)
        }
        // 文言は、ほかにはタイルの記号から開く吹き出しにしか出ないので、ここで読む
        for control in controls {
            if case .channel(_, let which) = control, let failure = model.failures[control] {
                parts.append("\(which.text)、\(failure)")
            }
        }
        return parts.joined(separator: "、")
    }
}

/// 運転状態の札（通常運転、キープ、停止）を左に、運転の切り替えを右に置く
///
/// 切り替えを ON にすると 0x31、OFF にすると 0x30 を書く（`AppModel.send(.operation(on:))`。0x32 は書かない）。
/// キープのときは切り替えを OFF に出し、札に「キープ」と出す（公式アプリの「OFF／キープ」と同じまとめ方）。ON にすると 0x31 を書く。
/// 知らない値のときも切り替えは OFF に出し、札に生の値を出す。ON にすると 0x31 を書く（出す位置は `AppModel.runSwitch`）。
/// 送っている間は切り替えを押せず、送った側に出しておく（札は機器から読んだ値のまま）。同じ系統の運転を重ねて送らない（`AppModel.perform`）
private struct ChannelTileRun: View {
    @Environment(AppModel.self) private var model
    let channel: AiryChannel
    /// 冷房の間のベースの系統。止まっていれば、札にそう出して、切り替えを押せなくする（動いていれば、止められるように残す）
    var resting = false

    private var locked: Bool { resting && channel.operation == .off }

    private var control: Control { .channel(channel.index, .operation) }

    var body: some View {
        // 入らなければ（文字が大きい、知らない値の札が長い）札を縮める。行を縦に並べ替えると、札の長さ（運転状態）によって
        // タイルごとに形が変わるので、並べ替えない
        HStack(spacing: 0) {
            badge
            Spacer(minLength: 4)
            toggle
                .fixedSize()
        }
        // 全体のタイルの主電源の札と、札の高さをそろえる
        .frame(minHeight: TileMetrics.badgeRowHeight)
    }

    /// 見出しが運転状態を読むので、VoiceOver には読ませない
    private var badge: some View {
        OperationBadge(operation: channel.operation, resting: resting)
            .accessibilityHidden(true)
    }

    private var toggle: some View {
        Toggle("\(channel.defaultName) の運転", isOn: Binding<Bool>(
            get: { model.runSwitch(of: channel) },
            set: { model.send(.operation(on: $0), to: channel.index) }
        ))
        .labelsHidden()
        // 押せるところは行の高さ（`TileMetrics.badgeRowHeight`）と同じなので、並びの高さは変わらない
        .modifier(SwitchHitArea {
            model.send(.operation(on: !model.runSwitch(of: channel)), to: channel.index)
        })
        .disabled(locked || model.inFlight.contains(control))
        .accessibilityValue(spokenValue)
        .accessibilityIdentifier("run-\(channel.label)")
    }

    /// 「オン」「オフ」に、キープや知らない値のとき（切り替えが OFF でも、停止とは限らない）と、送っている間を添える
    private var spokenValue: String {
        var parts = [model.runSwitch(of: channel) ? "オン" : "オフ"]
        if model.inFlight.contains(control) {
            parts.append("送っています")
        } else if locked {
            parts.append("冷房では止まります")
        } else {
            switch channel.operation {
            case .keep, .unknown: parts.append(channel.operation.text)
            case .on, .off: break
            }
        }
        return parts.joined(separator: "、")
    }
}

/// 設定温度: [−] 27℃ [+]。押すとすぐに数字が変わり、押し終えてから送る（`AppModel.stepSetpoint`）
///
/// 送る前と送っている間は、まだ機器で確かめていない値なので印を添える（`UnconfirmedMark`）。−/+ は範囲の端と、送っている間は押せない。
/// VoiceOver では −/+ のボタンのほかに、数字を上下のスワイプで 1℃ ずつ変えられる項目にする
private struct TileSetpoint: View {
    @Environment(AppModel.self) private var model
    let channel: AiryChannel
    /// 数字の大きさ。文字の大きさの設定に合わせて変える
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 38
    /// −/+ の丸の大きさ（押せるところは高さ 44pt に広げる。`StepButtonStyle`）
    @ScaledMetric(relativeTo: .body) private var buttonSize: CGFloat = 36

    private var control: Control { .channel(channel.index, .setpoint) }

    var body: some View {
        let shown = model.shown(control, channel.setpoint)
        let busy = model.inFlight.contains(control)
        let canLower = !busy && model.setpointTarget(from: shown, by: -1) != nil
        let canRaise = !busy && model.setpointTarget(from: shown, by: 1) != nil
        // [−] 27℃ [+] が1行に入らなければ（文字が大きいとき）、数字を上に置き、その下に −/+ を並べる。数字は切らない
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                stepButton(by: -1, enabled: canLower)
                Spacer(minLength: 0)
                number(shown, canLower: canLower, canRaise: canRaise)
                    .fixedSize()
                Spacer(minLength: 0)
                stepButton(by: 1, enabled: canRaise)
            }
            VStack(spacing: 6) {
                number(shown, canLower: canLower, canRaise: canRaise)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                HStack {
                    stepButton(by: -1, enabled: canLower)
                    Spacer(minLength: 8)
                    stepButton(by: 1, enabled: canRaise)
                }
            }
        }
    }

    /// 数字を大きく、℃ を小さく。送る前と送っている間は、℃ の上に印を添える（`UnconfirmedMark`）
    private func number(_ shown: Int, canLower: Bool, canRaise: Bool) -> some View {
        Text("\(Text(String(shown)).font(.system(size: numberSize, weight: .semibold, design: .rounded)))\(Text("℃").font(.system(.headline, design: .rounded, weight: .semibold)))")
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(shown)))
            .animation(.snappy, value: shown)
            .accessibilityLabel("\(channel.defaultName) の設定温度")
            .accessibilityValue(spokenValue(shown))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: if canRaise { model.stepSetpoint(of: channel, by: 1) }
                case .decrement: if canLower { model.stepSetpoint(of: channel, by: -1) }
                @unknown default: break
                }
            }
            .accessibilityIdentifier("setpoint-\(channel.label)")
            // ℃ の上の空き（℃ は数字より小さい）に置くので、並びの大きさは変わらない
            .overlay(alignment: .topTrailing) {
                if model.isUnconfirmed(control) {
                    UnconfirmedMark()
                }
            }
    }

    private func spokenValue(_ shown: Int) -> String {
        if model.inFlight.contains(control) {
            return "\(celsius(shown))、送っています"
        }
        if model.settling.contains(control) {
            return "\(celsius(shown))、これから送ります"
        }
        return celsius(shown)
    }

    private func stepButton(by delta: Int, enabled: Bool) -> some View {
        Button {
            model.stepSetpoint(of: channel, by: delta)
        } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
        }
        .buttonStyle(StepButtonStyle(size: buttonSize))
        .disabled(!enabled)
        .accessibilityLabel("\(channel.defaultName) の設定温度を\(delta < 0 ? "下げる" : "上げる")")
        .accessibilityIdentifier("setpoint-\(delta < 0 ? "down" : "up")-\(channel.label)")
    }
}

/// 系統の室温（0xFA）。設定温度のすぐ下に、小さく真ん中にそろえて出す（設定した温度と、いまの温度を続けて読めるように）
///
/// 見出しの横には置かない（名前は利用者が付けるので長いことがあり、名前に幅を全部渡すため）。
/// 値が無い（0xFF、0xC8。`AiryChannel.roomTemperature`）ときは「室温 —」。
/// VoiceOver では見出しが室温を読むので、ここは読ませない（二度読まない）
private struct TileRoomTemperature: View {
    let channel: AiryChannel

    var body: some View {
        HStack(spacing: 4) {
            Text("室温")
                .foregroundStyle(.secondary)
            Text(celsius(channel.roomTemperature))
                .monospacedDigit()
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}

/// 設定温度の −/+ の丸いボタン。系統の記号と同じ色の丸にし、押せないときは灰色にする
private struct StepButtonStyle: ButtonStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        StepButtonBody(configuration: configuration, size: size)
    }

    /// `isEnabled` は ButtonStyle では読めないことがあるので、View の中で読む
    private struct StepButtonBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: ButtonStyleConfiguration
        let size: CGFloat

        var body: some View {
            configuration.label
                .font(.body.weight(.bold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: size, height: size)
                .background(Circle().fill(isEnabled ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.5))))
                .opacity(configuration.isPressed ? 0.5 : 1)
                // 丸の上下を広げて、並びの高さを 44pt にする
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                // 押せるところは横にも広げて 44pt 四方にする。並びの幅は丸のまま（[−] 27℃ [+] を1行に入れるため）で、
                // 広げた分はタイルの余白と、数字との間の空きに重ねる
                .modifier(TileHitArea(minWidth: 44, minHeight: 44))
        }
    }
}

/// 切り替え（`Toggle`、`labelsHidden`）の押せるところを、並びの大きさを変えずに高さ 44pt まで広げる。運転とおすすめタイマーで使う
///
/// 切り替えは、自分の枠（iOS 26.5 で 61×28pt）の外のタップを拾わない（シミュレータで確かめた）。
/// 後ろに押せるところを敷き、枠の外（上下）を押したときも `toggle` で同じように切り替える。
/// 送っている間は、切り替えに付けた `disabled` でどちらも押せない。VoiceOver には読ませない（切り替えそのものが読む）
private struct SwitchHitArea: ViewModifier {
    let toggle: () -> Void

    func body(content: Content) -> some View {
        content.background {
            Color.clear
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .accessibilityHidden(true)
        }
    }
}

/// 風量: 自動 | 弱 | 強。押すとすぐ1回送る
///
/// 知らない値のときは、どれも選ばず、見出しの横に生の値を出す（「風量 不明（0x33）」。系統のシートは無いので、ここでしか見えない）
private struct TileFan: View {
    @Environment(AppModel.self) private var model
    let channel: AiryChannel

    var body: some View {
        let control = Control.channel(channel.index, .fan)
        let picker = Picker("\(channel.defaultName) の風量", selection: Binding<AiryFan>(
            get: { model.shown(control, channel.fan) },
            set: { model.send(.fan($0), to: channel.index) }
        )) {
            ForEach(AiryFan.settable, id: \.self) { fan in
                Text(fan.text).tag(fan)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(model.inFlight.contains(control))
        // セグメントの切り替えは、VoiceOver が Picker の名前を読まないので、名前を付け直す
        .accessibilityLabel("\(channel.defaultName) の風量")
        .accessibilityIdentifier("fan-\(channel.label)")
        // 見出しを左に置いて1行に入らなければ、見出しの下に置く
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                caption
                picker
            }
            VStack(alignment: .leading, spacing: 4) {
                caption
                picker
            }
        }
    }

    /// 見出し。VoiceOver では、切り替えの名前（「系統 A の風量」）が読むので読ませない。
    /// 知らない値のときは生の値を添え、VoiceOver にも読ませる（どのセグメントも選ばれていない理由が、ほかでは分からないので）
    @ViewBuilder
    private var caption: some View {
        if case .unknown = channel.fan {
            HStack(spacing: 4) {
                Text("風量")
                    .foregroundStyle(.secondary)
                Text(channel.fan.text)
            }
            .font(.footnote)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(channel.defaultName) の風量、\(channel.fan.text)")
        } else {
            Text("風量")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityHidden(true)
        }
    }
}

/// おすすめタイマーの ON/OFF。押すとすぐ1回送る
///
/// 「おすすめタイマー」が1行に入らなければ、「おすすめ／タイマー」の2行にする（言葉は略さない。途中で折り返させると「おすすめタイ／マー」になる）。
/// 押せるところは、運転の切り替えと同じく高さ 44pt に広げる（`SwitchHitArea`）。見出しを押しても切り替えない
private struct TileTimer: View {
    @Environment(AppModel.self) private var model
    let channel: AiryChannel
    /// 冷房の間のベースの系統。おすすめタイマーは効かないので、押せなくする
    var resting = false

    private var control: Control { .channel(channel.index, .timer) }

    /// 切り替えに出す位置。送っている間は送った側
    private var isOn: Bool { model.shown(control, channel.timer == .on) }

    var body: some View {
        HStack(spacing: 0) {
            caption
                .layoutPriority(1)
            Spacer(minLength: 8)
            Toggle("\(channel.defaultName) のおすすめタイマー", isOn: Binding<Bool>(
                get: { isOn },
                set: { model.send(.timer(on: $0), to: channel.index) }
            ))
            .labelsHidden()
            .modifier(SwitchHitArea {
                model.send(.timer(on: !isOn), to: channel.index)
            })
            .fixedSize()
            .disabled(resting || model.inFlight.contains(control))
            .accessibilityIdentifier("timer-\(channel.label)")
        }
    }

    /// 見出し。VoiceOver では、切り替えの名前（「系統 A のおすすめタイマー」）が読むので読ませない
    private var caption: some View {
        ViewThatFits(in: .horizontal) {
            Text("おすすめタイマー")
                .fixedSize()
            Text("おすすめ\nタイマー")
                .fixedSize()
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

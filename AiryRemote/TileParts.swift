import AiryKit
import SwiftUI

/// タイルどうしでそろえる寸法
enum TileMetrics {
    /// 札の行（系統の運転状態と切り替え、全体の主電源）の高さ。切り替えを押せる高さ（44pt）にし、全体のタイルの札も同じ高さの行に置いて、札の位置をそろえる
    static let badgeRowHeight: CGFloat = 44
}

/// 押せるところを、並び（レイアウト）の大きさを変えずに `minWidth` × `minHeight` まで広げる。広げた分は、まわりの押せないところに重ねる
///
/// ボタンの見た目の中（`Button` の label）に付ける。広げる前の `contentShape` の後に付けること（前に付けると、その形で切られる）。
/// SwiftUI は枠の少し外のタップも拾うが、その幅は文書化されていないので、44pt はここで明示する
struct TileHitArea: ViewModifier {
    let minWidth: CGFloat
    let minHeight: CGFloat

    func body(content: Content) -> some View {
        content.background {
            Color.clear
                .frame(minWidth: minWidth, minHeight: minHeight)
                .contentShape(Rectangle())
        }
    }
}

/// 全体のタイルの外気温（見出しと温度）
struct TileTemperature: View {
    let label: String
    let value: Int?

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(.secondary)
            Text(celsius(value))
                .monospacedDigit()
        }
        .font(.subheadline)
        .lineLimit(1)
    }
}

/// タイルの下の小さな値（見出しと値）。1行に入らなければ、見出しの下に値を置く（見出しも値も切らない）
struct TileRow: View {
    let label: String
    let value: String
    var symbol: String?
    var tint: Color?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                labelText
                Spacer(minLength: 6)
                valueText
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
                labelText
                valueText
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
    }

    private var labelText: some View {
        Text(label)
            .foregroundStyle(tint ?? .secondary)
    }

    private var valueText: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
            }
            Text(value)
        }
        .fontWeight(tint == nil ? .medium : .bold)
        .foregroundStyle(tint ?? .primary)
    }
}

/// 全体のタイル（と帯）の右上。送っている間はくるくる、失敗した操作があれば赤い印、どちらでもなければ山かっこ
///
/// シートを閉じた後に送り終わった操作の失敗も、ここで分かるようにする（文言はシートを開くと見える）。
/// 系統のタイルは、これを使わずに記号に印を出す（`ChannelBadge`）。VoiceOver で読む言葉（`spoken`）は、どちらも使う
struct TileStatus: View {
    @Environment(AppModel.self) private var model
    let controls: [Control]

    static let unitControls: [Control] = [.power, .mode, .away]

    static func controls(of channel: Int) -> [Control] {
        [ChannelControl.operation, .setpoint, .fan, .timer].map { Control.channel(channel, $0) }
    }

    /// VoiceOver でタイルの値の後に読む言葉。何も無ければ nil
    @MainActor
    static func spoken(for controls: [Control], in model: AppModel) -> String? {
        if controls.contains(where: model.inFlight.contains) {
            return "送っています"
        }
        if controls.contains(where: model.settling.contains) {
            return "これから送る操作があります"
        }
        if controls.contains(where: { model.failures[$0] != nil }) {
            return "失敗した操作があります"
        }
        return nil
    }

    var body: some View {
        Group {
            if controls.contains(where: model.inFlight.contains) {
                ProgressView()
                    .controlSize(.small)
            } else if controls.contains(where: { model.failures[$0] != nil }) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityHidden(true)
    }
}

/// タイルの見出しの、そろえる前の高さ。いちばん高いものを `TileOverview` に知らせる
struct TileHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    /// タイルの見出しの行。そろえる前の自分の高さを知らせ、`height`（いちばん高い見出し）にそろえる
    ///
    /// 低い見出しは上に寄せる（真ん中に置くと、同じ行のタイルどうしで記号と名前の高さがずれる）。
    /// 見出しの下の行（札、−/+）は、見出しの高さがそろうのでずれない
    func tileHeader(height: CGFloat?) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: TileHeaderHeightKey.self, value: proxy.size.height)
            }
        }
        .frame(minHeight: height, alignment: .topLeading)
    }

    /// タイルの背景。`highlight` があれば、その色で縁取る（異常など）
    func tile(highlight: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Color(.secondarySystemGroupedBackground)))
            .overlay {
                if let highlight {
                    shape.strokeBorder(highlight, lineWidth: 2)
                }
            }
            .contentShape(shape)
    }
}

/// 系統の記号（A、B、C）と、その系統の操作の途中経過
///
/// 送っている間は、記号の代わりに丸の中でくるくるを回す。失敗した操作があれば、丸の右上に赤い印を付け、
/// 記号を押すと失敗の文言を吹き出しで出す（押せるところは 44pt 四方）。系統のシートは無いので、文言はここでしか見えない。
/// 失敗は、同じ操作をもう一度送るまで残る（`AppModel.failures`）
struct ChannelBadge: View {
    @Environment(AppModel.self) private var model
    let channel: AiryChannel
    /// 丸の大きさ。文字の大きさの設定に合わせて変える
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 28
    @State private var showingFailures = false

    private var controls: [Control] { TileStatus.controls(of: channel.index) }

    var body: some View {
        let sending = controls.contains(where: model.inFlight.contains)
        let failures = sending ? [] : failedControls
        Group {
            if failures.isEmpty {
                mark(sending: sending, failed: false)
            } else {
                Button {
                    showingFailures = true
                } label: {
                    mark(sending: false, failed: true)
                        .contentShape(Circle())
                        .modifier(TileHitArea(minWidth: 44, minHeight: 44))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showingFailures) {
                    FailureList(title: model.channelName(channel.index) ?? channel.defaultName, failures: failures)
                        .presentationCompactAdaptation(.popover)
                }
                .accessibilityIdentifier("failures-\(channel.label)")
            }
        }
        // 見出しの行が、系統、途中経過、失敗の文言をまとめて読む
        .accessibilityHidden(true)
    }

    /// 失敗した操作と、その文言。操作の並び（運転、設定温度、風量、おすすめタイマー）の順
    private var failedControls: [(ChannelControl, String)] {
        controls.compactMap { control in
            guard case .channel(_, let which) = control, let failure = model.failures[control] else { return nil }
            return (which, failure)
        }
    }

    private func mark(sending: Bool, failed: Bool) -> some View {
        ZStack {
            Circle()
                .fill(.tint.opacity(0.15))
            if sending {
                // 既定の灰色だと、丸の色の上で見えにくいので、記号と同じ色にする
                ProgressView()
                    .controlSize(.small)
                    .tint(.accentColor)
            } else {
                Text(channel.label)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.tint)
            }
        }
        .frame(width: size, height: size)
        // 丸の右上の角に重ねる（並びの大きさは変えない）
        .overlay(alignment: .topTrailing) {
            if failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white, .red)
                    .background(Circle().fill(Color(.secondarySystemGroupedBackground)).padding(-1.5))
                    .offset(x: 5, y: -5)
            }
        }
    }
}

/// 系統の記号から開く、失敗した操作の一覧
private struct FailureList: View {
    let title: String
    let failures: [(ChannelControl, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(title)：失敗した操作")
                .font(.headline)
            ForEach(failures, id: \.0) { control, failure in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(control.text)
                            .font(.subheadline.weight(.semibold))
                        Text(failure)
                            .font(.footnote)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            Text("同じ操作をもう一度すると消えます。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 280, alignment: .leading)
        .padding()
    }
}

/// 設定温度に添える、まだ機器で確かめていない値の印（押し終えるのを待っている間と、送っている間）
///
/// 数字そのものは薄くしない。いちばん見ているときに読みにくくなり、主電源が OFF のタイル（薄く出す）では、確かめた値との見分けも付かなくなるので。
/// 印は VoiceOver に読ませない（タイルの設定温度は、値に「これから送ります」「送っています」を添えて読む）
struct UnconfirmedMark: View {
    var body: some View {
        Image(systemName: "clock.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
    }
}

/// 運転状態（通常運転、キープ、停止）。横に入らなければ、文字を縮める（「不明（0x33）」のような長い札でも、切らずに1行に入れる）
struct OperationBadge: View {
    let operation: AiryOperation
    /// 冷房の間のベースの系統。止まっていれば「冷房では停止」と出す
    var resting = false

    var body: some View {
        Text(operation.text(resting: resting))
            .font(.caption.weight(.semibold))
            .foregroundStyle(operation.tint)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(operation.tint.opacity(0.15)))
    }
}

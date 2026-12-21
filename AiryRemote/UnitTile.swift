import AiryKit
import SwiftUI

/// 全体のタイル（か帯）のボタン。VoiceOver では1つの項目として、全体の値をまとめて読む
struct UnitTileButton<Content: View>: View {
    @Environment(AppModel.self) private var model
    let unit: AiryUnit
    let label: Content
    let action: () -> Void

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(.plain)
            .accessibilityLabel(summary)
            .accessibilityHint("主電源、運転モード、おでかけを操作します")
            .accessibilityIdentifier("unit")
    }

    private var summary: String {
        var parts = ["全体"]
        if unit.fault == true {
            parts.append("異常あり")
        }
        parts += [
            "主電源 \(unit.power?.text ?? "—")",
            "運転モード \(unit.modeText)",
            "外気温 \(celsius(unit.outdoorTemperature))",
            "おでかけ \(unit.away?.text ?? "—")",
        ]
        if let status = TileStatus.spoken(for: TileStatus.unitControls, in: model) {
            parts.append(status)
        }
        return parts.joined(separator: "、")
    }
}

/// 全体のタイル。上から、見出し、主電源の札、運転モード（大きく）、外気温、おでかけと異常の2行。
/// 見出しと札の位置は、系統のタイル（見出し、運転状態の札）とそろう（`TileMetrics.badgeRowHeight`）
struct UnitTile: View {
    let unit: AiryUnit
    /// 見出しの高さ（`TileOverview.headerHeight`）
    let headerHeight: CGFloat?
    @ScaledMetric(relativeTo: .largeTitle) private var valueSize: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                UnitBadge()
                Text("全体")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                TileStatus(controls: TileStatus.unitControls)
            }
            .tileHeader(height: headerHeight)
            // 系統のタイルの運転の行（札と切り替え）と同じ高さの行に置き、札の位置をそろえる。
            // 札の下の空き（行の高さの残りの半分）が、運転モードとの間になる
            PowerBadge(power: unit.power)
                .frame(minHeight: TileMetrics.badgeRowHeight, alignment: .leading)
                .padding(.top, 10)
            Text("運転モード")
                .font(.caption)
                .foregroundStyle(.secondary)
            mode
            TileTemperature(label: "外気温", value: unit.outdoorTemperature)
            Spacer(minLength: 12)
            Divider()
                .padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 4) {
                TileRow(label: "おでかけ", value: unit.away?.text ?? "—")
                faultRow
            }
        }
        .tile(highlight: unit.fault == true ? .red : nil)
    }

    /// 運転モードを大きく出す。除湿の強さと、名前の無い値の生の値は、括弧に入れて小さく添える（`AiryUnit.modeParts`）
    ///
    /// 名前と添える言葉を1つの Text にして、1行に入らなければ全体を同じ割合で縮める（「その他（0x…」のように生の値が切れないように）
    private var mode: some View {
        let parts = unit.modeParts
        let name = Text(parts.name)
            .font(.system(size: valueSize, weight: .semibold, design: .rounded))
        let detail = Text(parts.detail.map { "（\($0)）" } ?? "")
            .font(.system(.title3, design: .rounded, weight: .semibold))
            .foregroundStyle(.secondary)
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let mode = unit.mode {
                Image(systemName: mode.symbol)
                    .font(.title2)
                    .foregroundStyle(mode.tint)
            }
            Text("\(name)\(detail)")
                .lineLimit(1)
                .minimumScaleFactor(0.4)
        }
    }

    /// 異常（0x88）。異常があるときは赤く太く出す
    @ViewBuilder
    private var faultRow: some View {
        switch unit.fault {
        case true?:
            TileRow(label: "異常", value: "あり", symbol: "exclamationmark.octagon.fill", tint: .red)
        case false?:
            TileRow(label: "異常", value: "なし")
        case nil:
            TileRow(label: "異常", value: "—")
        }
    }
}

/// 系統 D があるときの、グリッドの上の全体の帯
struct UnitStrip: View {
    let unit: AiryUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                UnitBadge()
                Text("全体")
                    .font(.headline)
                    .lineLimit(1)
                if unit.fault == true {
                    Label("異常あり", systemImage: "exclamationmark.octagon.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                TileStatus(controls: TileStatus.unitControls)
            }
            // 横に4つ並ばなければ 2×2、それでも入らなければ縦に並べる
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(items, id: \.label) { item in
                        StripItem(label: item.label, value: item.value)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        StripItem(label: items[0].label, value: items[0].value)
                        StripItem(label: items[1].label, value: items[1].value)
                    }
                    GridRow {
                        StripItem(label: items[2].label, value: items[2].value)
                        StripItem(label: items[3].label, value: items[3].value)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items, id: \.label) { item in
                        TileRow(label: item.label, value: item.value)
                    }
                }
            }
        }
        .tile(highlight: unit.fault == true ? .red : nil)
    }

    private var items: [(label: String, value: String)] {
        [
            ("主電源", unit.power?.text ?? "—"),
            ("運転モード", unit.modeText),
            ("外気温", celsius(unit.outdoorTemperature)),
            ("おでかけ", unit.away?.text ?? "—"),
        ]
    }
}

/// 帯の中の1項目。小さな見出しの下に値
private struct StripItem: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// 全体の記号
private struct UnitBadge: View {
    /// 丸の大きさ。文字の大きさの設定に合わせて変える
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 28

    var body: some View {
        Image(systemName: "house.fill")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.tint)
            .frame(width: size, height: size)
            .background(Circle().fill(.tint.opacity(0.15)))
            .accessibilityHidden(true)
    }
}

/// 主電源の札
private struct PowerBadge: View {
    let power: AiryPower?

    var body: some View {
        Text("主電源 \(power?.text ?? "—")")
            .font(.caption.weight(.semibold))
            .foregroundStyle(power == .on ? Color.green : Color.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill((power == .on ? Color.green : Color.secondary).opacity(0.15)))
    }
}

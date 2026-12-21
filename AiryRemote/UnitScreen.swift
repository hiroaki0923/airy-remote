import AiryKit
import SwiftUI

/// エアリー1台（ゾーン）の画面。全体と系統をタイルにして 2×2 に並べ、スクロールしなくても全部見えるようにする
///
/// 左上が全体（主電源、運転モード、外気温、おでかけ、異常）で、残りが系統 A、B、C。
/// 全体のタイルは表示だけで、タップすると全体のシートを開く（主電源をうっかり切り替えないように、タイルには操作を置かない）。
/// 系統の操作（運転の ON/OFF、設定温度、風量、おすすめタイマー）は、すべて系統のタイルでその場で行う。系統のタイルからシートは開かない。
/// 系統 D（4つ目）があるときは、全体をグリッドの上の細い帯にして、4つの系統で 2×2 を埋める。
/// 文字をアクセシビリティの大きさにしたときは1列にする（スクロールはするが、設定温度や運転状態は切らない）
struct UnitScreen: View {
    @Environment(AppModel.self) private var model
    /// 全体のシート（主電源、運転モード、外気温、おでかけ）
    @State private var showingUnitSheet = false
    @State private var renaming = false
    @State private var draftName = ""
    /// 起動引数 `-openUnit YES`（か `-openTimer YES`）の全体のシートを、一度だけ開く
    @State private var openedFromArgument = false
    /// 起動引数 `-openSettings YES`（か、その先まで開く `-openDiagnostics YES`）で設定画面を開く
    @State private var showingSettings = UserDefaults.standard.bool(forKey: DefaultsKey.openSettings)
        || UserDefaults.standard.bool(forKey: DefaultsKey.openDiagnostics)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if model.demo {
                        DemoBanner()
                    }
                    if let notice = model.notice {
                        NoticeBanner(text: notice)
                    }
                    if let progress = model.refinding {
                        RefindingBanner(progress: progress)
                    }
                    if let problem = model.readProblem {
                        ReadProblemBanner(problem: problem) { showingSettings = true }
                    }
                    if let unit = model.unit {
                        TileOverview(unit: unit) { showingUnitSheet = true }
                        UpdatedFootnote()
                    } else if model.readProblem == nil, model.refinding == nil {
                        ProgressView("読み込んでいます…")
                            .padding(.top, 60)
                    }
                }
                // 中身が「読み込んでいます…」だけでも、画面の幅いっぱいに広げる（狭いと、背景の灰色が中央の細い帯になる）
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Color(.systemGroupedBackground))
            .refreshable { await model.refresh() }
            .navigationTitle(model.unitName)
            // 大きな見出しの分だけタイルを上に寄せる（系統 C までスクロールせずに見えるように）
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        draftName = model.names.unit
                        renaming = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel("ゾーンの名前を変える")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("設定")
                }
                // 快適エアリーが2台ある家では、見出しを押して切り替える（公式アプリのゾーンの切り替えに当たる）。1台なら、見出しはただの名前
                if model.canSwitchUnit {
                    ToolbarItem(placement: .principal) {
                        UnitSwitcher()
                    }
                }
            }
            .alert("ゾーンの名前", isPresented: $renaming) {
                TextField(AppModel.defaultUnitName, text: $draftName)
                Button("キャンセル", role: .cancel) {}
                Button("保存") { model.setUnitName(draftName) }
            } message: {
                Text("名前は快適エアリーから読み取れないので、この iPhone にだけ保存します。")
            }
            .sheet(isPresented: $showingUnitSheet) {
                UnitSheet()
                    .environment(model)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsScreen()
                    .environment(model)
            }
            .onChange(of: model.unit != nil, initial: true) {
                openSheetFromArgument()
            }
        }
    }

    /// 起動引数で頼まれた全体のシートを開く。エアリーを読めてから
    private func openSheetFromArgument() {
        guard !openedFromArgument, model.unit != nil,
              UserDefaults.standard.bool(forKey: DefaultsKey.openUnit) || UserDefaults.standard.bool(forKey: DefaultsKey.openTimer)
        else { return }
        openedFromArgument = true
        showingUnitSheet = true
    }
}

// MARK: - タイルの並び

/// 見出しに置く、快適エアリーの切り替え（2台以上を覚えているときだけ出す）。押すと、覚えているものの名前が並ぶ
private struct UnitSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Picker("表示する快適エアリー", selection: Binding(
                get: { model.identity?.settingsKey ?? "" },
                set: { key in
                    guard let unit = model.units.first(where: { $0.settingsKey == key }) else { return }
                    Task { await model.selectUnit(unit) }
                }
            )) {
                ForEach(model.units, id: \.settingsKey) { unit in
                    Text(model.unitName(of: unit)).tag(unit.settingsKey)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.unitName)
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("表示する快適エアリー")
        .accessibilityValue(model.unitName)
        .accessibilityHint("ほかの快適エアリーに切り替えます")
        .accessibilityIdentifier("unit-switcher")
    }
}

/// 全体と系統のタイル。系統が3つまでなら全体もタイルにし、4つ以上なら全体を上の帯にする
private struct TileOverview: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let unit: AiryUnit
    /// 全体のシートを開く
    let openUnit: () -> Void
    /// いちばん高いタイルの見出し（記号と名前）の高さ。系統の名前が2行になったら、ほかのタイルの見出しもこの高さにして、
    /// 運転状態の札や設定温度の −/+ の位置をタイルどうしでそろえる
    @State private var headerHeight: CGFloat?

    var body: some View {
        let channels = unit.channels
        let unitAsStrip = channels.count > 3
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        // 1列なら横に並ぶタイルが無いので、見出しはそろえない
        let alignedHeader = columns > 1 ? headerHeight : nil
        VStack(spacing: 12) {
            if unitAsStrip {
                unitButton { UnitStrip(unit: unit) }
            }
            TileGrid(columns: columns, spacing: 12) {
                if !unitAsStrip {
                    unitButton { UnitTile(unit: unit, headerHeight: alignedHeader) }
                }
                ForEach(channels) { channel in
                    ChannelTile(
                        channel: channel, poweredOff: unit.power == .off, resting: unit.isRestingBase(channel.index),
                        headerHeight: alignedHeader)
                }
            }
            .onPreferenceChange(TileHeaderHeightKey.self) { [$headerHeight] height in
                $headerHeight.wrappedValue = height > 0 ? height : nil
            }
        }
    }

    private func unitButton(@ViewBuilder _ label: () -> some View) -> some View {
        UnitTileButton(unit: unit, label: label(), action: openUnit)
    }
}

/// タイルを並べる。幅は列の数で等分する。2列以上なら、高さはいちばん高いタイルに合わせて全部同じ大きさにし、
/// 1列なら横に並ぶタイルが無いので、タイルごとの高さにする（低いタイルの中に空きを作らない）
///
/// `Grid` は行ごとにしか高さをそろえないので、全部のタイルをそろえるためにこれを使う
struct TileGrid: Layout {
    var columns: Int
    var spacing: CGFloat

    private var columnCount: Int { max(columns, 1) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = proposedWidth(proposal, subviews: subviews)
        let heights = rowHeights(width: width, subviews: subviews)
        return CGSize(width: width, height: heights.reduce(0, +) + CGFloat(heights.count - 1) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = tileWidth(bounds.width)
        var y = bounds.minY
        for (row, height) in rowHeights(width: bounds.width, subviews: subviews).enumerated() {
            for column in 0..<columnCount {
                let offset = row * columnCount + column
                guard offset < subviews.count else { break }
                subviews[offset].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing), y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: height)
                )
            }
            y += height + spacing
        }
    }

    /// 幅が決まっていなければ、いちばん広いタイルが収まる幅にする
    private func proposedWidth(_ proposal: ProposedViewSize, subviews: Subviews) -> CGFloat {
        if let width = proposal.width, width.isFinite {
            return width
        }
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return widest * CGFloat(columnCount) + spacing * CGFloat(columnCount - 1)
    }

    private func tileWidth(_ width: CGFloat) -> CGFloat {
        let count = CGFloat(columnCount)
        return max((width - spacing * (count - 1)) / count, 0)
    }

    /// 行ごとの高さ
    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        let proposal = ProposedViewSize(width: tileWidth(width), height: nil)
        let heights = subviews.map { $0.sizeThatFits(proposal).height }
        guard columnCount > 1 else { return heights }
        let rows = (subviews.count + columnCount - 1) / columnCount
        return Array(repeating: heights.max() ?? 0, count: rows)
    }
}

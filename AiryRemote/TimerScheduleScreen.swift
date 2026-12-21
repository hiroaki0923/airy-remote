import AiryKit
import SwiftUI

/// おすすめタイマーの時間帯。全体のシートから開く
///
/// 時間帯は、系統ごと、暖房と冷房・除湿ごとに別々（docs/airy-protocol.md §5）。公式アプリのタイマー設定と同じく、1台に1画面で、
/// 上に系統ごとの帯を並べて見比べられるようにし、押した系統を下で編集する（ユーザーの決定。2026-12-20）。
///
/// ふだんは時計（`ScheduleClock`）で動かし、30 分単位でぴったり合わせたいときは「時刻で細かく設定」でリスト（`ScheduleList`）に切り替える。
/// 選んでいる時間帯は、どちらでも同じ。
///
/// 変えたものは、「保存」を押すまで送らない（動かすたびに書かない）。いくつの系統と運転モードを変えても、1回で送る。
/// 保存できたら全体のシートに戻る。失敗したら、変えたものを残したまま文言を出す
struct TimerScheduleScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var mode: AiryTimerMode
    /// 編集している系統（0xF1 のグループの番号）。開いたときに決める
    @State private var channel: Int?
    /// まだ保存していない時間帯
    @State private var drafts: [AiryTimerTarget: AiryTimerSchedule] = [:]
    /// 時計のつまみとリストの時刻で動かす時間帯
    @State private var selection: AiryTimerSpan?
    /// 時計の代わりにリストを出しているか
    @State private var showsList = false
    @State private var confirmingDiscard = false

    init(mode: AiryTimerMode) {
        _mode = State(initialValue: mode)
    }

    private var saving: Bool { model.inFlight.contains(.timerSchedule) }
    private var channels: [AiryChannel] { model.unit?.channels ?? [] }

    /// 編集している系統の、いまの運転モードの宛先
    private var target: AiryTimerTarget? { channel.map { AiryTimerTarget(channel: $0, mode: mode) } }

    private func saved(_ target: AiryTimerTarget) -> AiryTimerSchedule? { model.unit?.timerTable.schedule(for: target) }

    /// 画面に出す時間帯。変えていれば、変えたもの
    private func shown(_ target: AiryTimerTarget) -> AiryTimerSchedule? { drafts[target] ?? saved(target) }

    /// 編集している系統の時間帯
    private var shown: AiryTimerSchedule? { target.flatMap(shown) }

    /// 編集する系統が決まっていなければ決める。おすすめタイマーが ON の系統を先に、無ければ時間帯を読めた初めの系統
    private func pickChannel() {
        guard channel == nil else { return }
        let readable = channels.filter { saved(AiryTimerTarget(channel: $0.index, mode: mode)) != nil }
        channel = (readable.first { $0.timer == .on } ?? readable.first)?.index
        selectFirst()
    }

    /// つまみがすぐ見えるように、初めの時間帯を選んでおく
    private func selectFirst() {
        selection = shown?.spans.first
    }

    /// 機器の値と違うものだけ（変えてから元に戻したものは入れない）
    private var changes: [AiryTimerTarget: AiryTimerSchedule] {
        drafts.filter { $0.value != saved($0.key) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("運転モード", selection: $mode) {
                    ForEach(AiryTimerMode.allCases, id: \.self) { Text($0.text).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("timer-mode")

                if let target, let shown {
                    channelRows
                    // 前に失敗して破棄したものの文言は、開き直したときに出さない
                    if let failure = model.failures[.timerSchedule], !changes.isEmpty {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    card(shown, target: target)
                    PresetButtons(mode: mode, schedule: shown) {
                        drafts[target] = $0
                        selectFirst()
                    }
                        .disabled(saving)
                    notes
                } else {
                    ContentUnavailableView(
                        "時間帯を読み込めません", systemImage: "clock.badge.questionmark",
                        description: Text("快適エアリーから、おすすめタイマーの時間帯を読み込めませんでした。")
                    )
                    .padding(.top, 40)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .onAppear(perform: pickChannel)
        // 開いたときにまだ読めていなければ、読めてから決める
        .onChange(of: channels.map(\.index), pickChannel)
        .onChange(of: mode, selectFirst)
        .onChange(of: channel, selectFirst)
        .navigationTitle("おすすめタイマー")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!changes.isEmpty)
        .interactiveDismissDisabled(!changes.isEmpty)
        .toolbar {
            if !changes.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("キャンセル") { confirmingDiscard = true }
                        .disabled(saving)
                        .confirmationDialog("保存していない変更があります", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                            Button("変更を破棄", role: .destructive) {
                                drafts = [:]
                                dismiss()
                            }
                            Button("編集を続ける", role: .cancel) {}
                        }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if saving {
                    ProgressView()
                        .accessibilityLabel("送っています")
                } else {
                    Button("保存", action: save)
                        .fontWeight(.semibold)
                        .disabled(changes.isEmpty)
                        .accessibilityIdentifier("save-timer")
                }
            }
        }
    }

    private func save() {
        let sent = changes
        let task = model.setTimerSchedules(sent)
        Task {
            await task.value
            // 失敗の文言が無くても、送れていないことがある（つなぎ直している間に押したなど）。機器の値が送ったものになってから閉じる
            guard sent.allSatisfy({ saved($0.key) == $0.value }) else { return }
            drafts = [:]
            dismiss()
        }
    }

    // MARK: - 部品

    /// 系統を選ぶ行。3系統の時間帯を帯で見比べられる（公式アプリのタイマー設定と同じ並び）
    private var channelRows: some View {
        VStack(spacing: 2) {
            ForEach(channels) { channel in
                ChannelRow(
                    channel: channel, name: model.channelName(channel.index) ?? channel.defaultName, mode: mode,
                    schedule: shown(AiryTimerTarget(channel: channel.index, mode: mode)),
                    isChanged: changes[AiryTimerTarget(channel: channel.index, mode: mode)] != nil,
                    isSelected: channel.index == self.channel
                ) {
                    withAnimation(.snappy) { self.channel = channel.index }
                }
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .disabled(saving)
    }

    private func card(_ shown: AiryTimerSchedule, target: AiryTimerTarget) -> some View {
        let schedule = Binding(get: { shown }, set: { drafts[target] = $0 })
        let canEdit = !saving
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(shown.name(for: mode))
                    .font(.headline)
                // 大きな文字で折り返すとき、「12:00–」と「14:00」に分かれないように、改行しない文字でつなぐ
                Text(shown.summary.replacingOccurrences(of: "–", with: "\u{2060}–\u{2060}"))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    // 時間帯の数で行数が変わっても、動かしている間に時計がずれないように、2 行分を空けておく
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(alignment: .topLeading) {
                        Text("\n").font(.subheadline).hidden()
                    }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("timer-summary")

            if showsList {
                ScheduleBar(schedule: shown, selection: selection, showsHours: true)
                ScheduleList(schedule: schedule, selection: $selection, isEditable: canEdit)
            } else {
                ScheduleClock(schedule: schedule, selection: $selection, isEditable: canEdit)
                    .frame(maxWidth: .infinity)
                legend
                    .frame(maxWidth: .infinity)
            }

            actions(schedule)
                .disabled(saving)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    /// 足す、消す、時計とリストの切り替え
    private func actions(_ schedule: Binding<AiryTimerSchedule>) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button {
                    guard let added = schedule.wrappedValue.spanToAdd(for: mode) else { return }
                    withAnimation(.snappy) {
                        schedule.wrappedValue = schedule.wrappedValue.setting(added.slots, on: true)
                        selection = added
                    }
                } label: {
                    Label("時間帯を追加", systemImage: "plus")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(schedule.wrappedValue.spanToAdd(for: mode) == nil)
                .accessibilityIdentifier("add-span")
                Spacer(minLength: 8)
                // リストでは、開いた行の中にある
                if !showsList {
                    Button(role: .destructive) {
                        guard let selection else { return }
                        schedule.wrappedValue = schedule.wrappedValue.replacing(selection, with: nil)
                        selectFirst()
                    } label: {
                        Label("削除", systemImage: "trash")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .tint(.red)
                    .disabled(selection == nil)
                    .accessibilityLabel(selection.map { "\($0.text) を削除" } ?? "削除")
                    .accessibilityIdentifier("delete-span")
                }
            }
            Divider()
            Button {
                withAnimation(.snappy) { showsList.toggle() }
            } label: {
                Label(showsList ? "時計に戻す" : "時刻で細かく設定", systemImage: showsList ? "clock" : "list.bullet")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("toggle-list")
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .padding(.bottom, -8)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            key("通常運転") { $0.fill(Color.green) }
            key("キープ") { $0.fill(Color(.tertiarySystemFill)) }
            HStack(spacing: 5) {
                Capsule()
                    .fill(Color.primary)
                    .frame(width: 2.5, height: 12)
                Text("いまの時刻")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        // 3つを1行に並べるので、入る大きさで止める
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityHidden(true)
    }

    private func key(_ text: String, @ViewBuilder _ swatch: (RoundedRectangle) -> some View) -> some View {
        HStack(spacing: 5) {
            swatch(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .frame(width: 12, height: 12)
            Text(text)
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !showsList {
                Text("灰色のところを押すと、そこに時間帯を追加できます。緑の帯は、両端のつまみで時刻を、真ん中で全体を動かせます。")
            }
            if let text = Self.usageText(
                channel: channels.first { $0.index == channel }.map { (model.channelName($0.index) ?? $0.defaultName, $0.timer) },
                mode: mode, running: model.unit?.mode.flatMap(AiryTimerMode.init)
            ) {
                Text(text)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    /// この時間帯がいつ使われるか。系統のおすすめタイマーが OFF のときと、いまの運転と違うモードの時間帯を見ているときは、いまは使われていないと言う
    static func usageText(channel: (name: String, timer: AiryToggle)?, mode: AiryTimerMode, running: AiryTimerMode?) -> String? {
        guard let channel else { return nil }
        // 「系統 B」のように英数字で終わる名前は、後ろを少し空ける（「系統 Bは」と詰まって見える）
        let name = channel.name.last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true ? "\(channel.name) " : channel.name
        guard channel.timer == .on else {
            return "\(name)はおすすめタイマーが OFF なので、この時間帯はいまは使われていません。系統のタイルで ON にすると、この時間帯で動きます。"
        }
        if let running, running != mode {
            return "いまの運転は\(running.text)です。\(name)は、\(mode.text)にしたときに、この時間帯で動きます。"
        }
        return "\(name)は、\(mode.text)のとき、この時間帯で動きます。"
    }
}

/// 系統1つの行: 記号、名前、生活パターンの名前、24 時間の帯。押すと、その系統を編集する
///
/// おすすめタイマーが OFF の系統は、時間帯が使われていないので、帯を灰色にして「タイマー OFF」と出す（編集はできる）
private struct ChannelRow: View {
    let channel: AiryChannel
    let name: String
    let mode: AiryTimerMode
    /// 読めなければ nil（0xF5 を返さない機器の系統 C など）。そのときは選べない
    let schedule: AiryTimerSchedule?
    /// まだ保存していない変更があるか
    let isChanged: Bool
    let isSelected: Bool
    let select: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var markSize: CGFloat = 28

    private var timerOn: Bool { channel.timer == .on }

    /// 右に出す言葉
    private var status: String {
        guard let schedule else { return "読み込めません" }
        if channel.timer == .off { return "タイマー OFF" }
        return schedule.name(for: mode)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: select) {
            HStack(spacing: 10) {
                Text(channel.label)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .frame(width: markSize, height: markSize)
                    .background(Circle().fill(isSelected ? Color.accentColor : Color(.tertiarySystemFill)))
                VStack(alignment: .leading, spacing: 5) {
                    // 名前が長いときと文字が大きいときは、名前を切らずに、右の言葉を下の行に回す
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            nameText.lineLimit(1)
                            Spacer(minLength: 0)
                            statusText
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            nameText.lineLimit(2)
                            statusText
                        }
                    }
                    if let schedule {
                        ScheduleBar(schedule: schedule, height: 10, tint: timerOn ? .green : Color(.systemGray3))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(shape.fill(isSelected ? Color.accentColor.opacity(0.08) : Color.clear))
            .overlay {
                if isSelected {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(schedule == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(spoken)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("この系統の時間帯を編集します")
        .accessibilityIdentifier("timer-channel-\(channel.label)")
    }

    private var nameText: some View {
        Text(name)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
    }

    private var statusText: some View {
        Text(isChanged ? "\(status)・未保存" : status)
            .font(.caption)
            .foregroundStyle(channel.timer == .off && schedule != nil ? Color.orange : Color.secondary)
            .lineLimit(1)
    }

    private var spoken: String {
        guard let schedule else { return "読み込めません" }
        return [
            channel.timer == .off ? "おすすめタイマー OFF" : nil,
            "\(schedule.name(for: mode))。\(schedule.summary)",
            isChanged ? "未保存" : nil,
        ].compactMap { $0 }.joined(separator: "。")
    }
}

/// 生活パターン（一日中型、夜型、朝夜型。公式アプリの呼び名）。いまの時間帯と同じものに印を付ける
private struct PresetButtons: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let mode: AiryTimerMode
    let schedule: AiryTimerSchedule
    let choose: (AiryTimerSchedule) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("生活パターン")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            // 大きな文字では、横に3つ並べると名前が切れる
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(AiryTimerPreset.allCases, id: \.self) { preset in
                    button(preset)
                }
            }
        }
    }

    private func button(_ preset: AiryTimerPreset) -> some View {
        let value = preset.schedule(for: mode)
        let selected = value == schedule
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            choose(value)
        } label: {
            VStack(spacing: 8) {
                Text(preset.text)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Color.primary)
                ScheduleBar(schedule: value, height: 8)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(shape.fill(Color(.secondarySystemGroupedBackground)))
            .overlay {
                if selected {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.text)
        .accessibilityValue(value.summary)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("preset-\(preset)")
    }
}

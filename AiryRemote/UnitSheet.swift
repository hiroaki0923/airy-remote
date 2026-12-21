import AiryKit
import SwiftUI

/// 全体のシート: 主電源、運転モード（除湿のときは弱・中・強）、おすすめタイマーの時間帯、系統ごとの人感連動、外気温、おでかけ。異常があれば、いちばん上に出す
///
/// どの操作も、送っている間は見出しか行にくるくるを出し（`InFlightIndicator`）、失敗したら行の下に文言を出す（`ControlFeedback`）
struct UnitSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// 開いているおすすめタイマーの時間帯
    @State private var path: [AiryTimerMode] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let unit = model.unit {
                    form(unit)
                } else {
                    ProgressView("読み込んでいます…")
                }
            }
            .navigationTitle("全体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .navigationDestination(for: AiryTimerMode.self) { TimerScheduleScreen(mode: $0) }
        }
        .onAppear { model.watchPeakCut(true) }
        .onDisappear { model.watchPeakCut(false) }
        .onAppear {
            if UserDefaults.standard.bool(forKey: DefaultsKey.openTimer), path.isEmpty {
                path = [model.unit?.mode.flatMap(AiryTimerMode.init) ?? .heating]
            }
        }
    }

    private func form(_ unit: AiryUnit) -> some View {
        Form {
            if unit.fault == true {
                Section {
                    Label("異常があります。壁のリモコンの表示を確かめてください。", systemImage: "exclamationmark.octagon.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { model.shown(.power, unit.power == .on) },
                    set: { model.setPower($0) }
                )) {
                    HStack(spacing: 8) {
                        Text("主電源")
                        InFlightIndicator(control: .power)
                    }
                }
                .disabled(unit.power == nil || model.inFlight.contains(.power))
                .accessibilityIdentifier("power")
                ControlFeedback(control: .power)
            }

            ModeSection(unit: unit)

            TimerSection(unit: unit)

            if let peakCut = unit.peakCut {
                Section {
                    LabeledContent("ピークカット", value: peakCut ? "ON" : "OFF")
                        .accessibilityIdentifier("peakCut")
                } footer: {
                    Text("おすすめタイマーを使っている系統を、昼間（お買い求め時の設定では 13〜16 時）止めて、電気代を抑えます。"
                         + "ON／OFF と時刻は、壁のリモコンで設定します。")
                }
            }

            MotionSensorSection(unit: unit)

            Section {
                LabeledContent("外気温", value: celsius(unit.outdoorTemperature))
            }

            Section {
                Toggle(isOn: Binding(
                    get: { model.shown(.away, unit.away == .on) },
                    set: { model.setAway($0) }
                )) {
                    HStack(spacing: 8) {
                        Text("おでかけ")
                        InFlightIndicator(control: .away)
                    }
                }
                .disabled(unit.away == nil || model.inFlight.contains(.away))
                .accessibilityIdentifier("away")
                ControlFeedback(control: .away)
            }
        }
    }
}

/// 運転モード。公式アプリと同じく暖房、冷房、除湿で、除湿のときは弱・中・強も選ぶ
private struct ModeSection: View {
    @Environment(AppModel.self) private var model
    let unit: AiryUnit

    private enum Kind: Hashable {
        case heating, cooling, dehumidify
    }

    private var shown: AiryModeSetting? { model.shown(.mode, unit.modeSetting) }

    private var kind: Kind? {
        switch shown {
        case .heating: .heating
        case .cooling: .cooling
        case .dehumidify: .dehumidify
        case nil: nil
        }
    }

    var body: some View {
        Section {
            Picker("運転モード", selection: Binding(
                get: { kind },
                set: { chosen in
                    switch chosen {
                    case .heating: model.setMode(.heating)
                    case .cooling: model.setMode(.cooling)
                    // 除湿の強さは、機器が持っている 0xB4 が弱・中・強のどれかならそれを、そうでなければ中にする
                    case .dehumidify:
                        let strength = unit.dehumidifyStrength.flatMap { AiryDehumidifyStrength.settable.contains($0) ? $0 : nil }
                        model.setMode(.dehumidify(strength ?? .medium))
                    case nil: break
                    }
                }
            )) {
                Text("暖房").tag(Kind?.some(.heating))
                Text("冷房").tag(Kind?.some(.cooling))
                Text("除湿").tag(Kind?.some(.dehumidify))
            }
            .pickerStyle(.segmented)
            .disabled(unit.mode == nil || model.inFlight.contains(.mode))
            .accessibilityIdentifier("mode")

            if case .dehumidify(let strength) = shown {
                HStack {
                    Text("除湿の強さ")
                    Spacer()
                    Picker("除湿の強さ", selection: Binding(
                        get: { strength },
                        set: { model.setMode(.dehumidify($0)) }
                    )) {
                        ForEach(AiryDehumidifyStrength.settable, id: \.self) { strength in
                            Text(strength.text).tag(strength)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 180)
                    .disabled(model.inFlight.contains(.mode))
                }
            }
            ControlFeedback(control: .mode)
        } header: {
            SectionHeader(title: "運転モード", control: .mode)
        } footer: {
            // 公式アプリの5つのどれでもない（自動、送風、ほかの湿度の除湿など）
            if shown == nil, unit.mode != nil {
                Text("いまの値は \(unit.modeText) です。")
            }
        }
    }
}

/// おすすめタイマーの時間帯。いまの運転モードのものを、系統ごとの帯で出し、押すと時間帯の画面を開く
private struct TimerSection: View {
    @Environment(AppModel.self) private var model
    let unit: AiryUnit

    /// 自動や送風のときは、どちらの時間帯とも言えないので、暖房から見せる
    private var mode: AiryTimerMode { unit.mode.flatMap(AiryTimerMode.init) ?? .heating }

    var body: some View {
        Section("おすすめタイマー") {
            NavigationLink(value: mode) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(mode.text)の時間帯")
                    let rows = rows
                    ForEach(rows, id: \.channel.index) { row in
                        HStack(spacing: 8) {
                            Text(row.channel.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 14)
                            // 目盛りは、いちばん下の帯にだけ付ける
                            ScheduleBar(
                                schedule: row.schedule, height: 8, tint: row.channel.timer == .on ? .green : Color(.systemGray3),
                                showsHours: row.channel.index == rows.last?.channel.index
                            )
                            // 目盛りの分だけ背が高い行でも、記号を帯の高さにそろえる
                            .alignmentGuide(VerticalAlignment.center) { $0[.top] + 4 }
                        }
                    }
                    if rows.isEmpty {
                        Text("読み込めません")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(mode.text)の時間帯")
                .accessibilityValue(rows.isEmpty ? "読み込めません" : rows.map(spoken).joined(separator: "。"))
            }
            .accessibilityIdentifier("timer-schedule")
        }
    }

    /// 時間帯を読めた系統
    private var rows: [(channel: AiryChannel, schedule: AiryTimerSchedule)] {
        unit.channels.compactMap { channel in
            unit.timerTable.schedule(for: AiryTimerTarget(channel: channel.index, mode: mode)).map { (channel, $0) }
        }
    }

    private func spoken(_ row: (channel: AiryChannel, schedule: AiryTimerSchedule)) -> String {
        let name = model.channelName(row.channel.index) ?? row.channel.defaultName
        return row.channel.timer == .on
            ? "\(name)は\(row.schedule.name(for: mode))"
            : "\(name)はおすすめタイマー OFF"
    }
}

/// 系統ごとの人感連動（0xF3）。めったに変えない設定なので、いつもの画面のタイルではなく、ここに置く
///
/// 読めなかった系統（0xF3 が短い、返さない）と、ON でも OFF でもない値の系統は出さない。1つも無ければ、セクションごと出さない。
/// 公式アプリ（iOS 版）と同じく、おすすめタイマーが OFF の系統とベースの系統では切り替えられない（薄く出して、わけを添える。
/// 公式アプリは、おすすめタイマーが OFF の系統と、ベースの系統の ON／OFF を薄くした。2026-12-21）
private struct MotionSensorSection: View {
    @Environment(AppModel.self) private var model
    let unit: AiryUnit

    private var rows: [(channel: AiryChannel, isOn: Bool)] {
        unit.channels.compactMap { channel in
            switch unit.motionSensor(of: channel.index) {
            case .on: (channel, true)
            case .off: (channel, false)
            case .unknown, nil: nil
            }
        }
    }

    /// 切り替えられないわけ。切り替えられるなら nil
    private func lock(of channel: AiryChannel) -> String? {
        if unit.isBase(channel.index) { return "ベースの系統" }
        if channel.timer != .on { return "おすすめタイマーが OFF" }
        return nil
    }

    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            Section {
                ForEach(rows, id: \.channel.index) { row in
                    let control = Control.motionSensor(row.channel.index)
                    let lock = lock(of: row.channel)
                    Toggle(isOn: Binding(
                        get: { model.shown(control, row.isOn) },
                        set: { model.setMotionSensor($0, of: row.channel.index) }
                    )) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.channelName(row.channel.index) ?? row.channel.defaultName)
                                if let lock {
                                    Text(lock)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            InFlightIndicator(control: control)
                        }
                    }
                    .disabled(lock != nil || model.inFlight.contains(control))
                    .accessibilityIdentifier("motion-sensor-\(row.channel.label)")
                    ControlFeedback(control: control)
                }
            } header: {
                Text("人感連動")
            } footer: {
                Text("ON にした系統は、おすすめタイマーで動いている間、人がいないとキープになります。おすすめタイマーが ON の系統で切り替えられます。")
            }
        }
    }
}

/// セクションの見出しと、送っている間のくるくる
private struct SectionHeader: View {
    let title: String
    let control: Control

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            InFlightIndicator(control: control)
        }
    }
}

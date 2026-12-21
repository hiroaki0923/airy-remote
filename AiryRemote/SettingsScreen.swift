import AiryKit
import SwiftUI

/// 設定: 接続先、更新のしかた（通知か定期の読み出しか）、名前、設定温度の範囲、主電源を入れた後の系統、診断情報、このアプリについて
struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingChange = false
    /// 起動引数 `-openDiagnostics YES` で「診断情報」まで開く
    @State private var showingDiagnostics = UserDefaults.standard.bool(forKey: DefaultsKey.openDiagnostics)

    /// 名前を付ける系統。まだ読めていなければ A、B、C
    private var channelIndices: [Int] {
        model.unit?.channels.map(\.index) ?? [0, 1, 2]
    }

    var body: some View {
        NavigationStack {
            Form {
                connectionSection
                updatesSection
                namesSection
                setpointSection
                powerSection
                Section {
                    NavigationLink("診断情報") { DiagnosticsScreen() }
                } header: {
                    Text("困ったとき")
                } footer: {
                    Text("表示や操作がおかしいときに、快適エアリーから読み込んだ値をまとめて、不具合の報告に添えられます。")
                }
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Disclaimer.heading).font(.headline)
                        Text(Disclaimer.body).font(.callout).foregroundStyle(.secondary)
                        Text("操作は快適エアリー本体に送られます。画面の表示は最後に読み込んだ内容で、壁のリモコンやほかのアプリで変えたことは、次に読み込むまで反映されません。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    LabeledContent("バージョン", value: DiagnosticsReport.appVersion)
                } header: {
                    Text("このアプリについて")
                }
            }
            .navigationDestination(isPresented: $showingDiagnostics) { DiagnosticsScreen() }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { dismiss() }
                }
            }
            .confirmationDialog("接続先を変えますか？", isPresented: $confirmingChange, titleVisibility: .visible) {
                Button("接続先を変える", role: .destructive) {
                    model.changeUnit()
                    dismiss()
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text(model.canSwitchUnit
                     ? "最初の画面に戻って、快適エアリーを探し直します。覚えている \(model.units.count) 台をどれも忘れます。付けた名前は残ります。"
                     : "最初の画面に戻って、快適エアリーを探し直します。付けた名前は残ります。")
            }
        }
    }

    // MARK: - 接続先

    @ViewBuilder
    private var connectionSection: some View {
        Section {
            if model.demo {
                LabeledContent("接続先", value: "デモ")
                Button("デモを終える") {
                    dismiss()
                    Task { await model.leaveDemo() }
                }
            } else if let identity = model.identity {
                if model.canSwitchUnit {
                    LabeledContent("表示している快適エアリー", value: model.unitName)
                }
                LabeledContent("IP アドレス", value: identity.host.description)
                LabeledContent("機器オブジェクト", value: "0x\(identity.eoj.description)")
                Button("接続先を変える") { confirmingChange = true }
            }
        } header: {
            Text("接続先")
        } footer: {
            if model.canSwitchUnit {
                Text("快適エアリーが \(model.units.count) 台見つかっています。最初の画面の上の名前を押すと、表示する快適エアリーを切り替えられます。"
                     + "名前と下の設定は、表示している 1 台のものです。")
            } else if model.canFindAgain {
                Text("快適エアリーの IP アドレスが変わっても、応答がなくなったときに家のネットワークの中を探して、つなぎ直します。")
            } else if !model.demo {
                Text("この快適エアリーは見分けるための番号を読み取れなかったので、IP アドレスが変わると自動ではつなぎ直せません。"
                     + "変わったときは、「接続先を変える」から探し直してください。")
            }
        }
    }

    // MARK: - 更新

    /// エアリーの側で変わったことを、いまどう拾っているか（通知が届いているか、定期の読み出しだけか）。表示だけで、切り替えは無い
    ///
    /// 通知が途絶えたことは、時間がたつだけで分かるので、ときどき見直す（`TimelineView`）。
    /// `Section` ごと包むと、見出しと説明が行として枠の中に入ってしまうので、行と説明をそれぞれ包む
    @ViewBuilder
    private var updatesSection: some View {
        if !model.demo {
            Section {
                TimelineView(.periodic(from: .now, by: Self.updateModeRecheck)) { context in
                    LabeledContent("壁のリモコンでの変更", value: model.updateMode(at: context.date).text)
                }
            } header: {
                Text("更新")
            } footer: {
                TimelineView(.periodic(from: .now, by: Self.updateModeRecheck)) { context in
                    Text(model.updateMode(at: context.date).explanation(pollSeconds: model.pollSeconds))
                }
            }
        }
    }

    private static let updateModeRecheck: TimeInterval = 10

    // MARK: - 名前

    private var namesSection: some View {
        Section {
            LabeledContent("ゾーン") {
                TextField(AppModel.defaultUnitName, text: Binding(
                    get: { model.names.unit },
                    set: { model.setUnitName($0) }
                ))
                .multilineTextAlignment(.trailing)
            }
            ForEach(channelIndices, id: \.self) { index in
                let label = AiryChannel.label(of: index)
                LabeledContent("系統 \(label)") {
                    TextField("系統 \(label)", text: Binding(
                        get: { model.names.channels[String(index)] ?? "" },
                        set: { model.setChannelName($0, for: index) }
                    ))
                    .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text("名前")
        } footer: {
            Text("名前は快適エアリーから読み取れないので、この iPhone にだけ保存します。壁のリモコンのふたの裏にあるラベルが参考になります。")
        }
    }

    // MARK: - 設定温度の範囲

    private var setpointSection: some View {
        let range = model.setpointRange
        return Section {
            Stepper(value: Binding(
                get: { range.lowerBound },
                set: { model.setSetpointRange(lower: $0, upper: range.upperBound) }
            ), in: AppModel.setpointLimits.lowerBound...(range.upperBound - 1)) {
                LabeledContent("下限", value: "\(range.lowerBound)℃")
            }
            Stepper(value: Binding(
                get: { range.upperBound },
                set: { model.setSetpointRange(lower: range.lowerBound, upper: $0) }
            ), in: (range.lowerBound + 1)...AppModel.setpointLimits.upperBound) {
                LabeledContent("上限", value: "\(range.upperBound)℃")
            }
            if range != AppModel.defaultSetpointRange {
                Button("既定（\(AppModel.defaultSetpointRange.lowerBound)〜\(AppModel.defaultSetpointRange.upperBound)℃）に戻す") {
                    model.setSetpointRange(
                        lower: AppModel.defaultSetpointRange.lowerBound, upper: AppModel.defaultSetpointRange.upperBound
                    )
                }
            }
        } header: {
            Text("設定温度の範囲")
        } footer: {
            Text("このアプリが送る設定温度の範囲です。快適エアリーが受け付ける範囲は確認できていないので、壁のリモコンで設定できる範囲に合わせてください。")
        }
    }

    // MARK: - 主電源

    /// 主電源を入れた後に、切る前に停止していた系統を停止に戻すか（CLAUDE.md「主電源」）
    private var powerSection: some View {
        Section {
            Toggle("入れた後に、停止していた系統を停止に戻す", isOn: Binding(
                get: { model.restoresChannelsAfterPowerOn },
                set: { model.setRestoresChannelsAfterPowerOn($0) }
            ))
            if model.restoresChannelsAfterPowerOn {
                Stepper(value: Binding(
                    get: { model.restoreDelaySeconds },
                    set: { model.setRestoreDelay(seconds: $0) }
                ), in: AppModel.restoreDelayLimits) {
                    LabeledContent("戻すまでの待ち時間", value: "\(model.restoreDelaySeconds) 秒")
                }
            }
        } header: {
            Text("主電源")
        } footer: {
            Text("このアプリから主電源を入れると、快適エアリーは、おすすめタイマーを使っていない系統を、止めてあっても通常運転にします"
                 + "（壁のリモコンで入れたときは、止めてあった系統は止まったままです）。"
                 + "ON にすると、このアプリで主電源を切る前に停止していた系統を、入れた後に停止に戻します。"
                 + "壁のリモコンなどで主電源を入れたときは戻しません。公式アプリには無い動きです。")
        }
    }
}

extension AiryChannel {
    /// グループの番号から系統の記号（A、B、C、D）。`AiryChannel.label` と同じ
    static func label(of index: Int) -> String {
        index < 26 ? String(Character(Unicode.Scalar(UInt8(0x41 + index)))) : "\(index + 1)"
    }
}

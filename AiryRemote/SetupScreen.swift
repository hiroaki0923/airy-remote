import AiryKit
import SwiftUI

/// 最初の画面。「エアリーを探す」で、この iPhone の Wi-Fi のサブネットをユニキャストで聞いて回る（CLAUDE.md「発見」）
///
/// マルチキャストでの検索はこの版ではしない（multicast entitlement が要り、この家のエアリーは応答しなかった）。
/// 探すのは、この iPhone のアドレスを含む /24 まで。それより広い範囲を使う家や、見つからないときのために、
/// IP アドレスを入れて確かめる欄を「詳しい設定」に置く。
/// 最初の「エアリーを探す」（か「つながるか確かめる」）が、ローカルネットワークの許可のダイアログを出す。アプリが前面にいるときに出したいので、ここで出す
struct SetupScreen: View {
    @Environment(AppModel.self) private var model
    @FocusState private var addressFocused: Bool
    /// 「詳しい設定」を開いているか。起動引数 `-openDetails YES` で開いておける
    @State private var showingDetails = UserDefaults.standard.bool(forKey: DefaultsKey.openDetails)
    /// 起動引数 `-startScan YES` の「エアリーを探す」を、一度だけ押す
    @State private var scannedFromArgument = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Text("家のネットワークにある快適エアリーを、iPhone から操作します。"
                         + "iPhone を家の Wi-Fi につないで、「快適エアリーを探す」を押してください。")
                        .font(.callout)
                }

                Section {
                    // この画面でまず押すボタンなので、塗りつぶして目立たせる（行の背景は消して、ボタンだけを見せる）。
                    // 見つかった後は、次に押すのは見つかったエアリーの行なので、枠だけの「もう一度探す」にする
                    // （押すと、見つかったものを消して探し直す）
                    Group {
                        if foundSomething {
                            scanButton.buttonStyle(.bordered)
                        } else {
                            scanButton.buttonStyle(.borderedProminent)
                        }
                    }
                    .controlSize(.large)
                    .disabled(model.scanning != nil || model.probing)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("scan")
                } footer: {
                    // 探している間と、結果を出している間は、結果のほうを読んでほしいので出さない
                    if model.scanning == nil, model.scanOutcome == nil {
                        Text("家のネットワークの中を探します（10 秒ほどかかります）。"
                             + "初めて探すときに、ローカルネットワークの使用を許可するか尋ねられます。「許可」を選んでください。")
                    }
                }

                if model.waitingForPermission {
                    PermissionSection()
                }

                if let progress = model.scanning, !model.waitingForPermission {
                    Section {
                        SweepProgressView(progress: progress, what: "探しています")
                    }
                }

                if !model.found.isEmpty {
                    FoundSection()
                }

                if let outcome = model.scanOutcome {
                    ScanOutcomeSection(outcome: outcome)
                }

                Section {
                    DisclosureGroup("IP アドレスを指定する", isExpanded: $showingDetails) {
                        TextField("IP アドレス（例: 192.168.x.x）", text: $model.address)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($addressFocused)
                            .onSubmit(probe)
                            .accessibilityLabel("快適エアリーの IP アドレス")
                            .accessibilityIdentifier("address")
                        Button(action: probe) {
                            HStack {
                                Text("つながるか確かめる")
                                Spacer()
                                if model.probing {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(model.probing || model.scanning != nil
                                  || model.address.trimmingCharacters(in: .whitespaces).isEmpty)
                        if model.probing {
                            Text(model.waitingForPermission
                                 ? "ローカルネットワークの許可を待っています…"
                                 : model.retrying
                                 ? "応答がないので、もう一度確かめています。ローカルネットワークの使用を許可するか尋ねられたら、「許可」を選んでください。"
                                 : "確かめています…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    if showingDetails {
                        Text("「快適エアリーを探す」で見つからないときは、快適エアリーの IP アドレスを入力してつなげます。"
                             + "IP アドレスは、ルーターの管理画面（接続している機器の一覧）などで確かめられます。")
                    }
                }

                if showingDetails, let outcome = model.probeOutcome {
                    ProbeOutcomeSection(outcome: outcome)
                }

                Section {
                    Button("デモで試す") {
                        Task { await model.enterDemo() }
                    }
                    .disabled(model.probing)
                } footer: {
                    Text("快適エアリーがなくても、画面と操作を試せます。アプリの中だけで動き、家の機器には何も送りません。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Disclaimer.heading).font(.subheadline.weight(.semibold))
                        Text(Disclaimer.body).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("AiryRemote")
            .task {
                guard !scannedFromArgument, UserDefaults.standard.bool(forKey: DefaultsKey.startScan) else { return }
                scannedFromArgument = true
                scan()
            }
            // 結果はボタンの下に出るが、VoiceOver の読む位置は押したボタンに残っているので、読み上げる
            .onChange(of: model.scanOutcome) { _, outcome in
                if let outcome {
                    AccessibilityNotification.Announcement(outcome.headline).post()
                }
            }
        }
    }

    private var scanButton: some View {
        Button(action: scan) {
            HStack(spacing: 8) {
                if model.scanning != nil {
                    // 探している間は、塗りつぶしたボタン（`scanOutcome` は nil）
                    ProgressView()
                        .tint(.white)
                }
                Text(scanTitle)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity, minHeight: 34)
        }
    }

    /// 探し終えて、エアリーが見つかったところか
    private var foundSomething: Bool {
        if case .found = model.scanOutcome { true } else { false }
    }

    /// 一度探した後は「もう一度探す」にする（見つからなかったときは、結果の説明を読んだ後に押すボタンを、別に置かない）
    private var scanTitle: String {
        if model.scanning != nil { return "探しています…" }
        return model.scanOutcome == nil ? "快適エアリーを探す" : "もう一度探す"
    }

    private func scan() {
        addressFocused = false
        model.startScan()
    }

    private func probe() {
        addressFocused = false
        Task { await model.probe() }
    }
}

/// ローカルネットワークの許可を待っているところ（「エアリーを探す」と「つながるか確かめる」は、許可されてから送る。`AppModel.waitingForPermission`）
///
/// 「許可しない」を選んだ後も同じように待つ（どちらかは見分けられない）。そのときは「設定」アプリで ON にしてもらう
private struct PermissionSection: View {
    var body: some View {
        Section {
            Label("ローカルネットワークの許可を待っています", systemImage: "lock.shield")
                .foregroundStyle(.orange)
            Text("ローカルネットワークの使用を許可するか尋ねられたら、「許可」を選んでください。"
                 + "「許可しない」を選んだときは、「設定」アプリで、AiryRemote の「ローカルネットワーク」をオンにしてください。")
                .font(.callout)
            OpenSettingsButton()
        }
    }
}

/// 聞いて回っている途中経過: どの範囲を、いくつ聞き終えたか
struct SweepProgressView: View {
    let progress: SweepProgress
    /// 「探しています」など
    let what: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
            Text("\(progress.subnetText) を\(what)（\(progress.done) / \(progress.total)）")
                .monospacedDigit()
            if progress.retrying {
                Text("見つからないので、もう一度探しています。ローカルネットワークの使用を許可するか尋ねられたら、「許可」を選んでください。")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// 見つかったエアリー。1台なら「このエアリーを使う」、何台もあれば IP アドレスとインスタンス番号で、先に表示するものを選んでもらう
/// （選ばなかったものも覚えて、後から切り替えられる。`AppModel.use`）。
/// 探している間も、見つかるたびに並べる（0x83 と 0x8D は出さない）
private struct FoundSection: View {
    @Environment(AppModel.self) private var model

    /// 探し終えて、見つかったと出すところか（探している途中や、途中でやめたときは、見出しに「見つかったエアリー」とだけ出す）
    private var finished: Bool {
        if case .found = model.scanOutcome { true } else { false }
    }

    var body: some View {
        let single = model.found.count == 1
        Section {
            if finished {
                Label(ScanOutcome.found(model.found.count).headline, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if !single {
                    Text("先に表示する快適エアリーを選んでください。ほかの快適エアリーには、あとで画面の上の名前を押して切り替えられます。"
                         + "IP アドレスで見分けます。どれか分からないときは、ルーターの管理画面（接続している機器の一覧）で確かめてください。")
                        .font(.callout)
                }
            }
            ForEach(model.found, id: \.self) { identity in
                Button {
                    Task { await model.use(identity) }
                } label: {
                    FoundAiryRow(identity: identity, single: single)
                }
                .accessibilityIdentifier("use-airy")
            }
        } header: {
            if !finished {
                Text("見つかった快適エアリー")
            }
        }
    }
}

/// 見つかったエアリー1台の行。押すと、そのエアリーを使う
private struct FoundAiryRow: View {
    let identity: AiryIdentity
    /// 見つかったのがこの1台だけか
    let single: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(single ? "この快適エアリーを使う" : identity.host.description)
                    .font(.body.weight(.semibold))
                // ボタンの中の .secondary は色付きになるので、灰色を名指しする
                Text(single ? "\(identity.host) ・ \(object)" : object)
                    .font(.footnote)
                    .foregroundStyle(Color(.secondaryLabel))
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("この快適エアリーを使います")
    }

    /// インスタンス番号（1つのアドレスに何台もいるときに見分ける）。クラス（0x013001）はどれも同じなので出さない
    private var object: String {
        "インスタンス \(identity.eoj.instance)"
    }
}

/// 探した結果（見つかったとき以外）。見つからなかったときは、確かめることを並べる。探し直すのは、上の「もう一度探す」
private struct ScanOutcomeSection: View {
    let outcome: ScanOutcome

    var body: some View {
        switch outcome {
        case .found:
            EmptyView()  // `FoundSection` が出す

        case .nothing(let answered):
            Section {
                Label(outcome.headline, systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 8) {
                    if answered > 0 {
                        Text("ECHONET Lite 対応の機器が \(answered) 台見つかりましたが、快適エアリーではありませんでした。")
                    }
                    Text("次のことを確かめてください。")
                    Hint("iPhone が家の Wi-Fi につながっているか。ゲスト用の Wi-Fi やモバイル通信では見つかりません")
                    Hint("「設定」アプリで、AiryRemote の「ローカルネットワーク」がオンになっているか")
                    Hint("壁のリモコンのユーザー設定 No.26（HEMS 経由での操作）が ON になっているか")
                    Hint("それでも見つからないときは、快適エアリーの IP アドレスを調べて、"
                         + "下の「IP アドレスを指定する」から入力してください")
                }
                .font(.subheadline)
                OpenSettingsButton()
            }

        case .noWiFi:
            Section {
                Label(outcome.headline, systemImage: "wifi.slash")
                    .foregroundStyle(.red)
                Text("iPhone を家の Wi-Fi につないでから、もう一度探してください。")
                    .font(.callout)
            }

        case .sendFailed:
            Section {
                Label(outcome.headline, systemImage: "lock.shield")
                    .foregroundStyle(.red)
                Text("ローカルネットワークの使用が許可されていないか、Wi-Fi につながっていない可能性があります。"
                     + "「設定」アプリで、AiryRemote の「ローカルネットワーク」をオンにしてください。")
                    .font(.callout)
                OpenSettingsButton()
            }

        case .interrupted:
            Section {
                Label(outcome.headline, systemImage: "arrow.clockwise.circle.fill")
                    .foregroundStyle(.orange)
            }

        case .failed(let message):
            Section {
                Label(outcome.headline, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
            }
        }
    }
}

extension ScanOutcome {
    /// 結果の見出し（VoiceOver でも読み上げる）
    var headline: String {
        switch self {
        case .found(let count): count == 1 ? "快適エアリーが見つかりました" : "快適エアリーが \(count) 台見つかりました"
        case .nothing: "快適エアリーが見つかりませんでした"
        case .noWiFi: "Wi-Fi につながっていません"
        case .sendFailed: "送信できませんでした"
        case .interrupted: "探している途中でアプリを離れたので、中断しました"
        case .failed: "探せませんでした"
        }
    }
}

/// 確かめた結果。見つからなかったときは、確かめることを並べる
private struct ProbeOutcomeSection: View {
    @Environment(AppModel.self) private var model
    let outcome: ProbeOutcome

    var body: some View {
        switch outcome {
        case .found(let identities):
            Section {
                Label("快適エアリーが見つかりました", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                ForEach(identities, id: \.self) { identity in
                    Button {
                        Task { await model.use(identity) }
                    } label: {
                        FoundAiryRow(identity: identity, single: identities.count == 1)
                    }
                    .accessibilityIdentifier("use-airy")
                }
            }

        case .noResponse:
            Section {
                Label("応答がありません", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 8) {
                    Text("次のことを確かめてください。")
                    Hint("「設定」アプリで、AiryRemote の「ローカルネットワーク」がオンになっているか")
                    Hint("iPhone が家の Wi-Fi につながっているか")
                    Hint("IP アドレスが合っているか")
                    Hint("壁のリモコンのユーザー設定 No.26（HEMS 経由での操作）が ON になっているか")
                }
                .font(.callout)
                OpenSettingsButton()
            }

        case .notAnAiry:
            Section {
                Label("快適エアリーではありません", systemImage: "questionmark.circle.fill")
                    .foregroundStyle(.orange)
                Text("このアドレスの機器は応答しましたが、快適エアリーではありませんでした。家にある、ほかのエアコンなどのアドレスかもしれません。")
                    .font(.callout)
            }

        case .sendFailed(let message):
            Section {
                Label("送信できませんでした", systemImage: "lock.shield")
                    .foregroundStyle(.red)
                Text("ローカルネットワークの使用が許可されていないか、Wi-Fi につながっていない可能性があります。「設定」アプリで、AiryRemote の「ローカルネットワーク」をオンにしてください。")
                    .font(.callout)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                OpenSettingsButton()
            }

        case .interrupted:
            Section {
                Label("確かめている途中でアプリを離れたので、中断しました", systemImage: "arrow.clockwise.circle.fill")
                    .foregroundStyle(.orange)
                Text("もう一度「つながるか確かめる」を押してください。")
                    .font(.callout)
            }

        case .invalidAddress:
            Section {
                Label("IP アドレスは、192.168.x.x のような形で入力してください", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }

        case .failed(let message):
            Section {
                Label("確かめられませんでした", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
            }
        }
    }
}

/// 箇条書きの1行
private struct Hint: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("・")
                .accessibilityHidden(true)
            Text(text)
        }
    }
}

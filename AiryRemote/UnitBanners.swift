import AiryKit
import SwiftUI

// `UnitScreen` の上に出す帯（デモ、知らせ、探し直し、読めないとき）と、下の「更新」の注記

/// デモを表示していることと、終えるボタン
struct DemoBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "theatermasks")
                .accessibilityHidden(true)
            Text("デモを表示しています")
            Spacer()
            Button("終了") {
                Task { await model.leaveDemo() }
            }
            .fontWeight(.semibold)
        }
        .font(.footnote)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.15)))
    }
}

/// 少しのあいだ出す知らせ（IP アドレスが変わったエアリーにつなぎ直した、など）。閉じるか、しばらくすると消える
struct NoticeBanner: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .accessibilityHidden(true)
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("知らせを閉じる")
        }
        .font(.footnote)
        .padding(.leading, 12)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.15)))
        .task(id: text) {
            // 読み上げてから、しばらくして消す
            AccessibilityNotification.Announcement(text).post()
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled, model.notice == text {
                model.dismissNotice()
            }
        }
    }
}

/// 保存したエアリーが応答しないので、IP アドレスが変わっていないかを同じ Wi-Fi の中で探しているところ
struct RefindingBanner: View {
    let progress: SweepProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("快適エアリーから応答がないので、IP アドレスが変わっていないか探しています", systemImage: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
            SweepProgressView(progress: progress, what: "探しています")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
    }
}

/// 読み出しがうまくいかなかったこと。前に読めた値があれば、その下に残す
struct ReadProblemBanner: View {
    @Environment(AppModel.self) private var model
    let problem: ReadProblem
    /// このアプリの設定画面（接続先）を開く
    let showSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch problem {
            case .noResponse:
                Label("快適エアリーから応答がありません", systemImage: "wifi.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                switch model.refindOutcome {
                case .notFound?:
                    Text("IP アドレスが変わっていないか、家のネットワークの中も探しましたが、見つかりませんでした。")
                        .font(.footnote)
                case .notOnTheSameNetwork?:
                    Text("iPhone が家の Wi-Fi につながっていないようです。")
                        .font(.footnote)
                case nil:
                    EmptyView()
                }
                Text(model.canFindAgain
                     ? "iPhone が家の Wi-Fi につながっているか、ローカルネットワークの使用が許可されているか、"
                        + "壁のリモコンのユーザー設定 No.26（HEMS 経由での操作）が ON かを確かめてください。"
                     : "iPhone が家の Wi-Fi につながっているか、ローカルネットワークの使用が許可されているか、"
                        + "快適エアリーの IP アドレスが変わっていないか、壁のリモコンのユーザー設定 No.26（HEMS 経由での操作）が ON かを確かめてください。")
                    .font(.footnote)
            case .sendFailed(let message):
                Label("送信できませんでした", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                Text("ローカルネットワークの使用が許可されていないか、Wi-Fi につながっていない可能性があります。（\(message)）")
                    .font(.footnote)
            case .localNetworkBlocked:
                Label("ローカルネットワークの使用が許可されていません", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                Text("快適エアリーと通信するには、この許可が必要です。尋ねられたら「許可」を選ぶか、"
                     + "「設定」アプリで、AiryRemote の「ローカルネットワーク」をオンにしてください。許可されたら、すぐに読み込みます。")
                    .font(.footnote)
            case .other(let message):
                Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.footnote)
            }
            // 文字が大きくて1行に入らなければ、縦に並べる。ボタンは高さ 44pt なので、その上下の空きが間になる
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { buttons }
                VStack(alignment: .leading, spacing: 0) { buttons }
            }
            .buttonStyle(BannerButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 下はボタンの押せるところ（44pt）の空きがあるので、詰める
        .padding([.horizontal, .top], 12)
        .padding(.bottom, 2)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.red.opacity(0.12)))
    }

    @ViewBuilder
    private var buttons: some View {
        if problem == .noResponse, model.canFindAgain {
            // 保存したアドレスを読み直し、応答が無ければ同じ Wi-Fi の中を探す（前面にいる間の1回を使っていても探す）
            Button("探し直す") {
                Task { await model.findAgain() }
            }
            .disabled(model.refreshing)
        } else {
            Button("もう一度読み込む") {
                Task { await model.refresh() }
            }
            .disabled(model.refreshing)
        }
        if problem.settingsAppMayHelp {
            OpenSettingsButton()
        }
        if problem == .noResponse, !model.demo {
            // 「設定を開く」（「設定」アプリ）と取り違えないよう、このアプリの設定で何をするかを言う
            Button("接続先を確かめる", action: showSettings)
                .accessibilityHint("このアプリの設定で、接続先の IP アドレスを確かめます")
        }
    }
}

/// 帯の中のボタン。本文と見分けられるよう色（tint）で出し、押せるところは高さ 44pt にする
///
/// 帯の文字の色を `.primary` にそろえると、ボタンまで本文と同じ黒になって押せるように見えないので、色はボタンにだけ付ける
private struct BannerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BannerButton(configuration: configuration)
    }

    /// `isEnabled` は ButtonStyle では読めないことがあるので、View の中で読む
    private struct BannerButton: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: ButtonStyleConfiguration

        var body: some View {
            configuration.label
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .opacity(configuration.isPressed ? 0.5 : 1)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }
}

/// 最後に読めた時刻
struct UpdatedFootnote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            if model.refreshing {
                ProgressView().controlSize(.mini)
            }
            if let updated = model.lastUpdated {
                Text("最終更新 \(updated.formatted(date: .omitted, time: .standard))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }
}

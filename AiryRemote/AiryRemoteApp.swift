import SwiftUI

@main
struct AiryRemoteApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            if Self.hostingUnitTests {
                // テストはそれぞれ自分のモデルを作る。アプリのモデルは動かさない（保存してあるエアリーにつないでしまう）
                Color.clear
            } else {
                RootView()
                    .environment(model)
            }
        }
    }

    /// `AiryRemoteTests` を動かすためだけに起動されたか。XCTest がこの環境変数を入れる
    static let hostingUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.showingUnit {
                UnitScreen()
            } else {
                SetupScreen()
            }
        }
        .task { await model.start() }
        // 前面にいる間だけ読み出す。起動したときの最初の状態からも見る
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: model.becameInactive()
            }
        }
    }
}

/// 「設定」アプリの、このアプリのページを開く。ローカルネットワークの許可はそこで切り替える
struct OpenSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("設定を開く") {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        }
    }
}

/// 送っている間の表示と、失敗したときの文言。どちらでもなければ何も出さない
struct ControlFeedback: View {
    @Environment(AppModel.self) private var model
    let control: Control

    var body: some View {
        if let failure = model.failures[control] {
            Label(failure, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}

/// 送っている間だけ出す、小さなくるくる
struct InFlightIndicator: View {
    @Environment(AppModel.self) private var model
    let control: Control

    var body: some View {
        if model.inFlight.contains(control) {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("送っています")
        }
    }
}

/// 「非公式アプリです」の説明。最初の画面と設定画面で同じ文を使う
enum Disclaimer {
    static let heading = "非公式アプリです"
    static let body = "AiryRemote は、セキスイハイムの全館空調「快適エアリー」を家のネットワークから操作するために、"
        + "個人が作った非公式のアプリです。積水化学工業株式会社およびそのグループ会社とは関係がなく、"
        + "公式アプリ「快適エアリーホームリモコン」ではありません。"
}

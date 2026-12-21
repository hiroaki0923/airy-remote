import AiryKit
import EchonetLiteKit
import Foundation

// `AppModel` が画面に渡す値の型（名前、操作の宛先、探した・確かめた・探し直した結果、更新のしかた、読めないわけ）

/// ゾーン（エアリー1台）と系統に、利用者が付けた名前。機器からは取れない
struct UnitNames: Codable, Equatable {
    var unit = ""
    /// キーは系統の番号（0、1、2 が A、B、C）を文字列にしたもの
    var channels: [String: String] = [:]
}

/// 画面の操作1つ。操作ごとに、送っている間の表示と、失敗したときの文言を持つ
enum Control: Hashable {
    case power
    case mode
    case away
    /// おすすめタイマーの時間帯（0xF4、0xF5）
    case timerSchedule
    /// 系統の人感連動（0xF3）
    case motionSensor(Int)
    case channel(Int, ChannelControl)
}

enum ChannelControl: Hashable {
    case operation
    case setpoint
    case fan
    case timer
}

extension AiryChannelCommand {
    var control: ChannelControl {
        switch self {
        case .operation: .operation
        case .setpoint: .setpoint
        case .fan: .fan
        case .timer: .timer
        }
    }

    /// 送っている間、画面に先に出しておく値
    var requestedValue: AnyHashable {
        switch self {
        case .operation(let on): on
        case .setpoint(let celsius): celsius
        case .fan(let fan): fan
        case .timer(let on): on
        }
    }
}

/// IP アドレスを入れて確かめた結果
enum ProbeOutcome: Equatable {
    /// 快適エアリーが見つかった（1つのノードに複数いることもありうるので、並べる）
    case found([AiryIdentity])
    /// IPv4 アドレスの形ではない。何も送っていない
    case invalidAddress
    /// 応答が無い（1回確かめ直した後）
    case noResponse
    /// 応答はあったが、快適エアリーではない
    case notAnAiry
    /// 送れなかった。ローカルネットワークの許可が無いときもこれになりうる（許可の状態を問い合わせる API は無い）
    case sendFailed(String)
    /// 確かめている途中でバックグラウンドに入り、ソケットを閉じた。結果は分からない
    case interrupted
    case failed(String)
}

/// サブネットを聞いて回っている途中経過（「エアリーを探す」と、IP アドレスが変わったエアリーを探し直すとき）
struct SweepProgress: Equatable {
    /// 聞いて回っている範囲（`192.0.2.0/24`）
    var subnets: [IPv4Subnet]
    /// 聞き終えたアドレスの数
    var done = 0
    /// 聞くアドレスの数
    var total: Int
    /// このプロセスで最初に探して見つからず、少し待ってからもう一度探している
    var retrying = false

    /// 画面に出す範囲。いくつもあれば「、」でつなぐ
    var subnetText: String { subnets.map(\.description).joined(separator: "、") }
}

/// 「エアリーを探す」の結果
enum ScanOutcome: Equatable {
    /// 快適エアリーが見つかった（台数）。どれかは `AppModel.found`
    case found(Int)
    /// 聞いて回ったが、快適エアリーはいなかった（1回探し直した後）。`answered` は、ECHONET Lite で応答した、エアリーではない機器の数
    case nothing(answered: Int)
    /// 聞いて回る範囲が無い（Wi-Fi につながっていない）。何も送っていない
    case noWiFi
    /// どのアドレスにも送れなかった（1回探し直した後）。ローカルネットワークの許可が無いときもこれになりうる
    case sendFailed
    /// 探している途中でバックグラウンドに入り、ソケットを閉じた
    case interrupted
    /// 通信の準備ができなかった（bind の失敗など）
    case failed(String)
}

/// 保存したエアリーが応答せず、同じ Wi-Fi の中を探し直した結果（見つかったときは、つなぎ直して `AppModel.notice` で知らせる）
enum RefindOutcome: Equatable {
    /// 同じ Wi-Fi の中を探したが、見つからなかった
    case notFound
    /// 保存したアドレスのネットワークにつながっていないので、探していない
    case notOnTheSameNetwork
}

/// エアリーの側で変わったこと（壁のリモコンでの操作など）を、どう拾っているか。設定画面に出す
///
/// どれであっても、定期の読み出しは続ける。通知（状変アナウンスの INF）はマルチキャストで届くので、
/// 家のネットワークの設定（querier のいない IGMP snooping など）によっては届かない。通知が無くても動くようにしておく。
/// 室温（0xFA）のように、通知されない値もある
enum UpdateMode: Equatable {
    /// 定期の読み出しだけ（通知を受ける設定でない、またはデモ）
    case polling
    /// 通知を受ける設定だが、224.0.23.0 に join できなかった。定期の読み出しだけで動いている
    case couldNotJoin
    /// join したが、通知がまだ届いていないか、しばらく届いていない。定期の読み出しだけで動いている
    case waiting
    /// 通知が届いている（最後に届いた時刻）。定期の読み出しも続けている
    case announced(Date)
}

/// 定期の読み出しがうまくいかなかった理由
enum ReadProblem: Equatable {
    case noResponse
    case sendFailed(String)
    /// 応答が無いか送れず、ローカルネットワークの許可に止められていると分かった（`LANAccess.blocked`）。許可されたらすぐ読み直す
    case localNetworkBlocked
    case other(String)

    /// 許可に止められているせいかもしれないもの（応答が無い、送れない）
    var mayBeThePermission: Bool {
        switch self {
        case .noResponse, .sendFailed: true
        case .localNetworkBlocked, .other: false
        }
    }

    /// 「設定」アプリ（このアプリのローカルネットワークの許可）で直るかもしれないもの。帯に「設定を開く」を出すかを決める
    ///
    /// `.other` は、3610 をほかのアプリが使っている（`AppModel.portInUseMessage`）など、許可とは関係のない理由なので出さない
    /// （最初の画面の `.failed` と同じ）。出すと、直らない画面に案内してしまう
    var settingsAppMayHelp: Bool {
        switch self {
        case .noResponse, .sendFailed, .localNetworkBlocked: true
        case .other: false
        }
    }
}

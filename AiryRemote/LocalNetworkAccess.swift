import EchonetLiteKit
import Foundation
import Network

/// ローカルネットワークの許可が、いまこのアプリを LAN に通しているか（1回見た結果）
///
/// 許可の状態を問い合わせる API は無い。このアプリの UDP（BSD ソケット）は、許可を尋ねるダイアログを出している間の送信を、
/// 断られたのか届かなかったのか分からない形で失う。そのままだと、最初の「エアリーを探す」がダイアログの裏で空振りする
/// （BD Bridge で起きた）。Network フレームワークの接続なら、許可に止められていることを path が
/// `.localNetworkDenied` として言い、許可されたら path が通る（TN3179）。そこで、LAN の相手に TCP の接続を1つ作り、
/// その path だけを見る（`LANAccessProbe`。BD Bridge の `LocalNetwork.access(probing:)` と同じ）
enum LANAccess: Sendable, Equatable {
    /// 通れる（相手が答えたか、接続を断ったか、path が通っている）
    case allowed
    /// ローカルネットワークの許可に止められている。ダイアログにまだ答えていないときも、「許可しない」を選んだときも。
    /// どちらかは文書化されていないので見分けない
    case blocked
    /// 許可とは関係なく通れない（Wi-Fi が無い、など）
    case unavailable
}

/// `LANAccess` を1回見る。向ける相手には、この端末のサブネットの誰か（`LocalNetwork.neighbour(on:)`、ふつうはルーター）を使う。
/// 送るのは、その相手の TCP 9 番（discard。家の LAN で待ち受けているものは無いはず）への接続の試み1つだけで、
/// path を読んだら（遅くとも `limit` で）閉じる。相手が答えるかは問わない。
///
/// アプリの外に出る唯一の TCP なので、テストとデモのネットワーク（`DemoNetwork`）は `Surroundings.lanAccess` を偽物に差し替え、これを使わない
enum LANAccessProbe {
    static func look(at host: IPv4Host, within limit: Duration = .seconds(2)) async -> LANAccess? {
        let probe = AccessProbe(host: host.description, lifetime: limit)
        defer { probe.stop() }
        for await verdict in probe.verdicts {
            return verdict
        }
        return nil
    }

    /// path が言うこと。まだ何も言っていなければ nil。`ended`（接続が失敗して終わった）なら、path の無いことそのものが答え
    ///
    /// path が通っていれば、接続がどうなっても通れる（ルーターが 9 番を断っても、LAN から答えたことに変わりはない）
    static func verdict(status: NWPath.Status?, reason: NWPath.UnsatisfiedReason?, ended: Bool) -> LANAccess? {
        switch status {
        case .satisfied?:
            return .allowed
        case .unsatisfied?:
            return reason == .localNetworkDenied ? .blocked : .unavailable
        default:
            // まだ評価していないか、オンデマンドの VPN などを待っている
            return ended ? .unavailable : nil
        }
    }
}

/// 相手への TCP の接続1つ。path が言うことを見て、遅くとも `lifetime` で閉じる。
/// `verdicts` は言うことが変わるたびに流し、接続が閉じたら終わる
private final class AccessProbe: Sendable {
    let verdicts: AsyncStream<LANAccess>
    private let connection: NWConnection

    init(host: String, port: UInt16 = 9, lifetime: Duration) {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 9, using: .tcp)
        self.connection = connection
        let (verdicts, continuation) = AsyncStream.makeStream(of: LANAccess.self)
        self.verdicts = verdicts

        // どちらのハンドラもこのキューの上で呼ばれるので、最後に言ったことをここに持ってよい
        let queue = DispatchQueue(label: "AiryRemote.LANAccessProbe")
        let last = LastVerdict()
        let report: @Sendable (LANAccess?) -> Void = { verdict in
            guard let verdict, verdict != last.value else { return }
            last.value = verdict
            continuation.yield(verdict)
        }
        connection.pathUpdateHandler = { path in
            report(LANAccessProbe.verdict(status: path.status, reason: path.unsatisfiedReason, ended: false))
        }
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .ready:
                report(.allowed)
            case .preparing, .waiting, .failed:
                // 最初の path は、準備を始める前に path のハンドラに届く。OS の版によってどちらが先かが違うので、ここでも読む
                var ended = false
                if case .failed = state { ended = true }
                let path = connection?.currentPath
                report(LANAccessProbe.verdict(status: path?.status, reason: path?.unsatisfiedReason, ended: ended))
            case .cancelled:
                continuation.finish()
            default:
                break
            }
        }
        // 受け取る側が先にやめた（取り消された）ら、接続も閉じる
        continuation.onTermination = { _ in connection.cancel() }
        let (seconds, attoseconds) = lifetime.components
        queue.asyncAfter(deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18) {
            connection.cancel()
        }
        connection.start(queue: queue)
    }

    func stop() {
        connection.cancel()
    }
}

/// 最後に言ったこと（変わったときだけ流すため）。接続のキューの上でしか触らない
private final class LastVerdict: @unchecked Sendable {
    var value: LANAccess?
}

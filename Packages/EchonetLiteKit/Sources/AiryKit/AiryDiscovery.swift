import EchonetLiteKit

/// 聞いて回っている途中経過
public struct AiryScanProgress: Sendable, Equatable {
    /// 聞き終えたアドレスの数（応答、無応答、送れなかった、のどれでも）
    public var done: Int
    /// 聞くアドレスの数
    public var total: Int
    /// 見つけたエアリーの数
    public var found: Int
    /// ECHONET Lite で応答したアドレスの数（エアリーのほか、ほかのメーカーの機器も数える）
    public var answered: Int
    /// 送れなかったアドレスの数。ローカルネットワークの許可が無いと、どこにも送れないことがある（許可の状態を問い合わせる API は無い）
    public var unsent: Int

    public init(done: Int = 0, total: Int, found: Int = 0, answered: Int = 0, unsent: Int = 0) {
        self.done = done
        self.total = total
        self.found = found
        self.answered = answered
        self.unsent = unsent
    }
}

/// サブネットをユニキャストで聞いて回り、快適エアリーを探す（CLAUDE.md「発見」）
///
/// マルチキャストを使わないので、multicast entitlement は要らない。聞く相手は `LocalNetwork.sweep` で決める。
/// 1つのアドレスの調べ方は `AiryConnection.probe` と同じ（ノードプロファイルの 0xD6 を OPC 1 で読み、`0x0130xx` ごとに 0x8A と 0x9F、
/// エアリーならキーのために 0x8D、読めなければ 0x83）。ほかのメーカーのエアコンは、これまでどおり 0x8A と 0x9F で除く。
/// 違うのは待ち方だけ:
/// - 待つ時間は `timeout`（既定 1.5 秒）。クライアントの既定（3 秒）ではなく、要求ごとに渡す（クライアントを2つ作らない）
/// - 最初の Get は、`retriesFirstGet` が false（`scan` の既定）ならタイムアウトしても送り直さない。誰もいないアドレスは、それだけで `timeout` 1回分かかる。
///   ノードが応答した後の Get は `probe` と同じく1回だけ送り直す（`AiryConnection.identify`）。
///   探し直し（`find`）は、最初の Get も1回送り直す（0xD6 が1つ落ちただけで、動いたエアリーを見逃さないように）
/// - 同時に聞くのは `concurrency` 件まで（既定 48）。253 件なら、誰もいなくても約 6 回分の `timeout`（10 秒弱）で終わる。
///   最初の Get も送り直すと、その倍（20 秒弱）
/// - 書き込み（SetC）は送らない
///
/// 見つけたものは `found` にすぐ渡す（画面は聞き終わるのを待たずに出せる）。`progress` はアドレスを1つ聞き終えるたびに呼ぶ。
/// どちらも、聞いて回っているタスクの上で呼ぶ（メインスレッドとは限らない）。
///
/// 取り消されたら、新しいアドレスには聞かず、そこまでに見つけたものを返す。
/// 送った要求は、取り消されても応答かタイムアウトまで待つ（`EchonetClient`）ので、戻るまでに最大で `timeout` 1回分かかる。
/// `until` で止めたときも同じ
public enum AiryDiscovery {
    /// 同時に聞くアドレスの数の既定（BD Bridge と同じ）
    public static let defaultConcurrency = 48
    /// 1つの Get を待つ時間の既定
    public static let defaultTimeout: Duration = .milliseconds(1500)

    /// `hosts` を聞いて回り、見つけたエアリーを IP の順に返す
    ///
    /// `until` が true を返したエアリーを見つけたら、そこで止める（まだ聞いていないアドレスには聞かない）。
    /// `instance` を渡すと、0xD6 を読まずにそのインスタンスを調べる（`AiryConnection.probe` と同じ上書き）。
    /// `retriesFirstGet` なら、各アドレスへの最初の Get もタイムアウトしたら1回だけ送り直す
    public static func scan(
        hosts: [IPv4Host], client: EchonetClient, instance: UInt8? = nil,
        concurrency: Int = defaultConcurrency, timeout: Duration = defaultTimeout, retriesFirstGet: Bool = false,
        progress: (@Sendable (AiryScanProgress) -> Void)? = nil,
        found onFound: (@Sendable (AiryIdentity) -> Void)? = nil,
        until: (@Sendable (AiryIdentity) -> Bool)? = nil
    ) async -> [AiryIdentity] {
        var seen = Set<IPv4Host>()
        let hosts = hosts.filter { seen.insert($0).inserted }
        guard !hosts.isEmpty else { return [] }
        var found: [AiryIdentity] = []
        var state = AiryScanProgress(total: hosts.count)

        await withTaskGroup(of: Outcome.self) { group in
            var next = 0
            var stopped = false
            func add() {
                guard !stopped, !Task.isCancelled, next < hosts.count else { return }
                let host = hosts[next]
                next += 1
                group.addTask {
                    await probe(host, client: client, instance: instance, timeout: timeout, retriesFirstGet: retriesFirstGet)
                }
            }
            for _ in 0..<min(max(1, concurrency), hosts.count) {
                add()
            }
            for await outcome in group {
                state.done += 1
                switch outcome {
                case .found(let identities):
                    state.answered += 1
                    state.found += identities.count
                    for identity in identities {
                        found.append(identity)
                        onFound?(identity)
                        if !stopped, until?(identity) == true {
                            stopped = true
                            group.cancelAll()
                        }
                    }
                case .answered:
                    state.answered += 1
                case .unsent:
                    state.unsent += 1
                case .silent, .stopped:
                    break
                }
                progress?(state)
                add()
            }
        }
        return found.sorted(by: AiryIdentity.byAddress)
    }

    /// `hosts` を聞いて回り、設定のキーが `key` のエアリーを探す。見つけたらそこで止める
    ///
    /// DHCP でアドレスが変わったエアリーを探し直すのに使う。キーが IP から作ったもの（`AiryIdentity.keySurvivesAddressChange` が false）なら、
    /// 前と同じアドレスにいるときしか見つからない。
    /// 1回しか探さないので、各アドレスへの最初の Get も1回送り直す（`scan` の `retriesFirstGet`）
    public static func find(
        key: String, among hosts: [IPv4Host], client: EchonetClient, instance: UInt8? = nil,
        concurrency: Int = defaultConcurrency, timeout: Duration = defaultTimeout,
        progress: (@Sendable (AiryScanProgress) -> Void)? = nil
    ) async -> AiryIdentity? {
        let found = await scan(
            hosts: hosts, client: client, instance: instance, concurrency: concurrency, timeout: timeout, retriesFirstGet: true,
            progress: progress, until: { $0.settingsKey == key }
        )
        return found.first { $0.settingsKey == key }
    }

    // MARK: - 下請け

    /// 1つのアドレスを聞いた結果
    enum Outcome: Sendable {
        case found([AiryIdentity])
        /// ECHONET Lite で応答したが、エアリーではなかった
        case answered
        /// 応答が無かった
        case silent
        /// 送れなかった
        case unsent
        /// 送る前に止めた（取り消し）
        case stopped
    }

    static func probe(
        _ host: IPv4Host, client: EchonetClient, instance: UInt8?, timeout: Duration, retriesFirstGet: Bool
    ) async -> Outcome {
        do {
            return .found(try await AiryConnection.identify(
                host, client: client, instance: instance, timeout: timeout, retriesFirstGet: retriesFirstGet
            ))
        } catch AiryError.notAnAiry {
            return .answered
        } catch AiryError.sendFailed {
            return .unsent
        } catch is CancellationError {
            return .stopped
        } catch {
            return .silent
        }
    }
}

import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation

/// `AppModel` が外に頼るもの: 設定の置き場所、エアリーへの口、この端末のネットワーク、待ち時間
///
/// アプリは `app` だけを使う。テスト（`AiryRemoteTests`）は、捨ててよい UserDefaults と、
/// ソケットを使わない偽のトランスポート（`FakeAiryTransport`）と、192.0.2.0/24 の偽の Wi-Fi を渡す。テストは 3610 を bind しない
struct Surroundings {
    var defaults: UserDefaults
    /// 本物のエアリーへの口。アプリでは `0.0.0.0:3610` に bind した `UDPTransport`。
    /// 作り直すたびに新しいものを返す（1つのトランスポートにクライアントを2つ付けない）
    var makeTransport: () throws -> any EchonetTransport
    /// 本物のエアリーへの口を 224.0.23.0 に join させ、join できたインターフェースの数を返す（`Announcements.join`）。
    /// 呼ぶのは、通知を受ける設定（`DefaultsKey.listensForAnnouncements`）のときだけ。テストは、ソケットを使わずに数だけ返す
    var joinAnnouncements: (any EchonetTransport) -> Int
    /// デモの偽のエアリーへの口。`FakeAiryTransport.defaultDeviceHost` に偽のエアリーを1台置く
    var makeDemoTransport: () throws -> FakeAiryTransport
    /// この端末のインターフェース。エアリーを探すときに聞いて回る範囲を、ここから決める（`LocalNetwork.sweep`。LAN でないものは使わない）。
    /// アプリでは `NetworkInterface.ipv4Interfaces()`
    var networkInterfaces: () -> [IPv4Interface]
    /// 要求の SEOJ、タイムアウト、送る間隔
    var client: EchonetClient.Configuration
    /// サブネットを聞いて回るときの、1つの Get を待つ時間と、同時に聞くアドレスの数（`AiryDiscovery.scan`）
    var scanTimeout: Duration
    var scanConcurrency: Int
    /// このプロセスで最初に確かめたとき（IP の確認でも、探すのでも）に応答が無かったら、これだけ待ってから1回だけやり直す。
    /// ローカルネットワークの許可のダイアログを出している間は、最初の送信が断られることがある（CLAUDE.md「iOS の制約」）
    var retryDelay: Duration
    /// ローカルネットワークの許可を1回見る（答えが無ければ nil）。アプリでは `LANAccessProbe.look`
    /// （渡したアドレスの TCP 9 番へ接続を1つ作り、その path だけを見る）。
    /// テストとデモのネットワーク（`DemoNetwork`）は、何も送らない偽物を渡す
    var lanAccess: @Sendable (IPv4Host) async -> LANAccess?
    /// 許可に止められている間、もう一度見るまでの間隔
    var accessRecheck: Duration
    /// 前面にいる間の、定期の読み出しの間隔（公式アプリと同じ 30 秒）
    var pollInterval: Duration
    /// 設定温度の −/+ を最後に押してから、送るまでの待ち（`AppModel.stepSetpoint`）。アプリでは 0.8 秒眠る。
    /// 続けて押されたら取り消される（投げてよい。投げずに戻っても、古い待ちの後には送らない）。
    /// テストは、テストが進めるまで待たせる偽物を渡す
    var setpointSettle: @MainActor () async throws -> Void

    static var app: Surroundings {
        let app = Surroundings(
            defaults: .standard,
            // 3610 を独り占めで bind する（SO_REUSEADDR も SO_REUSEPORT も付けない）。エアリーは要求の送信元ポートに関係なく 3610 に応答するので、
            // ほかのアプリ（公式の快適エアリーホームリモコンなど）と 3610 を分け合うと、応答はそちらに届き、
            // こちらは黙って応答を失う（2026-09-27、実機で確認）。独り占めなら、bind が EADDRINUSE で失敗して気づける
            makeTransport: { try UDPTransport(reusePort: false) },
            joinAnnouncements: { transport in
                // デモのネットワーク（`DemoNetwork`）の偽の口には、join するソケットが無い
                guard let transport = transport as? UDPTransport else { return 0 }
                return Announcements.join(transport, on: NetworkInterface.ipv4Interfaces())
            },
            makeDemoTransport: {
                var fake = try FakeAiry(snapshot: .sanitized)
                // おすすめタイマーは、この端末の時計で動かす（時間帯を変えると、いまの時刻に合わせて運転とキープが切り替わる）
                fake.timeOfDay = {
                    let now = Calendar.current.dateComponents([.hour, .minute], from: AppClock.now())
                    return (now.hour ?? 0, now.minute ?? 0)
                }
                fake.settle()  // 始めから、いまの時刻の時間帯どおりにしておく
                // 操作中の表示が見えるように、少しだけ遅らせる
                return FakeAiryTransport(fake, latency: Self.demoLatency)
            },
            networkInterfaces: NetworkInterface.ipv4Interfaces,
            client: .init(),
            scanTimeout: AiryDiscovery.defaultTimeout,
            scanConcurrency: AiryDiscovery.defaultConcurrency,
            retryDelay: .seconds(2),
            lanAccess: { await LANAccessProbe.look(at: $0) },
            accessRecheck: .seconds(1),
            pollInterval: .seconds(30),
            setpointSettle: { try await Task.sleep(for: .milliseconds(800)) }
        )
        #if DEBUG
        if let network = DemoNetwork(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.demoNetwork) ?? "") {
            return network.surroundings(replacing: app)
        }
        #endif
        return app
    }

    /// デモの偽の機器が応答するまでの遅れ
    static let demoLatency: Duration = .milliseconds(250)
}

/// 画面に出す時刻と、デモの偽のエアリーがおすすめタイマーを動かす時刻の、元になる時計。ふだんは端末の時計そのもの。
///
/// Debug ビルドで起動引数 `-demoClock 13:00` を付けると、起動したときにその時刻だったことにして進める。
/// App Store のスクリーンショットを、ステータスバーの時刻と合わせて撮るため。「最終更新」、おすすめタイマーの「いまの時刻」、
/// デモの系統の運転とキープ（時間帯といまの時刻で決まる）が、どれもこの時計で揃う
enum AppClock {
    static func now() -> Date { shifted(.now) }

    /// 端末の時計の時刻を、この時計の時刻にする（`TimelineView` が渡す時刻など）
    static func shifted(_ date: Date) -> Date { date.addingTimeInterval(offset) }

    /// 端末の時計からのずれ。初めて使ったとき（起動の直後）に決める
    private static let offset: TimeInterval = {
        #if DEBUG
        guard let text = UserDefaults.standard.string(forKey: DefaultsKey.demoClock) else { return 0 }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return 0 }
        let now = Date.now
        guard let start = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now) else { return 0 }
        return start.timeIntervalSince(now)
        #else
        return 0
        #endif
    }()
}

#if DEBUG
/// 「エアリーを探す」と「探し直す」を、シミュレータで確かめるための偽のネットワーク（起動引数 `-demoNetwork airy` など。Debug ビルドだけ）
///
/// 「本物のエアリーへの口」を、192.0.2.0/24（文書用のアドレス）に偽の機器を置いた `FakeAiryTransport` に、
/// この端末のインターフェースを `FakeAiryTransport.defaultInterface`（en0、192.0.2.10/24）に、ローカルネットワークの許可を「許可されている」に差し替える。
/// ソケットも接続も作らず、LAN には何も送らない。
/// 設定は、起動のたびに空にする別の UserDefaults に置く（ここで選んだ偽のエアリーを、アプリの本当の設定に残さない）
enum DemoNetwork: String {
    /// 偽のエアリーが1台と、ほかのメーカーのエアコンが1台
    case airy
    /// 偽のエアリーが2台と、ほかのメーカーのエアコンが1台
    case two
    /// ほかのメーカーのエアコンだけ（エアリーが見つからない）
    case none
    /// 192.0.2.23 のエアリーを保存してあるが、エアリーは 192.0.2.77 に動いている（起動すると、応答が無いので探し直して見つける）
    case moved
    /// 192.0.2.23 のエアリーを保存してあるが、どこにもいない（探し直しても見つからない）
    case gone
    /// 偽のエアリーが2台いて、探して両方を覚えた後（192.0.2.23 を表示している。見出しの切り替えを確かめる）
    case both

    /// 偽のエアリーを置くアドレス
    static let airyHost = IPv4Host("192.0.2.23")!
    static let secondAiryHost = IPv4Host("192.0.2.57")!
    static let otherMakerHost = IPv4Host("192.0.2.41")!
    static let movedHost = IPv4Host("192.0.2.77")!
    static let suiteName = "jp.hiroaki.airyremote.demoNetwork"

    func surroundings(replacing app: Surroundings) -> Surroundings {
        var surroundings = app
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        if self == .moved || self == .gone {
            // `FakeAiry.numbered(1)` を 192.0.2.23 で見つけて使っていたことにする（製造番号も偽物）
            let saved = AiryIdentity(host: Self.airyHost, eoj: FakeAiry.deviceEOJ, serialNumber: Array("000000000001".utf8))
            defaults.set(try? JSONEncoder().encode(saved), forKey: DefaultsKey.identity)
        }
        if self == .both {
            let first = AiryIdentity(host: Self.airyHost, eoj: FakeAiry.deviceEOJ, serialNumber: Array("000000000001".utf8))
            let second = AiryIdentity(host: Self.secondAiryHost, eoj: FakeAiry.deviceEOJ, serialNumber: Array("000000000002".utf8))
            var roster = AiryRoster()
            roster.choose(first, among: [first, second])
            SavedSettings(defaults: defaults).roster = roster
        }
        surroundings.defaults = defaults
        let network = self
        surroundings.makeTransport = {
            FakeAiryTransport(devices: try network.devices(), latency: Surroundings.demoLatency)
        }
        surroundings.networkInterfaces = { [FakeAiryTransport.defaultInterface] }
        // 許可を見る接続も作らない（偽のネットワークの 192.0.2.1 へ向けても、本物の既定の経路に出ていってしまう）
        surroundings.lanAccess = { _ in .allowed }
        return surroundings
    }

    private func devices() throws -> [IPv4Host: FakeAiry] {
        var devices: [IPv4Host: FakeAiry] = [
            Self.otherMakerHost: try FakeAiry(
                snapshot: .otherAirConditioner,
                identificationNumber: FakeAiry.identificationNumber(0x41, manufacturer: [0xFF, 0xFF, 0xFE])
            )
        ]
        switch self {
        case .airy:
            devices[Self.airyHost] = try FakeAiry.numbered(1)
        case .two, .both:
            devices[Self.airyHost] = try FakeAiry.numbered(1)
            devices[Self.secondAiryHost] = try FakeAiry.numbered(2)
        case .moved:
            devices[Self.movedHost] = try FakeAiry.numbered(1)
        case .none, .gone:
            break
        }
        return devices
    }
}
#endif

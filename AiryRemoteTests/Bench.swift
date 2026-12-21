import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// テスト用の `AppModel` を作る。設定は捨ててよい UserDefaults に置き、エアリーはプロセス内の偽物（`FakeAiryTransport`）にする。
/// この端末の Wi-Fi は 192.0.2.10/24（`FakeAiryTransport.defaultInterface`）の偽物。ソケットは使わず、3610 も bind しない
@MainActor
final class Bench {
    let suite = "AiryRemoteTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    /// 本物のエアリーの代わりに渡すトランスポート。nil なら、使われたらテストを失敗にする
    var transport: (any EchonetTransport)?
    /// 本物のエアリーへの口を作るとき、これだけの回数は bind の失敗（EADDRINUSE）にする。3610 は bind しない
    var failingBinds = 0
    /// 224.0.23.0 に join できたことにするインターフェースの数（`Surroundings.joinAnnouncements` の偽物。ソケットは使わない）
    var joinedInterfaces = 1
    /// デモが作った偽のトランスポート（INF を起こすのに使う）
    private(set) var demoTransport: FakeAiryTransport?
    /// デモの偽のエアリーの振る舞い（書き込みを断らせる、など）
    var demoOptions = FakeAiryOptions()
    var pollInterval: Duration = .seconds(3600)
    /// この端末のインターフェース（エアリーを探す範囲を決める）
    var interfaces: [IPv4Interface] = [FakeAiryTransport.defaultInterface]
    /// サブネットを聞いて回るときに、誰もいないアドレスを待つ時間。253 件を 64 件ずつ聞くので、4 回分かかる
    var scanTimeout: Duration = .milliseconds(50)
    static let scanConcurrency = 64
    /// 設定温度の −/+ を押し終えてから送るまでの待ち（`Surroundings.setpointSettle`）。テストが `open()` するまで待たせる
    let settle = Gate()
    /// ローカルネットワークの許可（`Surroundings.lanAccess` の偽物。何も送らない）。既定は許可されている
    let permission = Permission()

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    func model() -> AppModel {
        AppModel(surroundings: Surroundings(
            defaults: defaults,
            makeTransport: { [weak self] in
                if let self, self.failingBinds > 0 {
                    self.failingBinds -= 1
                    throw SocketError("bind 0.0.0.0:3610", code: EADDRINUSE)
                }
                guard let transport = self?.transport else {
                    Issue.record("本物のエアリーへの口を作ろうとした")
                    throw CancellationError()
                }
                return transport
            },
            joinAnnouncements: { [weak self] _ in self?.joinedInterfaces ?? 0 },
            makeDemoTransport: { [weak self] in
                let transport = FakeAiryTransport(try FakeAiry(snapshot: .sanitized, options: self?.demoOptions ?? .init()))
                self?.demoTransport = transport
                return transport
            },
            networkInterfaces: { [weak self] in self?.interfaces ?? [] },
            client: .init(timeout: .milliseconds(100), minimumInterval: .zero),
            scanTimeout: scanTimeout,
            scanConcurrency: Self.scanConcurrency,
            retryDelay: .milliseconds(10),
            lanAccess: { [permission] in await permission.look(at: $0) },
            accessRecheck: .milliseconds(10),
            pollInterval: pollInterval,
            setpointSettle: { [settle] in await settle.wait() }
        ))
    }

    func throwAway() {
        // 待たせたままのものを残さない（取り消された待ちも、ここで戻る。戻っても送らない）
        settle.open()
        defaults.removePersistentDomain(forName: suite)
    }
}

/// テストが開けるまで待たせる門（時間で待つものの偽物）
///
/// 開けると、いま待っているものも、閉じるまでに待ち始めたものも進む（押した直後に開けても、タスクがまだ待ち始めていないことがあるので）。
/// 取り消されても戻らない（開けたときに戻る）
@MainActor
final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let opened = waiters
        waiters = []
        for waiter in opened {
            waiter.resume()
        }
    }

    func close() {
        isOpen = false
    }
}

/// `condition` が成り立つまで待つ。`timeout` を過ぎたらテストを失敗にする
@MainActor
func until(_ what: Comment, timeout: Duration = .seconds(2), _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !(await condition()) {
        guard ContinuousClock.now < deadline else {
            Issue.record(what)
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// 最初の `drops` 件を落とす（無応答にする）トランスポート。ほかは偽のエアリーに届ける
final class DroppingTransport: EchonetTransport {
    let inner: FakeAiryTransport
    let drops: Int
    private let counter = Counter()

    init(_ inner: FakeAiryTransport, drops: Int) {
        self.inner = inner
        self.drops = drops
    }

    var datagrams: AsyncStream<Datagram> { inner.datagrams }

    /// 送ろうとした件数（落としたものも含む）
    var attempts: Int {
        get async { await counter.value }
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        guard await counter.next() >= drops else { return }
        try await inner.send(bytes, to: endpoint)
    }
}

/// 送るたびに失敗するトランスポート（ローカルネットワークの許可が無いときなど）
final class FailingTransport: EchonetTransport {
    let datagrams: AsyncStream<Datagram>
    private let continuation: AsyncStream<Datagram>.Continuation
    private let counter = Counter()

    init() {
        (datagrams, continuation) = AsyncStream.makeStream(of: Datagram.self)
    }

    var attempts: Int {
        get async { await counter.value }
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        _ = await counter.next()
        throw SocketError("sendto", code: EHOSTUNREACH)
    }
}

/// ローカルネットワークの許可の偽物。テストが `set` で変える。見られた相手を覚えておく
actor Permission {
    private(set) var access: LANAccess = .allowed
    /// `Surroundings.lanAccess` で見られた相手（許可を確かめる接続を向けたアドレス）
    private(set) var looks: [IPv4Host] = []

    func set(_ access: LANAccess) {
        self.access = access
    }

    func look(at host: IPv4Host) -> LANAccess? {
        looks.append(host)
        return access
    }
}

/// ローカルネットワークの許可に止められている間は、送らないトランスポート（許可されたら、偽のエアリーに届ける）。
/// 止められたときに、送信エラーになる（`refuses`）か、黙って届かない（無応答）かを選べる。iOS がどちらになるかは実機で確かめていない
final class PermissionTransport: EchonetTransport {
    let inner: FakeAiryTransport
    let permission: Permission
    let refuses: Bool
    private let counter = Counter()

    init(_ inner: FakeAiryTransport, permission: Permission, refuses: Bool = true) {
        self.inner = inner
        self.permission = permission
        self.refuses = refuses
    }

    var datagrams: AsyncStream<Datagram> { inner.datagrams }

    /// 止められていて届かなかった件数
    var stopped: Int {
        get async { await counter.value }
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        guard await permission.access == .blocked else {
            try await inner.send(bytes, to: endpoint)
            return
        }
        _ = await counter.next()
        if refuses {
            throw SocketError("sendto", code: EHOSTUNREACH)
        }
    }
}

actor Counter {
    private(set) var value = 0

    func next() -> Int {
        defer { value += 1 }
        return value
    }
}

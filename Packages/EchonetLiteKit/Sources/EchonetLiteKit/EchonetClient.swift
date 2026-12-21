public enum EchonetClientError: Error, Hashable, Sendable, CustomStringConvertible {
    /// 応答も不可応答も返らなかった。DEOJ が存在しない要求や、OPC の合わないフレームは、黙って捨てられる（規格書 第2部 §4.2.3.2）
    case timeout(host: IPv4Host, esv: ESV, deoj: EOJ)
    /// 要求ではない ESV（応答や通知）を送ろうとした
    case notARequest(ESV)

    public var description: String {
        switch self {
        case .timeout(let host, let esv, let deoj): "\(host) の \(deoj) から \(esv) への応答が無い"
        case .notARequest(let esv): "\(esv) は要求ではない"
        }
    }
}

/// どの要求にも当たらなかったフレーム（INF、タイムアウトの後に届いた応答、ほかのコントローラの要求など）
public struct IncomingFrame: Sendable, Equatable {
    public var frame: Frame
    public var source: IPv4Endpoint
    /// 宛先アドレス。取れなければ nil（`Datagram.destination`）
    public var destination: IPv4Host?

    public init(frame: Frame, source: IPv4Endpoint, destination: IPv4Host?) {
        self.frame = frame
        self.source = source
        self.destination = destination
    }
}

/// 要求を送り、応答と照合して返す（CLAUDE.md「トランザクション」）
///
/// - 要求ごとに TID を振る。応答の照合には、送信元の IP、SEOJ（要求の DEOJ。要求のインスタンスが 0x00 なら、そのクラスのどのインスタンスでもよい）、
///   DEOJ（要求の SEOJ）、ESV の組、TID を使う（兄弟リポジトリは TID を見ていない。真似しない）
/// - 不可応答（SNA）も応答として照合し、その場で返す。SNA をどう扱うかは呼び出し側が決める
/// - 1台（IP）あたり、応答待ちの要求は1件だけにする。前の要求が終わって（応答かタイムアウト）から、`minimumInterval` をおいて次を送る
/// - どの要求にも当たらなかったフレームは `notifications` に流す。電文形式1として読めないものは捨てる
/// - 送り直しはしない。送り直すかどうかは呼び出し側が決める
///
/// 要求を送った後は、呼び出し側が取り消されても、応答かタイムアウトまで待つ。途中でやめると、1台に1件の決まりが崩れる。
/// 取り消しを見るのは、送る前（順番待ちと間隔待ちの後）だけ。
///
/// トランスポートの `datagrams` は、このクライアントが回す。1つのトランスポートにクライアントを2つ付けない。
/// クライアントが解放されると受信のループが止まり、`datagrams` も終わる。
/// 設定を変えるためにクライアントを作り直すときは、トランスポートも閉じて（`UDPTransport.close()`）作り直す。
/// エアリーが何台あっても、アプリ全体でトランスポートとクライアントは1組にし、`AiryConnection` の間で共有する。
public actor EchonetClient {
    public struct Configuration: Sendable, Equatable {
        /// 要求の SEOJ。既定は公式アプリと同じ `0x05FF01`
        public var seoj: EOJ
        /// 応答を待つ時間（既定 3 秒）。要求ごとに `request(..., timeout:)` で変えられる
        public var timeout: Duration
        /// 同じ IP への要求の間隔。前の要求が終わってから次を送るまで、少なくともこれだけ空ける。
        /// 50 ms 間隔で単発の Get を送ったら FA〜FE が返ってこなかった（docs/airy-protocol.md §7「送る間隔」）
        public var minimumInterval: Duration
        /// 宛先ポート。規格では常に 3610（規格書 第2部 §1.2）。ループバックでテストするときだけ変える
        public var port: UInt16

        public init(
            seoj: EOJ = .controller, timeout: Duration = .seconds(3), minimumInterval: Duration = .milliseconds(100),
            port: UInt16 = IPv4Endpoint.echonetPort
        ) {
            self.seoj = seoj
            self.timeout = timeout
            self.minimumInterval = minimumInterval
            self.port = port
        }
    }

    public nonisolated let configuration: Configuration
    /// どの要求にも当たらなかったフレーム。回す側は1つにする。回されなければ新しいものから `notificationLimit` 件だけ溜める
    public nonisolated let notifications: AsyncStream<IncomingFrame>

    static let notificationLimit = 64

    private let transport: any EchonetTransport
    private let notificationSink: AsyncStream<IncomingFrame>.Continuation
    /// 受信のループ。init の中で作るので、actor の状態ではなくロックに入れる
    private let receiving = Locked<Task<Void, Never>?>(initialState: nil)
    private var nextTID: UInt16
    private var lanes: [IPv4Host: Lane] = [:]
    /// 1台に1件なので、IP で引く
    private var pending: [IPv4Host: Pending] = [:]

    /// 1台ごとの順番待ち
    private struct Lane {
        var busy = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        /// 前の要求が終わった時刻。送らずに終わった順番（取り消し）では更新しない
        var finished: ContinuousClock.Instant?
    }

    private struct Pending {
        var request: Frame
        var continuation: CheckedContinuation<Frame, any Error>
        var timer: Task<Void, Never>
    }

    /// `firstTID` の既定はランダム。前に動いていたプロセスへの応答が遅れて届いても、取り違えにくくする
    public init(
        transport: any EchonetTransport, configuration: Configuration = .init(),
        firstTID: UInt16 = .random(in: .min ... .max)
    ) {
        self.transport = transport
        self.configuration = configuration
        nextTID = firstTID
        (notifications, notificationSink) = AsyncStream.makeStream(
            of: IncomingFrame.self, bufferingPolicy: .bufferingNewest(Self.notificationLimit)
        )
        let datagrams = transport.datagrams
        let loop = Task { [weak self] in
            for await datagram in datagrams {
                guard let self else { return }
                await self.receive(datagram)
            }
        }
        receiving.withLock { $0 = loop }
    }

    deinit {
        receiving.withLock { $0?.cancel() }
        notificationSink.finish()
    }

    /// `esv` の要求を `host` の `deoj` に送り、照合した応答（SNA を含む）を返す
    ///
    /// 無応答なら `EchonetClientError.timeout` を、送れなければトランスポートのエラーを投げる。
    /// `timeout` を渡すと、この要求だけ `configuration.timeout` の代わりにそれだけ待つ
    /// （サブネットを聞いて回るときは短くする。そのためにクライアントを2つ作らない）。
    /// SetI は、受け付けられたときは何も返らない（SetI_SNA だけが返る）ので、タイムアウトが成功を意味する。このアプリは SetI を使わない
    public func request(
        _ esv: ESV, to deoj: EOJ, at host: IPv4Host, properties: [Property], getProperties: [Property] = [],
        timeout: Duration? = nil
    ) async throws -> Frame {
        guard !Self.replies(to: esv).isEmpty else { throw EchonetClientError.notARequest(esv) }
        await acquire(host)
        var sent = false
        do {
            try await waitForInterval(host)
            try Task.checkCancellation()
            let frame = Frame(
                tid: takeTID(), seoj: configuration.seoj, deoj: deoj, esv: esv,
                properties: properties, getProperties: getProperties
            )
            sent = true
            let reply = try await exchange(frame, with: host, timeout: timeout ?? configuration.timeout)
            release(host, sent: true)
            return reply
        } catch {
            release(host, sent: sent)
            throw error
        }
    }

    /// `frame` が `request` への応答（SNA を含む）か。送信元の IP は呼び出し側で見る
    static func isReply(_ frame: Frame, to request: Frame) -> Bool {
        frame.tid == request.tid
            && request.deoj.addresses(frame.seoj)
            && frame.deoj == request.seoj
            && replies(to: request.esv).contains(frame.esv)
    }

    /// 要求の ESV に対する応答と不可応答の ESV（規格書 第2部 §3.2.5）。要求でなければ空
    static func replies(to esv: ESV) -> Set<ESV> {
        switch esv {
        case .get: [.getRes, .getSNA]
        case .setC: [.setRes, .setCSNA]
        case .setI: [.setISNA]
        case .infReq: [.inf, .infSNA]
        case .setGet: [.setGetRes, .setGetSNA]
        default: []
        }
    }

    // MARK: - 送受信

    private func exchange(_ frame: Frame, with host: IPv4Host, timeout: Duration) async throws -> Frame {
        precondition(pending[host] == nil, "1台に応答待ちは1件だけ")
        let endpoint = IPv4Endpoint(host: host, port: configuration.port)
        let bytes = frame.encoded()
        let transport = transport
        // 応答が送信の途中で届いてもよいように、送る前に待ち受けを登録する
        return try await withCheckedThrowingContinuation { continuation in
            let timer = Task { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return  // 応答が来て取り消された
                }
                await self?.expire(host, tid: frame.tid)
            }
            pending[host] = Pending(request: frame, continuation: continuation, timer: timer)
            Task { [weak self] in
                do {
                    try await transport.send(bytes, to: endpoint)
                } catch {
                    await self?.fail(host, tid: frame.tid, error: error)
                }
            }
        }
    }

    private func receive(_ datagram: Datagram) {
        guard let frame = try? Frame(decoding: datagram.bytes) else { return }
        let host = datagram.source.host
        if let waiting = pending[host], Self.isReply(frame, to: waiting.request) {
            pending[host] = nil
            waiting.timer.cancel()
            waiting.continuation.resume(returning: frame)
            return
        }
        notificationSink.yield(IncomingFrame(frame: frame, source: datagram.source, destination: datagram.destination))
    }

    private func expire(_ host: IPv4Host, tid: UInt16) {
        guard let waiting = pending[host], waiting.request.tid == tid else { return }
        pending[host] = nil
        let request = waiting.request
        waiting.continuation.resume(throwing: EchonetClientError.timeout(host: host, esv: request.esv, deoj: request.deoj))
    }

    private func fail(_ host: IPv4Host, tid: UInt16, error: any Error) {
        guard let waiting = pending[host], waiting.request.tid == tid else { return }
        pending[host] = nil
        waiting.timer.cancel()
        waiting.continuation.resume(throwing: error)
    }

    private func takeTID() -> UInt16 {
        defer { nextTID &+= 1 }
        return nextTID
    }

    // MARK: - 1台ごとの順番

    private func acquire(_ host: IPv4Host) async {
        if lanes[host, default: Lane()].busy {
            // release が busy のまま順番を渡してくれる
            await withCheckedContinuation { lanes[host, default: Lane()].waiting.append($0) }
        } else {
            lanes[host, default: Lane()].busy = true
        }
    }

    private func release(_ host: IPv4Host, sent: Bool) {
        guard var lane = lanes[host] else { return }
        if sent {
            lane.finished = .now
        }
        if lane.waiting.isEmpty {
            lane.busy = false
            lanes[host] = lane
        } else {
            let next = lane.waiting.removeFirst()
            lanes[host] = lane
            next.resume()
        }
    }

    private func waitForInterval(_ host: IPv4Host) async throws {
        guard let finished = lanes[host]?.finished else { return }
        let earliest = finished.advanced(by: configuration.minimumInterval)
        if ContinuousClock.now < earliest {
            try await Task.sleep(until: earliest, clock: .continuous)
        }
    }
}

import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Observation

/// 画面が共有するもの: どのエアリーを相手にするか、いまの状態、操作の途中経過
///
/// トランスポートとクライアントはアプリ全体で1組にし（`Link`）、`AiryConnection` はそのクライアントを使う。
/// 本物のエアリーには `UDPTransport`（`0.0.0.0:3610`）、デモには `FakeAiryTransport`（ソケットを使わない）をつなぐ。
/// 前面にいる間だけ 30 秒ごとに読み出し、バックグラウンドに入ったらソケットを閉じる。
@MainActor
@Observable
final class AppModel {
    // MARK: - 設定

    /// 入力欄のアドレス。確かめる前のものも入る
    var address: String {
        didSet { store.address = address }
    }
    /// いま相手にしているエアリー。デモのときはデモの偽のエアリーで、それは保存しない
    private(set) var identity: AiryIdentity?
    /// デモ（偽のエアリー）を表示しているか
    private(set) var demo: Bool
    /// 設定温度の範囲。外の値は送らない
    private(set) var setpointRange: ClosedRange<Int>
    /// 主電源を入れた後に、このアプリで切る前に停止していた系統を停止に戻すか（CLAUDE.md「主電源」）。既定は戻さない（公式アプリと同じ）
    private(set) var restoresChannelsAfterPowerOn: Bool
    /// 全体のシートを開いていて、ピークカット（0xF9）も読んでいるか（`watchPeakCut`）
    private(set) var watchesPeakCut = false
    /// 主電源を入れてから系統を戻すまでの待ち時間（秒）
    private(set) var restoreDelaySeconds: Int
    /// いま相手にしているエアリーの名前
    private(set) var names = UnitNames()
    /// 覚えているエアリーの一覧と、選んでいる1台（エアリーが2台ある家で切り替える。`AiryRoster`）。デモの偽のエアリーは入れない
    private var roster = AiryRoster()

    // MARK: - 探す

    /// 「エアリーを探す」の途中経過。探していなければ nil
    private(set) var scanning: SweepProgress?
    private(set) var scanOutcome: ScanOutcome?
    /// 探して見つかったエアリー。見つかった順に、探している間にも増える（押そうとした行が、後から見つかったもので動かないように）
    private(set) var found: [AiryIdentity] = []

    // MARK: - 確かめる（「詳しい設定」で IP アドレスを入れたとき）

    private(set) var probing = false
    /// 最初の確認に応答が無く、少し待ってから確かめ直しているところ
    private(set) var retrying = false
    private(set) var probeOutcome: ProbeOutcome?
    /// このプロセスで一度でも LAN に問い合わせたか（探すか、IP を確かめるかで）。やり直すのは最初の1回だけにする
    /// （許可のダイアログが出るのは最初だけなので）
    private var askedTheLANBefore = false

    // MARK: - ローカルネットワークの許可

    /// 「エアリーを探す」か「つながるか確かめる」が、ローカルネットワークの許可を待っている
    /// （ダイアログで「許可」を選ぶか、「設定」アプリで ON にするまで。`waitForLANAccess`）
    private(set) var waitingForPermission = false

    // MARK: - 探し直す（IP アドレスが変わったエアリー）

    /// 保存したエアリーが応答しないので、同じ Wi-Fi の中を同じキーで探している途中経過（`findMovedAiry`）。探していなければ nil
    private(set) var refinding: SweepProgress?
    /// 探し直して見つからなかったか、探せなかったこと。次に読めるか、接続先が変わるまで残す
    private(set) var refindOutcome: RefindOutcome?
    /// 少しのあいだ出す知らせ（動いた先につなぎ直した、など）。画面が消す（`dismissNotice`）
    private(set) var notice: String?

    // MARK: - 状態

    private(set) var unit: AiryUnit?
    private(set) var lastUpdated: Date?
    /// 224.0.23.0 に join できたインターフェースの数。join しようとしていなければ nil（通知を受ける設定でない、デモ、まだつないでいない）
    private(set) var announcementInterfaces: Int?
    /// このエアリーの通知（INF）が、最後にマルチキャストで届いた時刻。口を作り直したら nil に戻す
    private(set) var lastAnnouncement: Date?
    private(set) var refreshing = false
    private(set) var readProblem: ReadProblem?

    // MARK: - 操作の途中経過

    /// 送っている操作
    private(set) var inFlight: Set<Control> = []
    /// 送っている間、画面に先に出しておく値。確かめられたら消え、状態の値に戻る
    private(set) var requested: [Control: AnyHashable] = [:]
    /// 失敗した操作と、その文言。同じ操作をもう一度送るまで残す
    private(set) var failures: [Control: String] = [:]
    /// 設定温度の −/+ を押して、まだ送っていないもの（押し終えるのを待っている。`stepSetpoint`）
    private(set) var settling: Set<Control> = []

    // MARK: -

    static let defaultSetpointRange = 16...30
    /// 設定温度の範囲として選べる値（0xB3 の定義域 0–50℃）
    static let setpointLimits = 0...50
    static let defaultRestoreDelaySeconds = 3
    /// 系統を戻すまでの待ち時間として選べる値（秒）
    static let restoreDelayLimits = 1...10
    static let defaultUnitName = "快適エアリー"

    /// トランスポートと、それに付けたクライアント。1つのトランスポートにクライアントを2つ付けないよう、必ず組で作って組で閉じる
    private struct Link {
        let transport: any EchonetTransport
        let client: EchonetClient
        /// クライアントの `notifications`（INF など）を回すタスク
        let listening: Task<Void, Never>
        let isDemo: Bool
    }

    private let surroundings: Surroundings
    /// 端末に保存するものの読み書き
    private var store: SavedSettings { SavedSettings(defaults: surroundings.defaults) }
    private var link: Link?
    private var connection: AiryConnection?
    private var pollTask: Task<Void, Never>?
    private var refreshAgain = false
    /// 操作が状態を返した回数。読み出しの途中で操作が終わったら、その読み出しの結果は古いかもしれないので使わない
    private var commandsFinished = 0
    /// 操作ごとに、いま送っているものの印。`inFlight`、`requested`、`failures` を触ってよいのは、印を付けた操作だけ
    /// （接続先を変えた後に終わった古い操作が、新しい操作の途中経過を消したり、失敗を付けたりしないように）
    private var commandTokens: [Control: UUID] = [:]
    /// 設定温度の −/+ を押し終えるのを待っているタスクと、その印。押し直したら古いものを取り消し、印の合うものだけが送る
    private var settleTasks: [Control: (token: UUID, task: Task<Void, Never>)] = [:]
    /// 設定を `AiryConnection` に渡しているところ。操作はこれが済んでから送る
    private var optionsUpdate: Task<Void, Never>?
    /// バックグラウンドにいるか。いる間は、ソケットを作り直さない（許可が未決定だと、ダイアログも出ずに拒否される。TN3179）
    private var inBackground = false
    private var started = false
    /// 探しているタスク。選んだ、デモにした、バックグラウンドに入った、で止める
    private var scanTask: Task<Void, Never>?
    /// 何回目に探しているか。止めた後に届いた古い途中経過や結果を、いまのものと取り違えないように
    private var scanRun = 0
    /// 探し直したときのネットワーク（`LocalNetwork.signature`）。同じネットワークでは、前面にいる間に1回しか探し直さない
    private var refindTriedOn: String?
    /// 利用者が「探し直す」を押した。1回だけ、上の制限を越えて探し直す
    private var refindRequested = false
    /// 読み出しが許可に止められたので、許可されるのを待っているタスク（`watchForAccess`）
    private var accessWatch: Task<Void, Never>?

    init(surroundings: Surroundings = .app) {
        self.surroundings = surroundings
        let store = SavedSettings(defaults: surroundings.defaults)
        address = store.address
        demo = store.demo
        if let bounds = store.setpointBounds, Self.isUsableRange(lower: bounds.lower, upper: bounds.upper) {
            setpointRange = bounds.lower...bounds.upper
        } else {
            setpointRange = Self.defaultSetpointRange
        }
        restoresChannelsAfterPowerOn = store.restoresChannelsAfterPowerOn
        restoreDelaySeconds = store.restoreDelaySeconds.flatMap { Self.restoreDelayLimits.contains($0) ? $0 : nil } ?? Self.defaultRestoreDelaySeconds
        // デモの偽のエアリーは start() で確かめてから入れる
        roster = store.roster
        if !demo, let saved = roster.selected {
            identity = saved
            names = store.names(for: saved)
        }
    }

    /// 切り替えられるエアリー（覚えているもの。選んでいる1台も入る）。デモでは空
    var units: [AiryIdentity] { demo ? [] : roster.units }

    /// 切り替える先があるか（エアリーが2台ある家）
    var canSwitchUnit: Bool { !demo && roster.hasChoice }

    /// エアリーの画面を出すか（出さなければ、エアリーを探す最初の画面）
    var showingUnit: Bool { demo || identity != nil }

    /// 応答が無いときに、同じ Wi-Fi の中を探し直せるか。設定のキーが IP から作ったものなら、動いた先では別のキーになるので探せない
    var canFindAgain: Bool { !demo && identity?.keySurvivesAddressChange == true }

    var unitName: String {
        let name = names.unit.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        return identity.map { defaultUnitName(of: $0) } ?? Self.defaultUnitName
    }

    /// 覚えているエアリーの呼び名。付けた名前、無ければ「快適エアリー」（2台以上を覚えていれば、一覧の順の番号を添える）
    func unitName(of unit: AiryIdentity) -> String {
        if unit.settingsKey == identity?.settingsKey { return unitName }
        let name = store.names(for: unit).unit.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? defaultUnitName(of: unit) : name
    }

    /// 名前を付けていないときの呼び名
    private func defaultUnitName(of unit: AiryIdentity) -> String {
        guard canSwitchUnit, let number = roster.number(of: unit.settingsKey) else { return Self.defaultUnitName }
        return "\(Self.defaultUnitName) \(number)"
    }

    /// 利用者が付けた系統の名前。付けていなければ nil
    func channelName(_ index: Int) -> String? {
        let name = (names.channels[String(index)] ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// 送っている間は送った値を、そうでなければ `actual` を返す
    ///
    /// 送っていないときに `nil as? Value` と書くと、`Value` が Optional のときに「nil への変換に成功」して nil が返る。
    /// だから先に、送っているかを見る
    func shown<Value>(_ control: Control, _ actual: Value) -> Value {
        guard let value = requested[control] else { return actual }
        return (value.base as? Value) ?? actual
    }

    /// 画面に出している値が、まだ機器で確かめていない値か（送る前か、送っている）
    func isUnconfirmed(_ control: Control) -> Bool {
        settling.contains(control) || inFlight.contains(control)
    }

    /// 系統のタイルの「運転」の切り替えに出す位置。送っている間は送った側、そうでなければ機器の値
    /// （キープと知らない値は OFF の側。`AiryOperation.runSwitchIsOn`）。
    /// 切り替えると `send(.operation(on:))` で、ON なら 0x31、OFF なら 0x30 を書く
    func runSwitch(of channel: AiryChannel) -> Bool {
        shown(.channel(channel.index, .operation), channel.operation.runSwitchIsOn)
    }

    // MARK: - 起動と前面・背面

    /// 起動したときに1回。デモで終わっていたら、デモの偽のエアリーを用意する。本物のエアリーには `becameActive` でつなぐ
    func start() async {
        guard !started else { return }
        started = true
        if demo {
            await enterDemo()
        }
    }

    /// 前面に来た。つながっていなければつなぎ、すぐに読み出して、あとは `pollInterval` ごとに読み出す
    func becameActive() {
        inBackground = false
        if connection == nil, !demo, let identity {
            connect(identity)
        }
        guard pollTask == nil else { return }
        let interval = surroundings.pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled, let model = self {
                await model.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// 前面ではなくなった（ほかのアプリの上のダイアログ、コントロールセンターなど）。定期の読み出しを止める
    func becameInactive() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// バックグラウンドに入った。読み出しを止め、本物のエアリーへのソケットを閉じる（前面に戻ったら作り直す）
    ///
    /// まだ送っていない設定温度は送らずに捨て、読んだ値に戻して失敗として出す
    /// （閉じたソケットでは送れないし、戻ってきたときに、離れる前の操作を黙って送らないように）
    func wentToBackground() {
        becameInactive()
        dropSettlingSetpoints(failure: "送る前にアプリを離れたので、送りませんでした")
        inBackground = true
        if scanning != nil {
            stopScanning()
            scanOutcome = .interrupted
        }
        // 次に前面に来たら、同じネットワークでも、もう1回だけ探し直してよい
        refindTriedOn = nil
        // 許可はバックグラウンドでは見ない（未決定のまま LAN に触ると、ダイアログも出ずに拒否される。TN3179）。前面に戻って読めなければ、また待つ
        stopWatchingForAccess()
        if link?.isDemo == false {
            closeLink()
        }
    }

    // MARK: - 探す

    /// この端末の Wi-Fi のサブネットを聞いて回り、快適エアリーを探す（CLAUDE.md「発見」。ユニキャストだけで、multicast entitlement は要らない）
    ///
    /// 聞くのは、この端末のアドレスを含む /24 まで（`LocalNetwork.sweep`）。アドレスごとの調べ方は IP の確認と同じ（`AiryDiscovery.scan`）で、
    /// 送るのは Get だけ。見つかったものは、探している間にも `found` に並べる。
    /// 聞いて回る前に、ローカルネットワークの許可を待つ（`waitForLANAccess`。許可のダイアログはそこで出る）。
    /// ダイアログの裏で送った Get は、断られたのか届かなかったのか分からずに失われるので。
    /// それでも、このプロセスで最初に LAN に問い合わせたのがこれで、1台も見つからなければ（送れなかったときも）、少し待って1回だけ探し直す（`probe` と同じ）。
    /// 探している間にもう一度呼ばれたら、いま探しているタスクを返す
    @discardableResult
    func startScan() -> Task<Void, Never> {
        if let scanTask { return scanTask }
        scanRun += 1
        let run = scanRun
        scanOutcome = nil
        found = []
        let task = Task { await scan(run: run) }
        scanTask = task
        return task
    }

    private func scan(run: Int) async {
        let sweep = LocalNetwork.sweep(surroundings.networkInterfaces())
        guard !sweep.isEmpty else {
            finishScan(.noWiFi, run: run)
            return
        }
        let client: EchonetClient
        do {
            client = try realLink().client
        } catch {
            finishScan(.failed(Self.message(error)), run: run)
            return
        }
        let update: @MainActor (SweepEvent) -> Void = { [weak self] event in
            guard let self, self.scanRun == run else { return }
            switch event {
            case .progress(let progress):
                self.scanning?.done = progress.done
            case .found(let identity):
                if !self.found.contains(identity) {
                    self.found.append(identity)
                }
            }
        }
        scanning = SweepProgress(subnets: sweep.subnets, total: sweep.hosts.count)
        // 止められた（選んだ、デモにした、バックグラウンドに入った）なら、止めた側が結果を出している
        let allowed = await waitForLANAccess(while: { [weak self] in self?.scanRun == run }) { [weak self] blocked in
            if self?.scanRun == run { self?.waitingForPermission = blocked }
        }
        guard allowed else { return }
        guard scanRun == run, link?.client === client, !Task.isCancelled else { return }
        var tally = await self.sweep(sweep.hosts, client: client, update: update).tally
        if !askedTheLANBefore, found.isEmpty, scanRun == run, link?.client === client, !Task.isCancelled {
            scanning = SweepProgress(subnets: sweep.subnets, total: sweep.hosts.count, retrying: true)
            try? await Task.sleep(for: surroundings.retryDelay)
            if scanRun == run, link?.client === client, !Task.isCancelled {
                tally = await self.sweep(sweep.hosts, client: client, update: update).tally
            }
        }
        // 止められた（選んだ、デモにした、バックグラウンドに入った）。結果はもう出さない
        guard scanRun == run, !Task.isCancelled else { return }
        guard link?.client === client else {
            finishScan(.interrupted, run: run)
            return
        }
        askedTheLANBefore = true
        if !found.isEmpty {
            finishScan(.found(found.count), run: run)
        } else if let tally, tally.total > 0, tally.unsent == tally.total {
            finishScan(.sendFailed, run: run)
        } else {
            finishScan(.nothing(answered: tally?.answered ?? 0), run: run)
        }
    }

    private func finishScan(_ outcome: ScanOutcome, run: Int) {
        guard scanRun == run else { return }
        scanning = nil
        scanTask = nil
        scanOutcome = outcome
    }

    /// 探すのをやめる。送った Get は応答かタイムアウトまで待つが（`EchonetClient`）、新しいアドレスには聞かず、途中経過も結果も出さない。
    /// 許可を待っていたら、待つのもやめる
    private func stopScanning() {
        scanTask?.cancel()
        scanTask = nil
        scanRun += 1
        scanning = nil
        waitingForPermission = false
    }

    /// 聞いて回っている間に届くもの
    private enum SweepEvent: Sendable {
        case progress(AiryScanProgress)
        case found(AiryIdentity)
    }

    /// `hosts` を聞いて回る（`AiryDiscovery.scan`）。途中経過と見つかったものは、届いた順にメインアクターの上で `update` に渡す。
    /// 返すのは、見つかったもの（IP の順）と、最後の途中経過（送れなかった数などの集計）
    private func sweep(
        _ hosts: [IPv4Host], client: EchonetClient, retriesFirstGet: Bool = false, until: (@Sendable (AiryIdentity) -> Bool)? = nil,
        update: @escaping @MainActor (SweepEvent) -> Void
    ) async -> (found: [AiryIdentity], tally: AiryScanProgress?) {
        let (events, continuation) = AsyncStream.makeStream(of: SweepEvent.self)
        // 呼び出し側の途中経過は、聞いて回るタスクの上で呼ばれる。ここで順番どおりにメインアクターへ渡す
        let applying = Task { @MainActor () -> AiryScanProgress? in
            var last: AiryScanProgress?
            for await event in events {
                if case .progress(let progress) = event {
                    last = progress
                }
                update(event)
            }
            return last
        }
        let found = await AiryDiscovery.scan(
            hosts: hosts, client: client,
            concurrency: surroundings.scanConcurrency, timeout: surroundings.scanTimeout, retriesFirstGet: retriesFirstGet,
            progress: { continuation.yield(.progress($0)) },
            found: { continuation.yield(.found($0)) },
            until: until
        )
        continuation.finish()
        return (found, await applying.value)
    }

    // MARK: - 確かめる（「詳しい設定」）

    /// 入力欄のアドレスにユニキャストで問い合わせ、快適エアリーかを確かめる（`AiryConnection.probe`）
    ///
    /// 送る前に、ローカルネットワークの許可を待つ（`waitForLANAccess`。`startScan` と同じ）。
    /// それでも、このプロセスで最初に LAN に問い合わせたのがこの確認で、応答が無ければ（送れなかったときも）、少し待って1回だけ確かめ直す。
    /// 確かめている間（許可を待っている間も）にバックグラウンドに入ってソケットを閉じたら、閉じたソケットの送信エラーを許可の問題として出さず、`interrupted` にする
    func probe() async {
        guard !probing else { return }
        let typed = Self.normalizedAddress(address)
        if typed != address {
            address = typed
        }
        guard let host = Self.usableHost(typed) else {
            probeOutcome = .invalidAddress
            return
        }
        probing = true
        retrying = false
        probeOutcome = nil
        defer {
            probing = false
            retrying = false
        }
        let client: EchonetClient
        do {
            client = try realLink().client
        } catch {
            probeOutcome = .failed(Self.message(error))
            return
        }
        let allowed = await waitForLANAccess(while: { true }) { [weak self] blocked in self?.waitingForPermission = blocked }
        guard allowed, link?.client === client else {
            probeOutcome = .interrupted
            return
        }
        var outcome = await Self.probe(host, client: client)
        if !askedTheLANBefore, Self.worthRetrying(outcome), link?.client === client {
            retrying = true
            try? await Task.sleep(for: surroundings.retryDelay)
            if link?.client === client {
                outcome = await Self.probe(host, client: client)
            }
        }
        guard link?.client === client else {
            probeOutcome = .interrupted
            return
        }
        askedTheLANBefore = true
        probeOutcome = outcome
    }

    /// 見つけたか確かめたエアリーを使うことにする。保存して、すぐに読み出す。探している途中なら、探すのをやめる。
    /// 探して何台も見つかっていたら、選ばなかったものも覚えて、後から切り替えられるようにする（`selectUnit`）
    func use(_ chosen: AiryIdentity) async {
        stopScanning()
        roster.choose(chosen, among: found)
        clearSetup()
        refindTriedOn = nil
        saveRoster()
        address = chosen.host.description
        identity = chosen
        names = store.names(for: chosen)
        resetState()
        connect(chosen)
        await refresh()
    }

    /// 覚えている別のエアリーに切り替える（エアリーが2台ある家）。すぐに読み出す。
    ///
    /// 読むのも操作するのも、選んでいる1台だけ（同じ IP に2台いる見え方でも、1台に応答待ち1件の決まりを守れる）。
    /// 接続（`AiryConnection`）は作り直すので、主電源を切る前の系統の控えは捨てる。送る前の設定温度も捨てる
    func selectUnit(_ other: AiryIdentity) async {
        guard !demo, other.settingsKey != identity?.settingsKey, let chosen = roster.select(key: other.settingsKey) else { return }
        saveRoster()
        refindTriedOn = nil
        address = chosen.host.description
        identity = chosen
        names = store.names(for: chosen)
        connection = nil
        resetState()
        connect(chosen)
        await refresh()
    }

    /// 接続先を変える。覚えているエアリーをすべて忘れて、最初の画面に戻る。入力欄のアドレスと名前は残す
    func changeUnit() {
        roster.forgetAll()
        saveRoster()
        identity = nil
        connection = nil
        names = UnitNames()
        clearSetup()
        resetState()
    }

    /// 最初の画面の結果（探した、確かめた）を消す
    private func clearSetup() {
        scanOutcome = nil
        found = []
        probeOutcome = nil
    }

    /// 覚えている一覧と、選んでいる1台を保存する
    private func saveRoster() {
        store.roster = roster
    }

    // MARK: - デモ

    /// デモ（偽のエアリー）に切り替える。偽のエアリーはプロセス内にいて、家の LAN には何も送らない
    func enterDemo() async {
        stopScanning()
        clearSetup()
        closeLink()
        resetState()
        demo = true
        store.demo = true
        do {
            let link = open(try surroundings.makeDemoTransport(), isDemo: true)
            self.link = link
            // 本物と同じ手順で確かめる（0xD6、0x8A、0x9F、0x8D）
            let found = try await AiryConnection.probe(FakeAiryTransport.defaultDeviceHost, client: link.client)
            guard demo, self.link?.client === link.client, let first = found.first else { return }
            identity = first
            names = store.names(for: first)
            connection = AiryConnection(identity: first, client: link.client, options: connectionOptions)
            await refresh()
        } catch {
            readProblem = .other(Self.message(error))
        }
    }

    /// デモを終える。保存してあるエアリーがあれば、そちらに戻る
    func leaveDemo() async {
        closeLink()
        resetState()
        demo = false
        store.demo = false
        identity = roster.selected
        if let identity {
            names = store.names(for: identity)
            connect(identity)
            await refresh()
        } else {
            names = UnitNames()
        }
    }

    // MARK: - 読み出し

    /// 公式アプリと同じ 12 個を読み出す。読み出し中に呼ばれたら、終わってからもう1回読む
    ///
    /// 前にソケットを作れなかった（bind の失敗など）ときは、ここで作り直す（「読み直す」、引っ張って更新、定期の読み出しのどれからでも立ち直る）。
    /// 応答が無いか送れなければ、まずローカルネットワークの許可に止められていないかを見る。止められていれば、探し直さずに
    /// 許可を待ち、許可されたらすぐ読み直す（`watchForAccess`。ダイアログの裏で探し直すと、見つからずに前面にいる間の1回を使ってしまう）。
    /// 止められていなくて応答が無ければ、IP アドレスが変わっていないかを同じ Wi-Fi の中で探し、見つけたらつなぎ直して読み直す（`findMovedAiry`）
    func refresh() async {
        if connection == nil, !demo, !inBackground, let identity {
            connect(identity)
            if connection != nil {
                readProblem = nil
            }
        }
        guard connection != nil else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        repeat {
            refreshAgain = false
            guard let polled = connection, let problem = await pollOnce() else { continue }
            // 許可に止められているかを確かめ終えるまでは、前の帯（許可を待っている、など）をそのまま出しておく
            var blocked = false
            if problem.mayBeThePermission, !Task.isCancelled {
                blocked = await lanIsBlocked()
            }
            guard polled === connection else { continue }  // 確かめている間に接続先が変わった
            if blocked {
                readProblem = .localNetworkBlocked
                watchForAccess()
                continue
            }
            readProblem = problem
            if problem == .noResponse, !Task.isCancelled, await findMovedAiry() {
                refreshAgain = true  // 動いた先から読む
            }
        } while refreshAgain && !Task.isCancelled
        refreshing = false
        refindRequested = false  // 「探し直す」は、この読み出しで使った（読めたか、探したか、探せる相手ではなかった）
        if refreshAgain {
            // 読んでいたタスクが取り消された（前面でなくなった）間に、ほかから読み直しを頼まれていた（前面に戻った、操作が終わった）。
            // 頼んだ側はもう待っていないので、取り消されていないタスクで読む
            refreshAgain = false
            Task { await self.refresh() }
        }
    }

    /// 1回読む。読めたら状態を入れ替えて nil を、読めなければ理由を返す（`readProblem` に入れるのは呼ぶ側）。
    /// 取り消されたときと、読んでいる間に接続先が変わったときも nil
    private func pollOnce() async -> ReadProblem? {
        guard let connection else { return nil }
        let finishedBefore = commandsFinished
        do {
            var polled = try await connection.poll()
            // どれがベースの系統か（0xF2）は、つないでから1回だけ読む。読めなくても、読み出しは失敗にしない
            do {
                polled = try await connection.readLayout()
            } catch is CancellationError {
                return nil
            } catch {}
            // ピークカット（0xF9）は、全体のシートを開いている間だけ読む。読めなくても、読み出しは失敗にしない
            if watchesPeakCut {
                do {
                    polled = try await connection.readPeakCut()
                } catch is CancellationError {
                    return nil
                } catch {}
            }
            guard connection === self.connection else { return nil }
            readProblem = nil
            refindOutcome = nil
            refindRequested = false
            lastUpdated = AppClock.now()
            guard commandsFinished == finishedBefore else {
                // 読んでいる間に操作が終わった。読んだ値のほうが古いかもしれないので、読み直す
                refreshAgain = true
                return nil
            }
            unit = polled
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            guard connection === self.connection else { return nil }
            return Self.readProblem(error)
        }
    }

    // MARK: - ピークカット

    /// 全体のシートを開いている間は、定期の読み出しのたびにピークカット（0xF9）も読む。開いたときは、すぐに読む。
    /// ピークカットは壁のリモコンで変えても INF が来ないので、読むしかない。ふだんの読み出しは公式アプリと同じ 12 個のままにする
    func watchPeakCut(_ on: Bool) {
        guard watchesPeakCut != on else { return }
        watchesPeakCut = on
        if on {
            Task { await refresh() }
        }
    }

    // MARK: - 診断情報

    /// 診断情報を作る（`DiagnosticsReport`）。快適エアリーから、個体や家が分かるもの以外の値を読み込む。状態は変えない
    func makeDiagnostics(now: Date = .now) async -> DiagnosticsOutcome {
        guard let connection else { return .failed("快適エアリーにつながっていません。読み込めるようになってから、もう一度お試しください。") }
        do {
            let diagnostics = try await connection.diagnose()
            let context = DiagnosticsReport.Context(
                created: now, app: DiagnosticsReport.appVersion, device: DiagnosticsReport.deviceText, demo: demo,
                updates: updateMode(at: now).text, setpointRange: setpointRange
            )
            return .ready(DiagnosticsReport.text(diagnostics, context))
        } catch is CancellationError {
            return .failed("中止しました。")
        } catch {
            return .failed(Self.message(error))
        }
    }

    // MARK: - 探し直す（IP アドレスが変わったエアリー）

    /// 「探し直す」: 保存したアドレスを読み直し、それでも応答が無ければ、前面にいる間は1回という制限を越えて、同じ Wi-Fi の中を探し直す
    func findAgain() async {
        refindRequested = true
        await refresh()
    }

    /// 知らせ（`notice`）を消す
    func dismissNotice() {
        notice = nil
    }

    /// 保存したエアリーが応答しないとき、IP アドレスが変わっていないかを、同じ Wi-Fi の中で探す。見つけてつなぎ直したら true
    ///
    /// エアリーのアドレスは DHCP で配られるので、停電やルーターの入れ直しで変わることがある。MAC アドレスは読めないので、
    /// 設定のキー（0x8D、無ければノードの 0x83 のハッシュ。`AiryIdentity`）が同じエアリーを探し（`AiryDiscovery.find`）、
    /// 見つけたら、そのアドレスを保存して知らせる。名前はキーで引くので、そのまま残る。
    /// 聞くのは、保存したアドレスを含むサブネットにこの端末がいるときの、この端末のまわりの /24 だけ（`LocalNetwork.sweep(near:on:)`）。
    /// 外出先の Wi-Fi（ほかのサブネット）や携帯だけのときは探さない。ただし、よその LAN がたまたま同じサブネット（ルーターの既定のままの、よくある範囲）だと
    /// 見分けられず、そこで1回探す（SSID もゲートウェイの MAC も読めない）。
    ///
    /// 繰り返さない: 前面にいる間に、同じネットワークでは1回だけ（バックグラウンドから戻るか、ネットワークが変わるか、「探し直す」を押すまで）。
    /// 見つからなければ、応答が無いことをそのまま出す。デモ、バックグラウンド、IP から作ったキー（動いた先では別のキーになる）では探さない。
    /// 探している間は、応答が無いことを出さない（まだ決まっていないので）。途中で前面でなくなって止めたときは、次に読むときにまた探す
    private func findMovedAiry() async -> Bool {
        guard !demo, !inBackground, let identity, identity.keySurvivesAddressChange,
              let connection, let link, !link.isDemo else { return false }
        let interfaces = surroundings.networkInterfaces()
        let signature = LocalNetwork.signature(of: interfaces)
        let asked = refindRequested
        refindRequested = false
        guard asked || refindTriedOn != signature else { return false }
        refindTriedOn = signature
        let sweep = LocalNetwork.sweep(near: identity.host, on: interfaces)
        guard !sweep.isEmpty else {
            refindOutcome = .notOnTheSameNetwork
            return false
        }
        let failure = readProblem
        readProblem = nil
        refindOutcome = nil
        refinding = SweepProgress(subnets: sweep.subnets, total: sweep.hosts.count)
        defer { refinding = nil }
        let key = identity.settingsKey
        // 1回しか探さないので、各アドレスへの最初の Get も1回送り直す（`AiryDiscovery.find` と同じ。0xD6 が1つ落ちただけで見逃さないように）
        let found = await self.sweep(sweep.hosts, client: link.client, retriesFirstGet: true, until: { $0.settingsKey == key }) { [weak self] event in
            if case .progress(let progress) = event {
                self?.refinding?.done = progress.done
            }
        }.found
        // 探している間に接続先が変わった（デモにした、選び直した、バックグラウンドでソケットを閉じた）
        guard connection === self.connection, self.identity == identity else { return false }
        // 通りがかりに見えた、覚えているほかのエアリーのアドレスも直しておく（探すのは、選んでいる1台が見つかったところでやめる）
        if roster.relocate(found) {
            saveRoster()
        }
        guard let moved = found.first(where: { $0.settingsKey == key }) else {
            if Task.isCancelled {
                refindTriedOn = nil
            } else {
                refindOutcome = .notFound
            }
            readProblem = failure
            return false
        }
        if moved.host != identity.host {
            self.identity = moved
            address = moved.host.description
            self.connection = AiryConnection(identity: moved, client: link.client, options: connectionOptions)
            notice = "快適エアリーの IP アドレスが \(moved.host) に変わっていたので、つなぎ直しました"
        }
        return true
    }

    // MARK: - ローカルネットワークの許可

    /// 許可を確かめるときに接続を向ける相手（この端末の LAN のサブネットの誰か。`LocalNetwork.neighbour(on:)`）。LAN につながっていなければ nil
    private func accessProbeHost() -> IPv4Host? {
        surroundings.networkInterfaces().lazy.compactMap(LocalNetwork.neighbour(on:)).first
    }

    /// ローカルネットワークの許可を待つ（BD Bridge の `LocalNetwork.waitForAccess` と同じ考え方）。
    /// 止められている間は `blocked(true)` を呼び、`Surroundings.accessRecheck` ごとに見直す。終わるときに `blocked(false)`。時間の制限は置かない
    /// （ダイアログにどれだけかけてもよいし、「設定」アプリへ行って戻ってきてもよい。バックグラウンドに入ったらやめる）。
    ///
    /// 通れるなら true。許可と関係なく通れないとき、確かめられなかったとき（LAN が無い、答えが無い）も true にし、そのまま送ってみる
    /// （応答が無ければ、これまでどおり応答が無いと出す）。待つのをやめた（`stillWanted` が false になった、取り消された、
    /// バックグラウンドに入った）なら false
    private func waitForLANAccess(
        while stillWanted: @MainActor () -> Bool, blocked: @MainActor (Bool) -> Void
    ) async -> Bool {
        guard let host = accessProbeHost() else { return stillWanted() }
        var wasBlocked = false
        defer {
            if wasBlocked { blocked(false) }
        }
        while stillWanted(), !inBackground, !Task.isCancelled {
            guard await surroundings.lanAccess(host) == .blocked else { break }
            guard stillWanted(), !inBackground, !Task.isCancelled else { return false }
            if !wasBlocked {
                wasBlocked = true
                blocked(true)
            }
            try? await Task.sleep(for: surroundings.accessRecheck)
        }
        return stillWanted() && !inBackground && !Task.isCancelled
    }

    /// 読み出しが応答を得られなかったのは、ローカルネットワークの許可に止められているからか（1回見る）。
    /// デモ、バックグラウンド、LAN が無いときは見ない（false）
    private func lanIsBlocked() async -> Bool {
        guard !demo, !inBackground, link?.isDemo == false, let host = accessProbeHost() else { return false }
        return await surroundings.lanAccess(host) == .blocked
    }

    /// 許可されるのを待って読み直す（読み出しが許可に止められたとき）。前面にいる間だけ見続ける。
    /// 「許可」を選ぶか「設定」アプリで ON にするのは、読み直してほしいということなので、次の定期の読み出しまで待たせない
    private func watchForAccess() {
        guard accessWatch == nil else { return }
        accessWatch = Task { [weak self] in
            guard let self else { return }
            // 止められていることは `readProblem` で出している
            let allowed = await self.waitForLANAccess(while: { [weak self] in self?.readProblem == .localNetworkBlocked }, blocked: { _ in })
            guard !Task.isCancelled else { return }
            self.accessWatch = nil
            if allowed {
                await self.refresh()
            }
        }
    }

    private func stopWatchingForAccess() {
        accessWatch?.cancel()
        accessWatch = nil
    }

    // MARK: - 操作

    /// 主電源
    @discardableResult
    func setPower(_ on: Bool) -> Task<Void, Never> {
        perform(.power, requesting: on) { try await $0.setPower(on) }
    }

    /// 運転モード（暖房、冷房、除湿の弱・中・強）
    @discardableResult
    func setMode(_ setting: AiryModeSetting) -> Task<Void, Never> {
        perform(.mode, requesting: setting) { try await $0.setMode(setting) }
    }

    /// おでかけ
    @discardableResult
    func setAway(_ on: Bool) -> Task<Void, Never> {
        perform(.away, requesting: on) { try await $0.setAway(on) }
    }

    /// 系統 `channel` の人感連動
    @discardableResult
    func setMotionSensor(_ on: Bool, of channel: Int) -> Task<Void, Never> {
        perform(.motionSensor(channel), requesting: on) { try await $0.setMotionSensor(on, of: channel) }
    }

    /// おすすめタイマーの時間帯。渡した宛先（系統と運転モード）の分だけを変えて、1回で送る
    @discardableResult
    func setTimerSchedules(_ schedules: [AiryTimerTarget: AiryTimerSchedule]) -> Task<Void, Never> {
        guard !schedules.isEmpty else { return Task {} }
        return perform(.timerSchedule, requesting: schedules) { try await $0.setTimerSchedules(schedules) }
    }

    /// 系統 `channel` への操作（運転 ON/OFF、設定温度、風量、おすすめタイマー）。キープは書かない
    @discardableResult
    func send(_ command: AiryChannelCommand, to channel: Int) -> Task<Void, Never> {
        perform(.channel(channel, command.control), requesting: command.requestedValue) {
            try await $0.send(command, to: channel)
        }
    }

    /// 設定温度を 1℃ 上げる（`delta` が 1）か下げる（−1）。タイルの −/+ と、VoiceOver の上下のスワイプが使う
    ///
    /// 画面の値（`requested`）はすぐに変えるが、すぐには送らない。押し終えてから（`Surroundings.setpointSettle`、アプリでは 0.8 秒）、
    /// 最後の値を1回だけ送る（押した回数だけ 0xF1 を読み直して書かないように。機器から読んだ値に戻っていれば送らない）。
    /// 送る前の値は、定期の読み出しや INF では上書きしない（`shown` は `requested` を先に見る）。続けて押すと、送る前の値から動かす。
    /// 送った後は読み直した値を出し、失敗したら機器から読んだ値に戻して失敗を出す（`perform`）。送っている間に押しても何もしない
    func stepSetpoint(of channel: AiryChannel, by delta: Int) {
        let control = Control.channel(channel.index, .setpoint)
        guard connection != nil, !inFlight.contains(control) else { return }
        let current = shown(control, channel.setpoint)
        guard let target = setpointTarget(from: current, by: delta) else { return }
        requested[control] = target
        failures[control] = nil
        settling.insert(control)
        settleTasks[control]?.task.cancel()
        let token = UUID()
        let settle = surroundings.setpointSettle
        let task = Task { [weak self] in
            do {
                try await settle()
            } catch {
                return  // 取り消された（続けて押された、バックグラウンドに入った、接続先が変わった）
            }
            self?.sendSettledSetpoint(target, to: channel.index, token: token)
        }
        settleTasks[control] = (token, task)
    }

    /// 押し終えた設定温度を送る。印が合わなければ（後から押された、捨てられた）何もしない
    ///
    /// 押し終えた値が機器から読んだ値と同じなら（+ と − で元に戻した、など）送らない。
    /// 0xF1 は読み直してから書くが、読み直しと書き込みの間に機器が運転状態を切り替えることがあるので、何も変えない書き込みはしない
    private func sendSettledSetpoint(_ target: Int, to channel: Int, token: UUID) {
        let control = Control.channel(channel, .setpoint)
        guard settleTasks[control]?.token == token else { return }
        settleTasks[control] = nil
        settling.remove(control)
        if target == unit?.channels.first(where: { $0.index == channel })?.setpoint {
            requested[control] = nil
            return
        }
        guard connection != nil, !inFlight.contains(control) else {
            requested[control] = nil
            failures[control] = "快適エアリーにつながっていないので、送りませんでした"
            return
        }
        send(.setpoint(target), to: channel)
    }

    /// まだ送っていない設定温度を捨てて、機器から読んだ値に戻す。`failure` があれば、失敗として出す
    private func dropSettlingSetpoints(failure: String?) {
        for (control, pending) in settleTasks {
            pending.task.cancel()
            requested[control] = nil
            if let failure {
                failures[control] = failure
            }
        }
        settleTasks = [:]
        settling = []
    }

    /// `current` から `delta` だけ動かした設定温度。範囲の外に出るなら範囲の端に寄せ、`delta` と逆向きになるか動かないなら nil
    ///
    /// 範囲の外の値（壁のリモコンで入れたものなど）からでも、範囲に近づく向きには動かせる
    func setpointTarget(from current: Int, by delta: Int) -> Int? {
        let target = min(max(current + delta, setpointRange.lowerBound), setpointRange.upperBound)
        guard target != current, (target - current).signum() == delta.signum() else { return nil }
        return target
    }

    /// 送って、確かめた状態で画面を更新し、そのあと全体を読み直す。同じ操作を送っている間は、重ねて送らない
    ///
    /// 途中で接続先が変わったら（デモを終えた、など）、結果は新しい接続先の画面に出さない
    private func perform(
        _ control: Control, requesting value: AnyHashable,
        _ body: @escaping @MainActor (AiryConnection) async throws -> AiryUnit
    ) -> Task<Void, Never> {
        guard let connection, !inFlight.contains(control) else { return Task {} }
        let token = UUID()
        commandTokens[control] = token
        inFlight.insert(control)
        requested[control] = value
        failures[control] = nil
        let pendingOptions = optionsUpdate
        return Task {
            // 直前に変えた設定（設定温度の範囲など）が届いてから送る
            await pendingOptions?.value
            do {
                let confirmed = try await body(connection)
                if connection === self.connection {
                    merge(confirmed)
                    commandsFinished += 1
                }
            } catch is CancellationError {
                // 何もしない
            } catch {
                if commandTokens[control] == token {
                    failures[control] = Self.message(error)
                }
            }
            if commandTokens[control] == token {
                commandTokens[control] = nil
                inFlight.remove(control)
                requested[control] = nil
            }
            guard connection === self.connection else { return }
            await refresh()
        }
    }

    /// INF や操作の結果を取り込む。操作は書いた EPC しか読み直さないので、ほかの値は前のものを残す
    private func merge(_ updated: AiryUnit) {
        guard var current = unit, current.identity == updated.identity else {
            unit = updated
            return
        }
        current.properties.merge(updated.properties) { $1 }
        unit = current
    }

    // MARK: - 名前と範囲

    func setUnitName(_ name: String) {
        names.unit = name
        saveNames()
    }

    func setChannelName(_ name: String, for index: Int) {
        names.channels[String(index)] = name
        saveNames()
    }

    /// 設定温度の範囲を変える。下限が上限より小さく、0–50℃ の中にあるときだけ受け付ける
    func setSetpointRange(lower: Int, upper: Int) {
        guard Self.isUsableRange(lower: lower, upper: upper) else { return }
        setpointRange = lower...upper
        store.setpointBounds = (lower, upper)
        applyOptions()
    }

    /// 主電源を入れた後に系統を戻すかを変える
    func setRestoresChannelsAfterPowerOn(_ on: Bool) {
        restoresChannelsAfterPowerOn = on
        store.restoresChannelsAfterPowerOn = on
        applyOptions()
    }

    /// 系統を戻すまでの待ち時間を変える。`restoreDelayLimits` の中だけ受け付ける
    func setRestoreDelay(seconds: Int) {
        guard Self.restoreDelayLimits.contains(seconds) else { return }
        restoreDelaySeconds = seconds
        store.restoreDelaySeconds = seconds
        applyOptions()
    }

    static func isUsableRange(lower: Int, upper: Int) -> Bool {
        lower < upper && setpointLimits.contains(lower) && setpointLimits.contains(upper)
    }

    private func saveNames() {
        guard let identity else { return }
        store.setNames(names, for: identity)
    }

    // MARK: - 下請け

    /// 設定から作る `AiryConnection` の設定。ここに無いもの（OPC の上限、0xF1 を書く長さ）は既定値のまま
    private var connectionOptions: AiryConnection.Options {
        AiryConnection.Options(
            setpointRange: setpointRange,
            restoresChannelsAfterPowerOn: restoresChannelsAfterPowerOn,
            restoreDelay: .seconds(restoreDelaySeconds)
        )
    }

    /// 変えた設定を、いまの `AiryConnection` に渡す。作り直さない
    /// （`AiryConnection` が操作を1件ずつにするのはインスタンスの中だけなので、2つあると 0xF1 の読み直しと書き込みが入れ違う）
    private func applyOptions() {
        guard let connection else { return }
        let options = connectionOptions
        let previous = optionsUpdate
        optionsUpdate = Task {
            await previous?.value
            await connection.setOptions(options)
        }
    }

    private func connect(_ identity: AiryIdentity) {
        do {
            let link = try realLink()
            connection = AiryConnection(identity: identity, client: link.client, options: connectionOptions)
        } catch {
            readProblem = .other(Self.message(error))
        }
    }

    /// 本物のエアリーへの口。無ければ作る（デモの口は閉じる）
    private func realLink() throws -> Link {
        if let link, !link.isDemo {
            return link
        }
        closeLink()
        let transport = try surroundings.makeTransport()
        let link = open(transport, isDemo: false)
        self.link = link
        // 通知を受ける設定なら、224.0.23.0 に join する。口を作り直すたび（前面に戻るたび）に見るので、切り替えは次に作るときから効く。
        // join できなくても、読み書きと定期の読み出しは変わらない
        if store.listensForAnnouncements {
            announcementInterfaces = surroundings.joinAnnouncements(transport)
        }
        return link
    }

    private func open(_ transport: any EchonetTransport, isDemo: Bool) -> Link {
        let client = EchonetClient(transport: transport, configuration: surroundings.client)
        // クライアントそのものは握らない（握るとクライアントが解放されず、受信のループも止まらない）
        let notifications = client.notifications
        let listening = Task { [weak self] in
            for await incoming in notifications {
                await self?.take(incoming)
            }
        }
        return Link(transport: transport, client: client, listening: listening, isDemo: isDemo)
    }

    private func closeLink() {
        guard let link else { return }
        link.listening.cancel()
        switch link.transport {
        case let transport as UDPTransport: transport.close()
        case let transport as FakeAiryTransport: transport.finish()
        default: break
        }
        self.link = nil
        connection = nil
        announcementInterfaces = nil
        lastAnnouncement = nil
    }

    /// どの要求にも当たらなかったフレーム。この機器の INF（0xF1 は変わると機器が送ってくる）なら取り込む
    private func take(_ incoming: IncomingFrame) async {
        guard let connection, let updated = await connection.update(with: incoming) else { return }
        guard connection === self.connection else { return }
        // 約 1 分ごとの 0x97 も含めて、このエアリーの INF がマルチキャストで届いたら、通知が届いているとみなす
        if announcementInterfaces ?? 0 > 0, incoming.destination?.isMulticast == true {
            lastAnnouncement = .now
            Announcements.noteTaken(incoming)
        }
        merge(updated)
    }

    /// 通知がこれだけ届かなければ、届いていないとみなす。エアリーは約 1 分ごとに 0x97 の INF を送るので、2 回続けて来なければ届いていない
    static let announcementsStaleAfter: TimeInterval = 150

    /// エアリーの側で変わったことを、いまどう拾っているか（設定画面に出す）。どれであっても、定期の読み出しは続けている
    func updateMode(at now: Date = .now) -> UpdateMode {
        guard let joined = announcementInterfaces else { return .polling }
        guard joined > 0 else { return .couldNotJoin }
        guard let last = lastAnnouncement, now.timeIntervalSince(last) < Self.announcementsStaleAfter else { return .waiting }
        return .announced(last)
    }

    /// 定期の読み出しの間隔（秒）
    var pollSeconds: Int { Int(surroundings.pollInterval.components.seconds) }

    /// エアリーの状態と、操作の途中経過を捨てる
    private func resetState() {
        stopWatchingForAccess()
        dropSettlingSetpoints(failure: nil)
        unit = nil
        lastUpdated = nil
        readProblem = nil
        refindOutcome = nil
        notice = nil
        failures = [:]
        requested = [:]
        inFlight = []
        commandTokens = [:]
    }

    private static func probe(_ host: IPv4Host, client: EchonetClient) async -> ProbeOutcome {
        do {
            return .found(try await AiryConnection.probe(host, client: client))
        } catch AiryError.noResponse {
            return .noResponse
        } catch AiryError.notAnAiry {
            return .notAnAiry
        } catch AiryError.sendFailed(_, let message) {
            return .sendFailed(message)
        } catch {
            return .failed(message(error))
        }
    }

    private static func worthRetrying(_ outcome: ProbeOutcome) -> Bool {
        switch outcome {
        case .noResponse, .sendFailed: true
        default: false
        }
    }

    /// 入力欄の文字を、IPv4 アドレスとして読める形にする。
    /// 日本語入力のままだと、数字やピリオドが全角（「１９２．１６８」）や句点（「192。168」）になることがあるので、半角に直す。前後の空白と改行も取る
    static func normalizedAddress(_ typed: String) -> String {
        let halfwidth = typed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? typed
        return halfwidth
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: "｡", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 確かめる相手として使える IPv4 アドレス。0.0.0.0、マルチキャスト、255.255.255.255 は使わない（ユニキャストだけで確かめる）
    static func usableHost(_ typed: String) -> IPv4Host? {
        guard let host = IPv4Host(typed), host != .any, !host.isMulticast, !host.isLimitedBroadcast else { return nil }
        return host
    }

    /// 3610 をほかのアプリが使っているときの案内（`Surroundings.app` の `makeTransport` を参照）
    static let portInUseMessage =
        "ほかのアプリ（公式アプリ「快適エアリーホームリモコン」など）が、快適エアリーとの通信を使っています。"
        + "そのアプリを App スイッチャーで終了してから、もう一度お試しください。"

    static func message(_ error: any Error) -> String {
        switch error {
        case let error as AiryError: error.userText
        case let error as SocketError where error.code == EADDRINUSE: portInUseMessage
        case let error as SocketError: "通信の準備ができませんでした（\(error.description)）"
        default: String(describing: error)
        }
    }

    private static func readProblem(_ error: any Error) -> ReadProblem {
        switch error {
        case AiryError.noResponse: .noResponse
        case AiryError.sendFailed(_, let message): .sendFailed(message)
        default: .other(message(error))
        }
    }
}

import EchonetLiteKit

/// エアリー1台との読み書き（CLAUDE.md「実装上の制約」「0xF1 の書き方」）
///
/// - 定期の読み出し（`poll`）は、公式アプリと同じ 12 個を1回の Get で読む。Get_SNA で読めなかった EPC は無いものとして扱う
/// - 書き込みは SetC。Set_Res は受け付けたという意味でしかないので、書いた EPC を Get で読み直し、書いた値になっているかを確かめてから状態を返す
/// - 0xF1 と 0xF0 は、書く直前に Get し直し、対象の1バイトだけを変えて、読んだ長さのまま全体を送る
/// - SetC は送り直さない。Get はタイムアウトしたときだけ1回送り直す
/// - 操作と読み出しは1件ずつ順に行う。0xF1 を読んでから書くまでの間に、ほかの操作の書き込みが挟まらないようにする。
///   順番を守るのはこのインスタンスの中だけなので、1台のエアリーに AiryConnection は1つにする（設定を変えるときも作り直さず `setOptions` を使う）
///
/// 送る間隔、タイムアウト、SEOJ は `EchonetClient.Configuration` で決める。
public actor AiryConnection {
    public struct Options: Sendable, Equatable {
        /// 設定温度の範囲。外れた値は送る前に断る。境界値は未確認（docs/investigation.md）
        public var setpointRange: ClosedRange<Int>
        /// 1回の Get にまとめる EPC の数（OPC）の上限。nil なら分けない
        public var maxPropertiesPerGet: Int?
        /// 0xF1 を書く長さ。nil なら読んだ長さ（既定）。短くするのは書き込み長の実験のときだけ（docs/investigation.md）
        public var f1WriteLength: Int?
        /// 主電源を入れた後に、切る前に off だった系統を off に戻す（CLAUDE.md「主電源」）。公式アプリはしない
        public var restoresChannelsAfterPowerOn: Bool
        /// 主電源を入れてから、系統を戻すために 0xF1 を読み直すまでの待ち時間
        public var restoreDelay: Duration
        /// 書いた後に読み直した値が書いた値と違ったとき、もう一度読むまでの待ち時間。
        /// 機器が書き込みを反映するまでに時間がかかるかは確かめていないので、1回だけ待って読み直してから、反映されていないと判断する
        public var recheckDelay: Duration

        public init(
            setpointRange: ClosedRange<Int> = 16...30, maxPropertiesPerGet: Int? = nil, f1WriteLength: Int? = nil,
            restoresChannelsAfterPowerOn: Bool = false, restoreDelay: Duration = .seconds(3), recheckDelay: Duration = .seconds(1)
        ) {
            self.setpointRange = setpointRange
            self.maxPropertiesPerGet = maxPropertiesPerGet
            self.f1WriteLength = f1WriteLength
            self.restoresChannelsAfterPowerOn = restoresChannelsAfterPowerOn
            self.restoreDelay = restoreDelay
            self.recheckDelay = recheckDelay
        }
    }

    public nonisolated let identity: AiryIdentity
    public private(set) var options: Options
    private let client: EchonetClient
    /// これまでに読んだ値。0xF2 は先頭だけ（`AiryF2`）
    private var properties: [UInt8: [UInt8]] = [:]
    /// 0xF2（系統の種類）を読み終えたか（`readLayout`）。応答が無いまま `layoutAttempts` 回読みに行ったときも、読み終えたことにする
    private var askedLayout = false
    private var layoutFailures = 0
    private static let layoutAttempts = 2
    /// このアプリで主電源を切る前の、0xF1 の各グループの運転状態のバイト（`restoresChannelsAfterPowerOn` のときだけ控える）
    ///
    /// 控えは、主電源を切ったと確かめられたときにだけ残し、主電源が入っているのを読んだら捨てる
    /// （壁のリモコンなどで入れられた後は、利用者が系統を変えているかもしれない。古い控えで系統を切らない）
    private var operationBeforePowerOff: [UInt8]?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(identity: AiryIdentity, client: EchonetClient, options: Options = .init()) {
        self.identity = identity
        self.client = client
        self.options = options
    }

    /// これまでに読んだ値からの状態。まだ何も読んでいなければ、項目はどれも nil
    public var unit: AiryUnit { AiryUnit(identity: identity, properties: properties) }

    /// 設定を変える。次の操作から使う（いま行っている操作には効かない）
    public func setOptions(_ options: Options) {
        self.options = options
    }

    // MARK: - 読む

    /// 公式アプリと同じ 12 個（`AiryEPC.pollSet`）を読む。読めなかった EPC は状態から消える
    public func poll() async throws -> AiryUnit {
        try await exclusively {
            let values = try await read(AiryEPC.pollSet)
            for epc in AiryEPC.pollSet {
                properties[epc] = values[epc]
            }
            forgetPowerOffSnapshotIfOn()
            return unit
        }
    }

    /// ピークカット（0xF9）を読む。定期の読み出し（公式アプリと同じ 12 個）には入れず、全体のシートを開いている間だけ、別の Get で読む。
    /// 0xF9 を返さない機器では、状態から消える（`AiryUnit.peakCut` が nil になる）
    public func readPeakCut() async throws -> AiryUnit {
        try await exclusively {
            let values = try await read([AiryEPC.peakCut])
            properties[AiryEPC.peakCut] = values[AiryEPC.peakCut]
            return unit
        }
    }

    /// 系統の種類（0xF2 の先頭。どれがベースの系統か）を読む。公式アプリは、見つけた直後に1回読む。
    ///
    /// 公式アプリと同じく、`F2 F4 F5` を1回の Get で読む（実機が応答すると分かっている形）。
    /// 機器の構成は変わらないので、応答があったら、あとは呼ばれても何も送らない。応答が無ければ、次に呼ばれたときにもう1回だけ読み、
    /// それでも無ければあきらめる（定期の読み出しのたびに待たされないように）。
    /// 0xF2 を返さない機器（Get_SNA）では、ベースの系統が分からないだけで、ほかは同じに動く。
    /// 状態には先頭の 5 バイトしか入れない（その先に製造番号がある。`AiryF2`）
    public func readLayout() async throws -> AiryUnit {
        try await exclusively {
            guard !askedLayout else { return unit }
            let schedules = [AiryEPC.timerSchedulesAB, AiryEPC.timerSchedulesCD]
            let values: [UInt8: [UInt8]]
            do {
                values = try await read([AiryEPC.layout] + schedules)
            } catch AiryError.noResponse {
                layoutFailures += 1
                askedLayout = layoutFailures >= Self.layoutAttempts
                throw AiryError.noResponse
            }
            askedLayout = true
            properties[AiryEPC.layout] = values[AiryEPC.layout].map { AiryF2($0).head }
            for epc in schedules {
                properties[epc] = values[epc]
            }
            return unit
        }
    }

    /// 診断情報（`AiryDiagnostics`）のために、0x9F（Get プロパティマップ）に載っている EPC を読む
    ///
    /// 個体や家が分かる EPC（製造番号など。`AiryDiagnostics.disclosure(of:)`）は、読まない。読んだ値は、状態（`unit`）には入れない。
    /// 1回の Get にまとめるのは、定期の読み出しと同じ 12 個まで（実機が応答すると分かっている数）。
    /// 0x9F が読めなければ `AiryError.unreadable`、無応答なら `AiryError.noResponse`
    public func diagnose() async throws -> AiryDiagnostics {
        try await exclusively {
            do {
                guard let map = try await read([AiryEPC.getMap])[AiryEPC.getMap], let listed = try? PropertyMap.decode(map) else {
                    throw AiryError.unreadable(epc: AiryEPC.getMap)
                }
                let size = min(options.maxPropertiesPerGet ?? Self.diagnosticsGetSize, Self.diagnosticsGetSize)
                let values = try await Self.read(
                    AiryDiagnostics.readable(listed), from: identity.eoj, at: identity.host, client: client, maxPerGet: size
                )
                // ノードプロファイルの 0xD6 は、読めなくても診断情報は作る
                let node = try? await Self.read(
                    [AiryEPC.instanceList], from: .nodeProfile, at: identity.host, client: client, maxPerGet: 1
                )
                try Task.checkCancellation()
                return AiryDiagnostics(
                    identity: identity, instanceList: node?[AiryEPC.instanceList], listed: listed, values: values
                )
            } catch {
                throw AiryError.from(error)
            }
        }
    }

    private static let diagnosticsGetSize = AiryEPC.pollSet.count

    /// この機器から届いた INF を取り込む（0xF1 は変わると機器が送ってくる）。ほかの機器やほかの ESV なら nil
    public func update(with incoming: IncomingFrame) -> AiryUnit? {
        let frame = incoming.frame
        guard incoming.source.host == identity.host, frame.seoj == identity.eoj, frame.esv == .inf else { return nil }
        // 0xF2 は取り込まない（製造番号が入っている。先頭は `readLayout` が読む）
        for property in frame.properties where !property.edt.isEmpty && property.epc != AiryEPC.layout {
            properties[property.epc] = property.edt
        }
        forgetPowerOffSnapshotIfOn()
        return unit
    }

    // MARK: - 書く

    /// 主電源（0x80）を入れる（`0x30`）か切る（`0x31`）
    ///
    /// `restoresChannelsAfterPowerOn` なら、切る前に 0xF1 を読んで各系統の運転状態を控えておく。
    /// 入れた後は `restoreDelay` だけ待って 0xF1 を読み直し、控えが off（`0x30`）でいま on（`0x31`）の系統だけを off にして、1回の SetC で送る。
    /// 控えた 0xF1 をそのまま書き戻さない（設定温度、風量、keep、タイマーを古い値で上書きしてしまう）。
    ///
    /// 控えを使うのは、このアプリで切ったと確かめてから、主電源が入っているのを一度も読まず、入れる直前に最後に読んだ主電源が OFF のときだけ
    public func setPower(_ on: Bool) async throws -> AiryUnit {
        try await exclusively {
            on ? try await powerOn() : try await powerOff()
        }
    }

    private func powerOff() async throws -> AiryUnit {
        var snapshot: [UInt8]?
        if options.restoresChannelsAfterPowerOn {
            // 読めなくても主電源は切る。戻すのは控えがあるときだけ
            do {
                let f1 = AiryF1(try await readFresh(AiryEPC.channels))
                snapshot = (0..<f1.groupCount).map { f1.operation(of: $0)!.byte }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                snapshot = nil
            }
        }
        // 前の控えは捨てる。今回の控えは、切ったと確かめられてから残す（断られたり確かめられなかったりしたら残さない）
        operationBeforePowerOff = nil
        let written = Property(epc: AiryEPC.power, edt: [AiryPower.off.byte])
        try await write([written])
        let unit = try await confirm([.equals(written)])
        operationBeforePowerOff = snapshot
        return unit
    }

    private func powerOn() async throws -> AiryUnit {
        let snapshot = properties[AiryEPC.power] == [AiryPower.off.byte] ? operationBeforePowerOff : nil
        let written = Property(epc: AiryEPC.power, edt: [AiryPower.on.byte])
        try await write([written])
        // 書き込みが受け付けられたら、控えは今回で使い切る（断られたなら、主電源は切れたままなので残す）
        operationBeforePowerOff = nil
        let unit = try await confirm([.equals(written)])
        guard let snapshot else { return unit }
        try await Task.sleep(for: options.restoreDelay)
        return try await restoreChannels(snapshot)
    }

    /// 運転モードを変える。暖房（B0 `0x43`）と冷房（B0 `0x42`）は 0xB0 だけを、
    /// 除湿は B0 `0x44` と 0xB4（弱 70%、中 60%、強 50%）を1回の SetC で書く（公式アプリと同じ）
    public func setMode(_ setting: AiryModeSetting) async throws -> AiryUnit {
        let written: [Property]
        switch setting {
        case .cooling:
            written = [Property(epc: AiryEPC.mode, edt: [AiryMode.cooling.byte])]
        case .heating:
            written = [Property(epc: AiryEPC.mode, edt: [AiryMode.heating.byte])]
        case .dehumidify(let strength):
            guard AiryDehumidifyStrength.settable.contains(strength) else { throw AiryError.unwritableValue }
            written = [
                Property(epc: AiryEPC.mode, edt: [AiryMode.dehumidify.byte]),
                Property(epc: AiryEPC.dehumidifyHumidity, edt: [strength.byte]),
            ]
        }
        return try await exclusively {
            try await write(written)
            return try await confirm(written.map(Check.equals))
        }
    }

    /// 系統 `channel`（0、1、2 が A、B、C）を操作する。0xF1 を読み直し、そのグループの1バイトだけを変えて、読んだ長さのまま送る
    ///
    /// 設定温度が `setpointRange` の外なら、何も送らずに断る
    public func send(_ command: AiryChannelCommand, to channel: Int) async throws -> AiryUnit {
        switch command {
        case .setpoint(let celsius) where !options.setpointRange.contains(celsius):
            throw AiryError.setpointOutOfRange(celsius, options.setpointRange)
        case .fan(let fan) where !AiryFan.settable.contains(fan):
            throw AiryError.unwritableValue
        default:
            break
        }
        return try await exclusively {
            let f1 = AiryF1(try await readFresh(AiryEPC.channels))
            try await writeF1(try f1.applying(command, to: channel))
            return try await confirm([Check(epc: AiryEPC.channels) { AiryF1($0).shows(command, on: channel) }])
        }
    }

    /// おでかけ（`F0[1]`）を ON（`0x31`）か OFF（`0x30`）にする。0xF0 を読み直し、2バイト目だけを変えて送る
    public func setAway(_ on: Bool) async throws -> AiryUnit {
        try await exclusively {
            var status = try await readFresh(AiryEPC.status)
            guard status.count >= 2 else { throw AiryError.malformed(epc: AiryEPC.status) }
            let byte = AiryToggle(on).byte
            status[1] = byte
            try await write([Property(epc: AiryEPC.status, edt: status)])
            return try await confirm([Check(epc: AiryEPC.status) { $0.count >= 2 && $0[1] == byte }])
        }
    }

    /// 系統 `channel` の人感連動（`F3[27 + channel]`）を ON（`0x31`）か OFF（`0x30`）にする。
    /// 0xF3 を読み直し、その1バイトだけを変えて、読んだ長さのまま送る（0xF3 のほかのバイトは意味が分かっていないので、読んだまま返す）
    public func setMotionSensor(_ on: Bool, of channel: Int) async throws -> AiryUnit {
        try await exclusively {
            let f3 = AiryF3(try await readFresh(AiryEPC.channelOptions))
            guard let changed = f3.settingMotionSensor(on, of: channel) else { throw AiryError.malformed(epc: AiryEPC.channelOptions) }
            try await write([Property(epc: AiryEPC.channelOptions, edt: changed.bytes)])
            return try await confirm([Check(epc: AiryEPC.channelOptions) { AiryF3($0).motionSensor(of: channel) == AiryToggle(on) }])
        }
    }

    /// おすすめタイマーの時間帯を変える。0xF4 と 0xF5 を読み直し、渡した宛先の 6 バイトだけを変えて、読んだ長さのまま1回の SetC で送る
    ///
    /// 公式アプリと同じく、0xF4 と 0xF5 は、変えていないほうも読んだまま一緒に送る（docs/airy-protocol.md §5、§9）。
    /// 実機は 0xF4 だけの SetC を受け付けた（2026-12-20）が、0xF5 だけを送ったことは無い。
    /// 宛先の EPC が読めなければ `unreadable`、その項目が無ければ `malformed`。どちらも何も送らない
    public func setTimerSchedules(_ schedules: [AiryTimerTarget: AiryTimerSchedule]) async throws -> AiryUnit {
        try await exclusively {
            let epcs = [AiryEPC.timerSchedulesAB, AiryEPC.timerSchedulesCD]
            let fresh = try await read(epcs)
            for (epc, value) in fresh {
                properties[epc] = value
            }
            var table = AiryTimerTable(f4: fresh[AiryEPC.timerSchedulesAB], f5: fresh[AiryEPC.timerSchedulesCD])
            for (target, schedule) in schedules {
                guard let epc = target.place?.epc else { throw AiryError.malformed(epc: AiryEPC.timerSchedulesAB) }
                guard fresh[epc] != nil else { throw AiryError.unreadable(epc: epc) }
                guard let changed = table.setting(schedule, for: target) else { throw AiryError.malformed(epc: epc) }
                table = changed
            }
            let written = epcs.compactMap { epc in table.blocks[epc].map { Property(epc: epc, edt: $0.bytes) } }
            try await write(written)
            // 変えた項目が書いた値になっているかだけを見る（ほかの項目は、壁のリモコンや公式アプリが同時に変えることがある）
            return try await confirm(written.map { property in
                Check(epc: property.epc) { read in
                    schedules.allSatisfy { target, schedule in
                        guard let place = target.place, place.epc == property.epc else { return true }
                        return AiryTimerBlock(read).schedule(set: place.set, item: 0) == schedule
                    }
                }
            })
        }
    }

    // MARK: - 見つける

    /// `host` のノードを調べ、快適エアリーの機器オブジェクトを返す（CLAUDE.md「発見」の 1。ユニキャストだけを使う）
    ///
    /// ノードプロファイル `0x0EF001` の 0xD6 を読み（OPC 1）、載っている `0x0130xx` ごとに、機器オブジェクト自身の 0x8A と 0x9F を読んで見分ける。
    /// 0x8A が `00 00 88` で、0x9F に 0xF1 と 0xFA があるものがエアリー。クラスだけでは見分けられない
    /// （同じ LAN に普通のエアコンの `0x013001` がいることがある）。
    /// 見つけたエアリーからは、設定のキーを作るために 0x8D（製造番号）も読み、無ければ（Get_SNA、空、0x9F に無い）ノードプロファイルの 0x83（識別番号）を読む
    /// （`AiryIdentity`）。ハッシュにするだけで、値は残さない。
    ///
    /// `instance` を渡すと、0xD6 を読まずにそのインスタンスを調べる（0xD6 が読めない機器のための上書き）。
    /// 渡さなければ 0xD6 から取り、ノードが応答したのに 0xD6 が読めなければ 01 を調べる。
    /// Get はタイムアウトしたら1回だけ送り直す。
    ///
    /// 投げるのは、無応答なら `AiryError.noResponse`、応答したがエアリーが無ければ `AiryError.notAnAiry`、送れなければ `sendFailed`
    public static func probe(
        _ host: IPv4Host, client: EchonetClient, instance: UInt8? = nil
    ) async throws -> [AiryIdentity] {
        try await identify(host, client: client, instance: instance, timeout: nil, retriesFirstGet: true)
    }

    /// `probe` と、サブネットを聞いて回るとき（`AiryDiscovery.scan`）の共通の手順
    ///
    /// `timeout` はどの Get にも使う（nil ならクライアントの既定）。
    /// `retriesFirstGet` が false なら、このアドレスへの最初の Get（ふつうは 0xD6）はタイムアウトしても送り直さない。
    /// 聞いて回るときは、ほとんどのアドレスに誰もいないので、送り直すとその分だけ遅くなる。
    /// ノードが一度応答した後の Get（0x8A と 0x9F、0x8D、0x83）は、どちらでも1回だけ送り直す。
    ///
    /// キーの元（0x8D、0x83）は、本当に無いときだけ次に回す: Get_SNA、空、埋め草だけ、0x8D が機器オブジェクトの 0x9F に無い。
    /// 送り直しても無応答なら、無いのではなく今回は答えなかっただけかもしれないので、そのオブジェクトは応答しなかったものとして扱う
    /// （0x83 や IP から作った別のキーで覚えると、探し直しで保存したキーと一致しなくなり、名前も別のキーの下に入ってしまう）
    static func identify(
        _ host: IPv4Host, client: EchonetClient, instance: UInt8?, timeout: Duration?, retriesFirstGet: Bool
    ) async throws -> [AiryIdentity] {
        var answered = false
        func read(_ epcs: [UInt8], from eoj: EOJ, maxPerGet: Int?) async throws -> [UInt8: [UInt8]] {
            let values = try await Self.read(
                epcs, from: eoj, at: host, client: client, maxPerGet: maxPerGet,
                timeout: timeout, retries: answered || retriesFirstGet
            )
            answered = true
            return values
        }
        do {
            let candidates: [EOJ]
            if let instance {
                candidates = [.homeAirConditioner(instance: instance)]
            } else {
                let values = try await read([AiryEPC.instanceList], from: .nodeProfile, maxPerGet: 1)
                if let list = values[AiryEPC.instanceList].flatMap(instanceList) {
                    candidates = list.filter { $0.isSameClass(as: .homeAirConditioner()) }
                } else {
                    candidates = [.homeAirConditioner(instance: 0x01)]
                }
            }
            var found: [AiryIdentity] = []
            var silent = false
            /// ノードの 0x83。0x8D の読めないエアリーがあったときだけ、1回読む
            var identificationNumber: [UInt8]??
            for eoj in candidates {
                let values: [UInt8: [UInt8]]
                do {
                    values = try await read([AiryEPC.manufacturer, AiryEPC.getMap], from: eoj, maxPerGet: nil)
                } catch EchonetClientError.timeout {
                    silent = true
                    continue
                }
                guard isAiry(manufacturer: values[AiryEPC.manufacturer], getMap: values[AiryEPC.getMap]) else { continue }
                do {
                    // 0x9F に無ければ読まない（Get_SNA が返るだけ）。読んで Get_SNA なら値は nil
                    let listsSerial = values[AiryEPC.getMap].flatMap { try? PropertyMap.decode($0) }?.contains(AiryEPC.serialNumber) ?? false
                    let serial = listsSerial ? try await read([AiryEPC.serialNumber], from: eoj, maxPerGet: 1)[AiryEPC.serialNumber] : nil
                    var identity = AiryIdentity(host: host, eoj: eoj, serialNumber: serial)
                    if identity.keySource != .serialNumber {
                        if identificationNumber == nil {
                            identificationNumber = .some(try await read([AiryEPC.identificationNumber], from: .nodeProfile, maxPerGet: 1)[AiryEPC.identificationNumber])
                        }
                        identity = AiryIdentity(host: host, eoj: eoj, serialNumber: serial, identificationNumber: identificationNumber ?? nil)
                    }
                    found.append(identity)
                } catch EchonetClientError.timeout {
                    silent = true
                }
            }
            guard !found.isEmpty else { throw silent ? AiryError.noResponse : AiryError.notAnAiry }
            return found
        } catch {
            throw AiryError.from(error)
        }
    }

    /// 機器オブジェクトの 0x8A が `00 00 88` で、0x9F に 0xF1 と 0xFA があるか
    static func isAiry(manufacturer: [UInt8]?, getMap: [UInt8]?) -> Bool {
        guard manufacturer == [0x00, 0x00, 0x88], let getMap, let epcs = try? PropertyMap.decode(getMap) else { return false }
        return epcs.contains(AiryEPC.channels) && epcs.contains(AiryEPC.roomTemperatures)
    }

    /// 0xD6（自ノードインスタンスリスト S）: 先頭の 1 バイトが数で、そのあとに EOJ が 3 バイトずつ並ぶ。形が合わなければ nil
    static func instanceList(_ edt: [UInt8]) -> [EOJ]? {
        guard let count = edt.first.map(Int.init), edt.count == 1 + 3 * count else { return nil }
        return (0..<count).map { EOJ(edt[1 + 3 * $0], edt[2 + 3 * $0], edt[3 + 3 * $0]) }
    }

    // MARK: - 下請け

    /// 読み書きを1件ずつにする。actor だけでは、await の間にほかの呼び出しが入ってしまう
    private func exclusively<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        if busy {
            // 前の操作が終わると、busy のまま順番を渡してくれる
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty {
                busy = false
            } else {
                waiting.removeFirst().resume()
            }
        }
        return try await body()
    }

    private func read(_ epcs: [UInt8]) async throws -> [UInt8: [UInt8]] {
        do {
            return try await Self.read(
                epcs, from: identity.eoj, at: identity.host, client: client, maxPerGet: options.maxPropertiesPerGet
            )
        } catch {
            throw AiryError.from(error)
        }
    }

    /// 書く直前に読み直す。読んだ値は状態にも入れる
    private func readFresh(_ epc: UInt8) async throws -> [UInt8] {
        guard let value = try await read([epc])[epc] else { throw AiryError.unreadable(epc: epc) }
        properties[epc] = value
        return value
    }

    /// SetC を1回送る。送り直さない。SetC_SNA なら、断られた EPC（PDC と EDT がそのまま返ったもの）を投げる
    private func write(_ written: [Property]) async throws {
        let reply: Frame
        do {
            reply = try await client.request(.setC, to: identity.eoj, at: identity.host, properties: written)
        } catch {
            throw AiryError.from(error)
        }
        guard reply.esv == .setRes else {
            let rejected = reply.properties.filter { !$0.edt.isEmpty }.map(\.epc)
            throw AiryError.rejected(epcs: rejected.isEmpty ? written.map(\.epc) : rejected)
        }
    }

    private func writeF1(_ f1: AiryF1) async throws {
        var bytes = f1.bytes
        if let length = options.f1WriteLength, length < bytes.count {
            bytes = Array(bytes.prefix(length))
        }
        try await write([Property(epc: AiryEPC.channels, edt: bytes)])
    }

    /// 書いたものを読み直すときの確かめ方: 読み直す EPC と、読んだ値が書いたとおりか
    private struct Check {
        let epc: UInt8
        let matches: ([UInt8]) -> Bool

        /// 書いた EDT とまったく同じか
        static func equals(_ written: Property) -> Check {
            Check(epc: written.epc) { $0 == written.edt }
        }
    }

    /// 書いた EPC を読み直して、書いた値になっているかを確かめ、状態を返す
    ///
    /// 読めなければ `unconfirmed`。書いた値になっていなければ、`recheckDelay` だけ待ってもう1回だけ読み、それでも違えば `notApplied`
    /// （Set_Res は受け付けたという意味でしかない）。どちらの場合も、読めた値は状態に入れる
    private func confirm(_ checks: [Check]) async throws -> AiryUnit {
        var differing = try await readBack(checks)
        if !differing.isEmpty {
            try await Task.sleep(for: options.recheckDelay)
            differing = try await readBack(checks)
        }
        guard differing.isEmpty else { throw AiryError.notApplied(epcs: differing) }
        return unit
    }

    /// `checks` の EPC を読んで状態に入れ、書いた値になっていない EPC を返す
    private func readBack(_ checks: [Check]) async throws -> [UInt8] {
        let epcs = checks.map(\.epc)
        let values: [UInt8: [UInt8]]
        do {
            values = try await read(epcs)
        } catch AiryError.noResponse {
            throw AiryError.unconfirmed(epcs: epcs)
        }
        for (epc, value) in values {
            properties[epc] = value
        }
        forgetPowerOffSnapshotIfOn()
        let missing = epcs.filter { values[$0] == nil }
        guard missing.isEmpty else { throw AiryError.unconfirmed(epcs: missing) }
        return checks.filter { !$0.matches(values[$0.epc]!) }.map(\.epc)
    }

    /// 主電源が入っている（0x80 が `0x30`）と読んだら、主電源を切る前の控えを捨てる
    private func forgetPowerOffSnapshotIfOn() {
        if properties[AiryEPC.power] == [AiryPower.on.byte] {
            operationBeforePowerOff = nil
        }
    }

    private func restoreChannels(_ before: [UInt8]) async throws -> AiryUnit {
        var f1 = AiryF1(try await readFresh(AiryEPC.channels))
        let targets = (0..<min(before.count, f1.groupCount)).filter { before[$0] == 0x30 && f1.operation(of: $0) == .on }
        guard !targets.isEmpty else { return unit }
        for index in targets {
            f1 = f1.replacingOperation(of: index, with: 0x30)
        }
        try await writeF1(f1)
        return try await confirm([Check(epc: AiryEPC.channels) { read in
            targets.allSatisfy { AiryF1(read).operation(of: $0) == .off }
        }])
    }

    /// Get で読み、読めた EPC だけを返す（Get_SNA で PDC 0 の EPC は入らない）
    ///
    /// `maxPerGet` ごとに分けて送る。タイムアウトした Get は1回だけ送り直す。
    /// 2つ以上をまとめた Get が、1つも読めずに Get_SNA で返ったら、OPC 1 に落として1つずつ読む（CLAUDE.md「トランザクション」）。
    /// 分けた Get や1つずつの Get が送り直しても無応答なら、その EPC は読めなかったものとして残りを読む
    /// （FA–FE は単発の Get に応答しなかった。docs/airy-protocol.md §7）。
    /// 1つも読めず、無応答の Get があったときだけ、タイムアウトを投げる。
    ///
    /// `timeout` はどの Get にも使う（nil ならクライアントの既定）。`retries` が false なら、タイムアウトしても送り直さない
    static func read(
        _ epcs: [UInt8], from eoj: EOJ, at host: IPv4Host, client: EchonetClient, maxPerGet: Int?,
        timeout: Duration? = nil, retries: Bool = true
    ) async throws -> [UInt8: [UInt8]] {
        var values: [UInt8: [UInt8]] = [:]
        guard !epcs.isEmpty else { return values }
        var silence: EchonetClientError?
        /// 送り直しても無応答なら nil
        func ask(_ epcs: [UInt8]) async throws -> Frame? {
            do {
                return try await get(epcs, from: eoj, at: host, client: client, timeout: timeout, retries: retries)
            } catch let error as EchonetClientError {
                guard case .timeout = error else { throw error }
                silence = error
                return nil
            }
        }
        let size = max(1, maxPerGet ?? epcs.count)
        for start in stride(from: 0, to: epcs.count, by: size) {
            let chunk = Array(epcs[start..<min(start + size, epcs.count)])
            guard let reply = try await ask(chunk) else { continue }
            let got = readValues(reply, requested: chunk)
            if reply.esv == .getSNA, got.isEmpty, chunk.count > 1 {
                for epc in chunk {
                    guard let single = try await ask([epc]) else { continue }
                    values.merge(readValues(single, requested: [epc])) { $1 }
                }
            } else {
                values.merge(got) { $1 }
            }
        }
        if values.isEmpty, let silence {
            throw silence
        }
        return values
    }

    private static func get(
        _ epcs: [UInt8], from eoj: EOJ, at host: IPv4Host, client: EchonetClient, timeout: Duration?, retries: Bool
    ) async throws -> Frame {
        let properties = epcs.map { Property(epc: $0) }
        do {
            return try await client.request(.get, to: eoj, at: host, properties: properties, timeout: timeout)
        } catch EchonetClientError.timeout where retries {
            return try await client.request(.get, to: eoj, at: host, properties: properties, timeout: timeout)
        }
    }

    private static func readValues(_ reply: Frame, requested: [UInt8]) -> [UInt8: [UInt8]] {
        var values: [UInt8: [UInt8]] = [:]
        for property in reply.properties where requested.contains(property.epc) && !property.edt.isEmpty {
            values[property.epc] = property.edt
        }
        return values
    }
}

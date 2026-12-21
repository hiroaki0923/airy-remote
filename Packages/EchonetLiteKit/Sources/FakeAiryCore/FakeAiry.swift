import EchonetLiteKit

/// ECHONET オブジェクト1つ分の値とアクセス規則
public struct ObjectState: Sendable, Equatable {
    public var values: [UInt8: [UInt8]]
    public let getMap: Set<UInt8>
    public let setMap: Set<UInt8>
    public let announceMap: Set<UInt8>

    /// `values` の 0x9D、0x9E、0x9F から規則を作り、それらの値は規格どおりの形（16 件以上はビットマップ）に直す
    ///
    /// ログに残っている値は、ライブラリが列挙形式に直した後のものなので、16 件以上の列挙形式も受け付ける。
    public init(values: [UInt8: [UInt8]]) throws(SnapshotError) {
        var values = values
        func map(_ epc: UInt8) throws(SnapshotError) -> Set<UInt8> {
            guard let edt = values[epc] else { throw .missingPropertyMap(epc: epc) }
            guard let epcs = Self.decodeLeniently(edt) else { throw .invalidPropertyMap(epc: epc) }
            values[epc] = PropertyMap.encode(epcs)
            return epcs
        }
        announceMap = try map(0x9D)
        setMap = try map(0x9E)
        getMap = try map(0x9F)
        self.values = values
    }

    /// 16 件の列挙形式はちょうど 17 バイトで、ビットマップ形式と長さが同じになる。
    /// 立っているビットの数が先頭のプロパティ数と合うときだけビットマップとして読み、ほかは列挙形式として読む
    private static func decodeLeniently(_ edt: [UInt8]) -> Set<UInt8>? {
        guard let count = edt.first else { return nil }
        let listForm = edt.count == 1 + Int(count)
        if let epcs = try? PropertyMap.decode(edt), !listForm || epcs.count == Int(count) {
            return epcs
        }
        return listForm ? Set(edt.dropFirst()) : nil
    }
}

public struct FakeAiryOptions: Sendable, Equatable {
    /// 応答を要求の送信元ポートに返す。既定は規格どおり 3610。同じホストで試すとき用
    public var replyToSourcePort = false
    /// マルチキャストで届いた要求を無視する（2025 年の家の再現）
    public var ignoreMulticastRequests = false
    /// ブロードキャストで届いた要求を無視する。実機がブロードキャストに応答するかは確かめていない
    public var ignoreBroadcastRequests = false
    /// 0xF1 の SetC で受け付ける長さ。nil なら、いまの値と同じ長さだけ受け付ける。
    /// 短い値を受け付けたときは、残りのバイトをいまの値のまま残す
    public var acceptedF1Lengths: Set<Int>?
    /// 書き込まれて変わった EPC そのものの INF を送る。既定は実機と同じで、送らない
    /// （実機は、ネットワークから書いた EPC を知らせない。それを受けて自分で変えた 0xF1 だけを知らせる。docs/airy-protocol.md §7）
    public var announcesWrites = false
    /// 書き込みや時刻に合わせて、系統の運転状態を自分で変える（`FakeAiry` の「実機の動き」）。false なら、書かれた値を持つだけ
    public var reacts = true

    public init(
        replyToSourcePort: Bool = false, ignoreMulticastRequests: Bool = false, ignoreBroadcastRequests: Bool = false,
        acceptedF1Lengths: Set<Int>? = nil, announcesWrites: Bool = false, reacts: Bool = true
    ) {
        self.replyToSourcePort = replyToSourcePort
        self.ignoreMulticastRequests = ignoreMulticastRequests
        self.ignoreBroadcastRequests = ignoreBroadcastRequests
        self.acceptedF1Lengths = acceptedF1Lengths
        self.announcesWrites = announcesWrites
        self.reacts = reacts
    }

    /// `arrival` で届いた要求を、オプションのために無視するか
    public func ignores(_ arrival: Arrival) -> Bool {
        (arrival == .multicast && ignoreMulticastRequests) || (arrival == .broadcast && ignoreBroadcastRequests)
    }
}

public enum Destination: Sendable, Equatable, CustomStringConvertible {
    case unicast(IPv4Endpoint)
    /// 224.0.23.0:3610
    case multicast

    public var description: String {
        switch self {
        case .unicast(let endpoint): "\(endpoint)"
        case .multicast: "\(IPv4Host.echonetMulticast):\(IPv4Endpoint.echonetPort)"
        }
    }
}

public struct Outgoing: Sendable, Equatable {
    public var frame: Frame
    public var destination: Destination

    public init(frame: Frame, destination: Destination) {
        self.frame = frame
        self.destination = destination
    }
}

/// 偽のエアリー（docs/airy-protocol.md「FakeAiry の要件」）。ソケットを持たず、受け取ったフレームに対して送るものを返す
///
/// ノードプロファイル `0x0EF001` と家庭用エアコン `0x013001` の2つのオブジェクトを持つ。
/// 規格どおり、存在しないオブジェクト宛ての要求には何も返さない。
/// `snapshot` をほかのメーカーのもの（`Snapshot.otherAirConditioner`）にすれば、エアリーではない普通のエアコンのノードにもなる。
///
/// **実機の動き**（`FakeAiryOptions.reacts`。2026-12-21 に実機で見たもの。docs/airy-protocol.md §3、§5、§6、§7）:
/// - 主電源を切ると全系統が off、入れると全系統が on になる
/// - 運転モードを冷房にすると、ベースの系統が off になる。冷房からほかに変えると on に戻る
/// - おでかけを ON にすると on の系統が keep に、OFF にすると on に戻る
/// - おすすめタイマーが ON の系統は、いまの運転モード（除湿は冷房）の項目 1 の、いまの時刻のマスに合わせて on と keep になる。
///   運転モードや時間帯を書かれたときと、30 分の境目をまたいだときに合わせ直す
/// - 書かれた EPC そのものの INF は送らない。自分で変えた 0xF1 は INF で知らせる（主電源を切ったときは送らない）
///
/// 実機で見ていないところは、推測で決めてある（それぞれの場所に書いた）。人感センサーはまねない（`change` で外から動かす）。
public struct FakeAiry: Sendable {
    public static let deviceEOJ = EOJ.homeAirConditioner(instance: 0x01)

    public private(set) var objects: [EOJ: ObjectState]
    public var options: FakeAiryOptions
    /// いまの時刻（時と分）。nil なら、最後に送った 0x97（`clockAnnouncement`）の値を使う。
    /// アプリのデモは、ここに端末の時計を入れる
    public var timeOfDay: (@Sendable () -> (hour: Int, minute: Int))? {
        didSet { settledSlot = slot }
    }
    private var nextTID: UInt16 = 0x0001
    /// 最後に時間帯に合わせたときのマス（30 分単位）
    private var settledSlot = 0

    /// `identificationNumber` はノードプロファイルの 0x83（識別番号）。nil なら値を持たず、Get には Get_SNA を返す。
    /// 製造番号（0x8D）は `snapshot` の値（`Snapshot.replacing(_:with:)` で差し替える）。
    /// ノードプロファイルの 0x8A は、機器オブジェクトの 0x8A と同じにする
    public init(
        snapshot: Snapshot = .sanitized, identificationNumber: [UInt8]? = FakeAiry.identificationNumber(0x01),
        options: FakeAiryOptions = .init()
    ) throws(SnapshotError) {
        let device = try snapshot.deviceProperties()
        objects = [
            .nodeProfile: try ObjectState(values: Self.nodeProfileValues(
                manufacturer: device[0x8A] ?? [0x00, 0x00, 0x88], identificationNumber: identificationNumber
            )),
            Self.deviceEOJ: try ObjectState(values: device),
        ]
        self.options = options
        settledSlot = slot
    }

    /// 何台も並べるときの偽のエアリー。`number` ごとに、製造番号（0x8D。`number` を 10 進 12 桁にした ASCII）と
    /// 識別番号（0x83、`identificationNumber(number)`）を変える。どちらも偽物の値
    public static func numbered(_ number: UInt8, options: FakeAiryOptions = .init()) throws(SnapshotError) -> FakeAiry {
        let digits = String(number)
        let serial = String(repeating: "0", count: 12 - digits.count) + digits
        return try FakeAiry(
            snapshot: Snapshot.sanitized.replacing(0x8D, with: Array(serial.utf8)),
            identificationNumber: identificationNumber(number), options: options
        )
    }

    /// 偽の識別番号（0x83）: `FE`、メーカーコード3バイト、機器固有の13バイト（ここでは 0 を12個と `unique`）
    public static func identificationNumber(_ unique: UInt8, manufacturer: [UInt8] = [0x00, 0x00, 0x88]) -> [UInt8] {
        [0xFE] + manufacturer + [UInt8](repeating: 0x00, count: 12) + [unique]
    }

    /// ノードプロファイルの値。実機のものは記録が無いので、規格に沿って作った
    static func nodeProfileValues(manufacturer: [UInt8], identificationNumber: [UInt8]?) -> [UInt8: [UInt8]] {
        var values: [UInt8: [UInt8]] = [
            0x80: [0x30],
            0x82: [0x01, 0x0D, 0x01, 0x00],
            0x8A: manufacturer,
            0x9D: [0x02, 0x80, 0xD5],
            0x9E: [0x00],
            0x9F: [0x0B, 0x80, 0x82, 0x83, 0x8A, 0x9D, 0x9E, 0x9F, 0xD3, 0xD4, 0xD6, 0xD7],
            0xD3: [0x00, 0x00, 0x01],
            0xD4: [0x00, 0x02],
            0xD5: [0x01] + deviceEOJ.bytes,
            0xD6: [0x01] + deviceEOJ.bytes,
            0xD7: [0x01, deviceEOJ.classGroup, deviceEOJ.classCode],
        ]
        values[0x83] = identificationNumber
        return values
    }

    /// 受け取ったフレームへの応答と、それに伴う通知を、送る順に返す（Set_Res のあとに INF）
    public mutating func handle(_ frame: Frame, from source: IPv4Endpoint, arrival: Arrival) -> [Outgoing] {
        guard frame.esv.isRequest else { return [] }  // 応答や通知は受け流す
        if options.ignores(arrival) { return [] }
        let reply = Destination.unicast(
            IPv4Endpoint(host: source.host, port: options.replyToSourcePort ? source.port : IPv4Endpoint.echonetPort)
        )
        let targets = objects.keys.filter { frame.deoj.addresses($0) }.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
        // 30 分の境目をまたいでいたら、応答する前に系統を時間帯に合わせる（実機は境目で自分から切り替える）
        return passTime() + targets.flatMap { respond(as: $0, to: frame, reply: reply) }
    }

    /// 時計を進める: 0x97 の INF と、30 分の境目をまたいで系統が切り替わったときの 0xF1 の INF
    public mutating func tick(hour: Int, minute: Int) -> [Outgoing] {
        [clockAnnouncement(hour: hour, minute: minute)] + passTime()
    }

    /// 約 1 分ごとに送る 0x97（現在時刻）の INF。実機は要求しなくてもこれを送ってくる
    public mutating func clockAnnouncement(hour: Int, minute: Int) -> Outgoing {
        let edt = [UInt8(clamping: hour), UInt8(clamping: minute)]
        objects[Self.deviceEOJ]?.values[0x97] = edt
        return announcement(from: Self.deviceEOJ, properties: [Property(epc: 0x97, edt: edt)])
    }

    /// 起動時に送る 0xD5（インスタンスリスト通知）の INF（規格書 第2部 §4.3.1）
    public mutating func instanceListAnnouncement() -> Outgoing {
        let edt = objects[.nodeProfile]?.values[0xD5] ?? []
        return announcement(from: .nodeProfile, properties: [Property(epc: 0xD5, edt: edt)])
    }

    /// 機器が自分で値を変えたことにする（人感センサーで 0xF1 の on と keep が入れ替わる、など）。
    /// アクセス規則は見ない。値が変わり、状変アナウンスの対象（0x9D）なら、その INF を返す
    public mutating func change(_ epc: UInt8, to edt: [UInt8], of eoj: EOJ = deviceEOJ) -> Outgoing? {
        guard var state = objects[eoj] else { return nil }
        let previous = state.values[epc]
        state.values[epc] = edt
        objects[eoj] = state
        guard previous != edt, state.announceMap.contains(epc) else { return nil }
        return announcement(from: eoj, properties: [Property(epc: epc, edt: edt)])
    }

    // MARK: - 応答

    private mutating func respond(as eoj: EOJ, to frame: Frame, reply: Destination) -> [Outgoing] {
        func response(_ esv: ESV, _ properties: [Property], _ getProperties: [Property] = []) -> Frame {
            Frame(tid: frame.tid, seoj: eoj, deoj: frame.seoj, esv: esv, properties: properties, getProperties: getProperties)
        }
        switch frame.esv {
        case .get:
            let (properties, ok) = read(frame.properties, of: eoj)
            return [Outgoing(frame: response(ok ? .getRes : .getSNA, properties), destination: reply)]

        case .setC, .setI:
            let (properties, ok, changed) = write(frame.properties, to: eoj)
            var outgoing: [Outgoing] = []
            if frame.esv == .setC {
                outgoing.append(Outgoing(frame: response(ok ? .setRes : .setCSNA, properties), destination: reply))
            } else if !ok {
                outgoing.append(Outgoing(frame: response(.setISNA, properties), destination: reply))
            }
            if !changed.isEmpty {
                outgoing.append(announcement(from: eoj, properties: changed))
            }
            return outgoing

        case .infReq:
            // 通知要求は Get マップのほか、アナウンスの対象（0x9D）にも応じる。
            // ノードプロファイルの 0xD5 は Anno のみだが、古いコントローラは INF_REQ 0xD5 で機器を探す（規格書 第2部 §6.11.1）
            let (properties, ok) = read(frame.properties, of: eoj, includingAnnounced: true)
            // INF_REQ への応答は、INF を一斉同報で返す（規格書 第2部 §4.2.3.5）
            let destination: Destination = ok ? .multicast : reply
            return [Outgoing(frame: response(ok ? .inf : .infSNA, properties), destination: destination)]

        case .setGet:
            let (setProperties, setOK, changed) = write(frame.properties, to: eoj)
            let (getProperties, getOK) = read(frame.getProperties, of: eoj)
            let ok = setOK && getOK
            var outgoing = [Outgoing(frame: response(ok ? .setGetRes : .setGetSNA, setProperties, getProperties), destination: reply)]
            if !changed.isEmpty {
                outgoing.append(announcement(from: eoj, properties: changed))
            }
            return outgoing

        default:
            return []
        }
    }

    /// 読めない EPC は PDC 0 で返す（Get_SNA）
    private func read(
        _ requested: [Property], of eoj: EOJ, includingAnnounced: Bool = false
    ) -> (properties: [Property], ok: Bool) {
        guard let state = objects[eoj] else { return ([], false) }
        let readable = includingAnnounced ? state.getMap.union(state.announceMap) : state.getMap
        var ok = true
        let properties = requested.map { property in
            if readable.contains(property.epc), let value = state.values[property.epc] {
                return Property(epc: property.epc, edt: value)
            }
            ok = false
            return Property(epc: property.epc)
        }
        return (properties, ok)
    }

    /// 受け付けた EPC は PDC 0 で、拒否した EPC は PDC と EDT をそのまま返す（Set_Res / SetC_SNA）。
    /// 値が変わった EPC のうち、状変アナウンスの対象になっているものを `changed` で返す
    private mutating func write(_ requested: [Property], to eoj: EOJ) -> (properties: [Property], ok: Bool, changed: [Property]) {
        guard var state = objects[eoj] else { return (requested, false, []) }
        var ok = true
        var changed: [Property] = []
        let properties = requested.map { property in
            guard let current = state.values[property.epc], let newValue = accepted(property, current: current, state: state) else {
                ok = false
                return property
            }
            state.values[property.epc] = newValue
            if options.announcesWrites, newValue != current, state.announceMap.contains(property.epc) {
                changed.append(Property(epc: property.epc, edt: newValue))
            }
            return Property(epc: property.epc)
        }
        let before = objects[eoj]?.values ?? [:]
        objects[eoj] = state
        if eoj == Self.deviceEOJ, let f1 = react(toWritesOver: before), state.announceMap.contains(0xF1) {
            changed.removeAll { $0.epc == 0xF1 }
            changed.append(Property(epc: 0xF1, edt: f1))
        }
        return (properties, ok, changed)
    }

    private func accepted(_ property: Property, current: [UInt8], state: ObjectState) -> [UInt8]? {
        guard state.setMap.contains(property.epc) else { return nil }
        let length = property.edt.count
        if property.epc == 0xF1, let lengths = options.acceptedF1Lengths {
            guard lengths.contains(length), length <= current.count else { return nil }
            return property.edt + current.dropFirst(length)
        }
        return length == current.count ? property.edt : nil
    }

    private mutating func announcement(from eoj: EOJ, properties: [Property]) -> Outgoing {
        defer { nextTID &+= 1 }
        let frame = Frame(tid: nextTID, seoj: eoj, deoj: .nodeProfile, esv: .inf, properties: properties)
        return Outgoing(frame: frame, destination: .multicast)
    }
}

// MARK: - 実機の動き

extension FakeAiry {
    private static let off: UInt8 = 0x30, on: UInt8 = 0x31, keep: UInt8 = 0x32
    private static let groupLength = 7

    private var device: [UInt8: [UInt8]] { objects[Self.deviceEOJ]?.values ?? [:] }

    /// いまの時刻のマス（0〜47）
    private var slot: Int {
        let time: (hour: Int, minute: Int)
        if let timeOfDay {
            time = timeOfDay()
        } else {
            let clock = device[0x97] ?? []
            time = clock.count == 2 ? (Int(clock[0]), Int(clock[1])) : (0, 0)
        }
        return max(0, min(47, time.hour * 2 + time.minute / 30))
    }

    /// 系統として使われているグループ（運転状態が off、on、keep のどれか。全部 0 の4つ目は数えない）
    private static func channels(_ f1: [UInt8]) -> [Int] {
        (0..<f1.count / groupLength).filter { [off, on, keep].contains(f1[$0 * groupLength]) }
    }

    /// ベースの系統（床下の基礎を温める系統。冷房にすると止まる）。0xF2 の 2〜5 文字目（系統 A〜D の種類）が `1` の系統
    /// （公式アプリの見分け方と同じ。docs/airy-protocol.md §5）。変えるには `Snapshot.settingBase`
    private static func baseChannels(_ values: [UInt8: [UInt8]]) -> [Int] {
        guard let f2 = values[0xF2], f2.count >= 5 else { return [] }
        return (0..<4).filter { f2[1 + $0] == 0x31 }
    }

    /// 0xF0 の2バイト目
    private static func isAway(_ values: [UInt8: [UInt8]]) -> Bool {
        (values[0xF0] ?? []).dropFirst().first == 0x31
    }

    /// `channel` のおすすめタイマーの、いまの運転モードの項目 1 が、いまの時刻に通常運転か。時間帯が無ければ nil
    ///
    /// 0xF4 が系統 A と B、0xF5 が系統 C と D。系統ごとに暖房 3 項目、冷房 3 項目（6 バイトずつ）。暖房でなければ冷房の項目を使う（除湿で見た）
    private func timerSaysRun(_ channel: Int, values: [UInt8: [UInt8]]) -> Bool? {
        guard let table = values[channel < 2 ? 0xF4 : 0xF5] else { return nil }
        let heating = values[0xB0] == [0x43]
        let item = channel % 2 * 36 + (heating ? 0 : 18)
        let now = slot
        guard table.count >= item + 6 else { return nil }
        return table[item + now / 8] >> UInt8(now % 8) & 1 == 1
    }

    /// 動いている系統（on か keep）の運転状態を、おでかけとおすすめタイマーに合わせる。`only` があれば、その系統だけ
    private func settled(_ f1: [UInt8], values: [UInt8: [UInt8]], only: Set<Int>? = nil) -> [UInt8] {
        var f1 = f1
        for channel in Self.channels(f1) where only?.contains(channel) ?? true {
            let at = channel * Self.groupLength
            guard f1[at] != Self.off else { continue }
            if Self.isAway(values) {
                f1[at] = Self.keep  // おすすめタイマーが OFF の系統もキープにする（実機で見たのは ON の系統だけ。推測）
            } else if f1[at + 6] == 0x31, let run = timerSaysRun(channel, values: values) {
                f1[at] = run ? Self.on : Self.keep
            }
        }
        return f1
    }

    /// 書き込みを受けて、系統の運転状態を変える。INF で知らせる 0xF1 があれば返す
    private mutating func react(toWritesOver before: [UInt8: [UInt8]]) -> [UInt8]? {
        let values = device
        guard options.reacts, let written = values[0xF1], let old = before[0xF1], written.count >= Self.groupLength else { return nil }
        let powered = values[0x80] == [0x30], wasPowered = before[0x80] == [0x30]
        var f1 = written
        var announces = true
        func setAll(_ state: UInt8) {
            for channel in Self.channels(f1) { f1[channel * Self.groupLength] = state }
        }

        if !powered {
            // 切ると全系統が off。このときだけは、実機は 0xF1 の INF を送らなかった
            if wasPowered { setAll(Self.off) }
            announces = false
        } else {
            let cooling = values[0xB0] == [0x42], wasCooling = before[0xB0] == [0x42]
            if !wasPowered {
                setAll(Self.on)  // 入れると、止めてあった系統も on になる
            }
            // ベースの系統は、冷房にすると off、冷房からほかに変えると on（そのあと、おすすめタイマーに合わせる）。
            // 冷房にする前に利用者が止めていた場合に実機がどうするかは見ていない（ここでは on にする。推測）。
            // 冷房の間に on を書かれたときも見ていないので、書かれたままにする
            for base in Self.baseChannels(values) where Self.channels(f1).contains(base) {
                if cooling, !wasCooling || !wasPowered {
                    f1[base * Self.groupLength] = Self.off
                } else if wasCooling, !cooling, wasPowered {
                    f1[base * Self.groupLength] = Self.on
                }
            }
            if Self.isAway(before), !Self.isAway(values) {
                // おでかけを OFF にすると on に戻る（そのあと、おすすめタイマーに合わせる）
                for channel in Self.channels(f1) where f1[channel * Self.groupLength] == Self.keep {
                    f1[channel * Self.groupLength] = Self.on
                }
            }
            let everything = !wasPowered || [0xB0, 0xF0, 0xF4, 0xF5].contains { values[$0] != before[$0] }
            if everything {
                f1 = settled(f1, values: values)
            } else if written.count == old.count {
                // 0xF1 だけが書かれたとき: 運転状態かおすすめタイマーを書かれた系統を合わせる
                // （on を書いても、機器が keep にすることがある。どの書き込みで合わせ直すかは実機で確かめていない。推測）
                let touched = Self.channels(written).filter {
                    let at = $0 * Self.groupLength
                    return written[at] != old[at] || written[at + 6] != old[at + 6]
                }
                f1 = settled(f1, values: values, only: Set(touched))
            }
        }
        guard f1 != written else { return nil }
        objects[Self.deviceEOJ]?.values[0xF1] = f1
        settledSlot = slot
        return announces ? f1 : nil
    }

    /// 系統を、いまの時刻のおすすめタイマーに合わせる（始めの値がいまの時刻と合っていないとき用。デモが使う）。INF は返さない
    public mutating func settle() {
        settledSlot = -1
        _ = passTime()
    }

    /// 30 分の境目をまたいでいたら、系統をおすすめタイマーに合わせ、変わった 0xF1 の INF を返す
    private mutating func passTime() -> [Outgoing] {
        let now = slot
        guard now != settledSlot else { return [] }
        settledSlot = now
        let values = device
        guard options.reacts, values[0x80] == [0x30], let f1 = values[0xF1], f1.count >= Self.groupLength else { return [] }
        let next = settled(f1, values: values)
        guard next != f1 else { return [] }
        objects[Self.deviceEOJ]?.values[0xF1] = next
        return [announcement(from: Self.deviceEOJ, properties: [Property(epc: 0xF1, edt: next)])]
    }
}

/// エアリー1台（公式アプリの「ゾーン」、`0x013001` 1つ）の状態
///
/// 読んだ EPC と EDT をそのまま持ち、各項目はそこから読むたびに解釈する。
/// 読めなかった EPC（Get_SNA で PDC 0）は `properties` に入らず、その項目は nil になる。
public struct AiryUnit: Sendable, Hashable, Identifiable {
    public var identity: AiryIdentity
    /// 読んだ EPC と EDT。空の EDT は入れない。0x86 などを含むので、生のままログに出さない。
    /// 0xF2 だけは、先頭の 5 バイトしか持たない（その先に製造番号がある。`AiryF2`）
    public var properties: [UInt8: [UInt8]]

    public init(identity: AiryIdentity, properties: [UInt8: [UInt8]]) {
        self.identity = identity
        var properties = properties.filter { !$0.value.isEmpty }
        if let layout = properties[AiryEPC.layout] {
            properties[AiryEPC.layout] = AiryF2(layout).head
        }
        self.properties = properties
    }

    public var id: String { identity.settingsKey }

    /// 主電源（0x80）
    public var power: AiryPower? { single(AiryEPC.power).map(AiryPower.init(byte:)) }

    /// 運転モード（0xB0）
    public var mode: AiryMode? { single(AiryEPC.mode).map(AiryMode.init(byte:)) }

    /// 除湿の強さ（0xB4）。除湿でないときも、機器が持っている値を返す
    public var dehumidifyStrength: AiryDehumidifyStrength? {
        single(AiryEPC.dehumidifyHumidity).map(AiryDehumidifyStrength.init(byte:))
    }

    /// 公式アプリの運転状態の選択肢のうち、いまのもの。どれにも当たらなければ nil
    public var modeSetting: AiryModeSetting? {
        switch mode {
        case .cooling: return .cooling
        case .heating: return .heating
        case .dehumidify:
            guard let strength = dehumidifyStrength, AiryDehumidifyStrength.settable.contains(strength) else { return nil }
            return .dehumidify(strength)
        case .other, nil: return nil
        }
    }

    /// 外気温（℃、0xBE）。符号付き 1 バイト。`0x7E`（測定不能）は nil。
    /// MRA の範囲（−127〜125℃）の外にある `0x7F` と `0x80`（規格の慣例ではオーバーフローとアンダーフロー）も nil にする。
    /// 公式アプリの外気温の表示も 0xBE から取っている（`FA[5]` ではない）
    public var outdoorTemperature: Int? {
        guard let byte = single(AiryEPC.outdoorTemperature), ![0x7E, 0x7F, 0x80].contains(byte) else { return nil }
        return Int(Int8(bitPattern: byte))
    }

    /// おでかけ（`F0[1]`）
    public var away: AiryToggle? {
        guard let status = properties[AiryEPC.status], status.count >= 2 else { return nil }
        return AiryToggle(byte: status[1])
    }

    /// ピークカット（`F9[154]`）。`01` で ON、`00` で OFF。読んでいない、短い、ほかの値のときは nil。
    /// 壁のリモコンで設定するもので、おすすめタイマーを使っている系統を、昼間（出荷時は 13〜16 時）止める
    public var peakCut: Bool? {
        guard let value = properties[AiryEPC.peakCut], value.count > Self.peakCutIndex else { return nil }
        switch value[Self.peakCutIndex] {
        case 0x01: return true
        case 0x00: return false
        default: return nil
        }
    }

    /// 0xF9 の中で、ピークカットのバイトの位置
    public static let peakCutIndex = 154

    /// 異常発生状態（0x88）。`0x41` 異常あり、`0x42` 異常なし。ほかの値と読めなかったときは nil
    public var fault: Bool? {
        switch single(AiryEPC.fault) {
        case 0x41: true
        case 0x42: false
        default: nil
        }
    }

    /// 0xF1 の生バイト
    public var f1: AiryF1? { properties[AiryEPC.channels].map(AiryF1.init) }

    /// 系統 `channel`（0 始まり）がベースの系統か（0xF2 の先頭。`AiryF2`）。0xF2 を読めていなければ false
    public func isBase(_ channel: Int) -> Bool {
        properties[AiryEPC.layout].map { AiryF2($0).isBase(channel) } ?? false
    }

    /// ベースの系統が、いまの運転モードで止められているか。冷房にすると、エアリーがベースの系統を off にする（基礎を冷やす運転は無い）
    public func isRestingBase(_ channel: Int) -> Bool {
        mode == .cooling && isBase(channel)
    }

    /// 0xF3 の生バイト
    public var f3: AiryF3? { properties[AiryEPC.channelOptions].map(AiryF3.init) }

    /// 系統 `channel`（0 始まり）の人感連動。0xF3 が読めなければ nil
    public func motionSensor(of channel: Int) -> AiryToggle? { f3?.motionSensor(of: channel) }

    /// おすすめタイマーの時間帯の表（0xF4 と 0xF5）。読めていない EPC の系統は、時間帯が nil になる
    public var timerTable: AiryTimerTable {
        AiryTimerTable(f4: properties[AiryEPC.timerSchedulesAB], f5: properties[AiryEPC.timerSchedulesCD])
    }

    /// 表示する系統（`AiryF1.channelIndices`）。0xF1 が読めなければ空
    public var channels: [AiryChannel] {
        f1?.channels(roomTemperatures: properties[AiryEPC.roomTemperatures]) ?? []
    }

    /// 1 バイトの EDT。長さが違えば nil
    private func single(_ epc: UInt8) -> UInt8? {
        guard let edt = properties[epc], edt.count == 1 else { return nil }
        return edt[0]
    }
}

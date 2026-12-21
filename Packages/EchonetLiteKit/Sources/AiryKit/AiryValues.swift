// 1 バイトの値の読み方。知らない値は off などに丸めず、生の値のまま持つ（CLAUDE.md「快適エアリーについて最低限知っておくこと」）

/// 主電源（0x80）。`0x30` が ON
///
/// 0xF1 の運転状態とは極性が逆（あちらは `0x31` が on）なので、別の型にしている
public enum AiryPower: Sendable, Hashable {
    case on
    case off
    case unknown(UInt8)

    public init(byte: UInt8) {
        switch byte {
        case 0x30: self = .on
        case 0x31: self = .off
        default: self = .unknown(byte)
        }
    }

    public var byte: UInt8 {
        switch self {
        case .on: 0x30
        case .off: 0x31
        case .unknown(let byte): byte
        }
    }
}

/// 運転モード（0xB0）。公式アプリと同じく、冷房 `0x42`、暖房 `0x43`、除湿 `0x44` だけを名前で扱う。
/// 自動（`0x41`）や送風（`0x45`）などは `other` に生の値で入る
public enum AiryMode: Sendable, Hashable {
    case cooling
    case heating
    case dehumidify
    case other(UInt8)

    public init(byte: UInt8) {
        switch byte {
        case 0x42: self = .cooling
        case 0x43: self = .heating
        case 0x44: self = .dehumidify
        default: self = .other(byte)
        }
    }

    public var byte: UInt8 {
        switch self {
        case .cooling: 0x42
        case .heating: 0x43
        case .dehumidify: 0x44
        case .other(let byte): byte
        }
    }
}

/// 除湿の強さ。0xB4（除湿モード時の相対湿度設定値、%）の 70 / 60 / 50 が、公式アプリの弱・中・強（observed-app）
public enum AiryDehumidifyStrength: Sendable, Hashable {
    /// 弱（70%）
    case weak
    /// 中（60%）
    case medium
    /// 強（50%）
    case strong
    /// ほかの湿度（%）
    case other(UInt8)

    /// 公式アプリが書く3つ
    public static let settable: [AiryDehumidifyStrength] = [.weak, .medium, .strong]

    public init(byte: UInt8) {
        switch byte {
        case 0x46: self = .weak
        case 0x3C: self = .medium
        case 0x32: self = .strong
        default: self = .other(byte)
        }
    }

    public var byte: UInt8 {
        switch self {
        case .weak: 0x46
        case .medium: 0x3C
        case .strong: 0x32
        case .other(let byte): byte
        }
    }
}

/// 全系統の画面の運転状態（暖房、冷房、除湿の弱・中・強）。書くときにも、いまの状態を表すのにも使う
public enum AiryModeSetting: Sendable, Hashable {
    case heating
    case cooling
    case dehumidify(AiryDehumidifyStrength)

    /// 公式アプリの並び
    public static let settable: [AiryModeSetting] = [
        .heating, .cooling, .dehumidify(.weak), .dehumidify(.medium), .dehumidify(.strong),
    ]
}

/// 系統の運転状態（0xF1 のグループ内オフセット 0）。公式アプリの表示は、停止、通常運転、キープ
///
/// キープ（`0x32`）は、おすすめタイマーと人感センサーで機器が自分で入れる値。表示だけにして、アプリからは書かない
public enum AiryOperation: Sendable, Hashable {
    /// 停止（`0x30`）
    case off
    /// 通常運転（`0x31`）
    case on
    /// キープ（`0x32`）
    case keep
    case unknown(UInt8)

    public init(byte: UInt8) {
        switch byte {
        case 0x30: self = .off
        case 0x31: self = .on
        case 0x32: self = .keep
        default: self = .unknown(byte)
        }
    }

    public var byte: UInt8 {
        switch self {
        case .off: 0x30
        case .on: 0x31
        case .keep: 0x32
        case .unknown(let byte): byte
        }
    }
}

/// 風量（0xF1 のグループ内オフセット 2）。公式アプリでは自動・弱・強の3択で、「中」は無い
public enum AiryFan: Sendable, Hashable {
    /// 自動（`0x41`）
    case auto
    /// 弱（`0x31`）
    case low
    /// 強（`0x32`）
    case high
    case unknown(UInt8)

    /// 書ける3つ。公式アプリの並び
    public static let settable: [AiryFan] = [.auto, .low, .high]

    public init(byte: UInt8) {
        switch byte {
        case 0x41: self = .auto
        case 0x31: self = .low
        case 0x32: self = .high
        default: self = .unknown(byte)
        }
    }

    public var byte: UInt8 {
        switch self {
        case .auto: 0x41
        case .low: 0x31
        case .high: 0x32
        case .unknown(let byte): byte
        }
    }
}

/// `0x30` OFF、`0x31` ON のフラグ。おすすめタイマー（0xF1 のグループ内オフセット 6）と、おでかけ（`F0[1]`）
public enum AiryToggle: Sendable, Hashable {
    case off
    case on
    case unknown(UInt8)

    public init(byte: UInt8) {
        switch byte {
        case 0x30: self = .off
        case 0x31: self = .on
        default: self = .unknown(byte)
        }
    }

    public init(_ on: Bool) {
        self = on ? .on : .off
    }

    public var byte: UInt8 {
        switch self {
        case .off: 0x30
        case .on: 0x31
        case .unknown(let byte): byte
        }
    }
}

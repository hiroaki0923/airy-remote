import EchonetLiteKit

/// エアリー1台がどこにいて、何者か
///
/// 端末に保存する設定（系統の名前など）は `settingsKey` で引く。キーは次の順に、最初に使えるものから作る（`keySource`）:
/// 1. 機器オブジェクトの製造番号（0x8D）のハッシュ（`s` で始まる）
/// 2. 0x8D が無いか空なら、ノードプロファイルの識別番号（0x83）のハッシュ（`n` で始まる）。
///    無応答は「無い」とみなさない（`AiryConnection.identify`。取りこぼしで別のキーにならないように）
/// 3. どちらも無ければ、IP と EOJ のハッシュ（`h` で始まる。IP が変わると別の機器として扱われ、動いた先で探し直せない）
///
/// 1 と 2 は IP が変わっても変わらないので、DHCP でアドレスが変わったエアリーを、同じキーで探し直せる（`AiryDiscovery.find`）。
/// 0x8D も 0x83 も個体を特定する値なので、ハッシュにするだけで、値そのものは持たない。ログにも画面にも出さない
public struct AiryIdentity: Sendable, Hashable, Codable, CustomStringConvertible {
    public var host: IPv4Host
    /// 機器オブジェクト。インスタンス番号はノードプロファイルの 0xD6 から取る
    public var eoj: EOJ
    public var settingsKey: String

    /// キーを何から作ったか
    public enum KeySource: Sendable, Hashable {
        /// 製造番号（0x8D）
        case serialNumber
        /// ノードプロファイルの識別番号（0x83）
        case identificationNumber
        /// IP と EOJ。IP が変わると変わる
        case address
        /// このファイルの作り方ではないキー（テストで渡したものなど）
        case other
    }

    public init(host: IPv4Host, eoj: EOJ, settingsKey: String) {
        self.host = host
        self.eoj = eoj
        self.settingsKey = settingsKey
    }

    /// アドレス、インスタンス番号の順に並べるときの比べ方（`sorted(by:)` に渡す）。
    /// 見つけたものは応答が届いた順に集まるので、返すときと覚えるときに、この順にそろえる（`AiryDiscovery.scan`、`AiryRoster.choose`）
    public static func byAddress(_ lhs: AiryIdentity, _ rhs: AiryIdentity) -> Bool {
        (lhs.host, lhs.eoj.instance) < (rhs.host, rhs.eoj.instance)
    }

    /// `serialNumber` は機器オブジェクトの 0x8D の EDT、`identificationNumber` はノードプロファイルの 0x83 の EDT。
    /// ハッシュにするだけで、どこにも残さない。空のもの、同じ埋め草（0x00、0x20、0xFF）だけのものは、無いものとして次に回す
    /// （番号を入れていない機器が何台もあると、同じキーになってしまうため）
    public init(host: IPv4Host, eoj: EOJ, serialNumber: [UInt8]?, identificationNumber: [UInt8]? = nil) {
        let key: String
        if let serialNumber = Self.meaningful(serialNumber) {
            key = "s" + Self.hash(Array("8D".utf8) + serialNumber + eoj.bytes)
        } else if let identificationNumber = Self.meaningful(identificationNumber) {
            key = "n" + Self.hash(Array("83".utf8) + identificationNumber + eoj.bytes)
        } else {
            key = "h" + Self.hash(Array(host.description.utf8) + eoj.bytes)
        }
        self.init(host: host, eoj: eoj, settingsKey: key)
    }

    public var keySource: KeySource {
        guard settingsKey.count == 17, settingsKey.dropFirst().allSatisfy(\.isHexDigit) else { return .other }
        switch settingsKey.first {
        case "s": return .serialNumber
        case "n": return .identificationNumber
        case "h": return .address
        default: return .other
        }
    }

    /// IP が変わっても同じキーになるか（アドレスが変わったときに、同じキーで探し直せるか）
    public var keySurvivesAddressChange: Bool {
        keySource == .serialNumber || keySource == .identificationNumber
    }

    /// キーに使える値か。空か、埋め草だけなら nil
    static func meaningful(_ bytes: [UInt8]?) -> [UInt8]? {
        guard let bytes, let first = bytes.first else { return nil }
        if [0x00, 0x20, 0xFF].contains(first), bytes.allSatisfy({ $0 == first }) { return nil }
        return bytes
    }

    /// ログに出してよいものだけ（キーは出さない）
    public var description: String { "\(host) \(eoj)" }

    /// FNV-1a（64 ビット）。暗号学的なハッシュではない。製造番号をそのまま保存したり表示したりしないためのもの
    static func hash(_ bytes: [UInt8]) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            value ^= UInt64(byte)
            value &*= 0x0000_0100_0000_01B3
        }
        return Hex.string((0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
    }

    // MARK: - Codable（UserDefaults に置く）

    private enum CodingKeys: String, CodingKey {
        case host, eoj, settingsKey
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hostText = try container.decode(String.self, forKey: .host)
        guard let host = IPv4Host(hostText) else {
            throw DecodingError.dataCorruptedError(forKey: .host, in: container, debugDescription: "IPv4 アドレスではない")
        }
        let eojText = try container.decode(String.self, forKey: .eoj)
        guard let eoj = Hex.bytes(eojText), eoj.count == 3 else {
            throw DecodingError.dataCorruptedError(forKey: .eoj, in: container, debugDescription: "EOJ は 6 桁の 16 進")
        }
        self.init(
            host: host, eoj: EOJ(eoj[0], eoj[1], eoj[2]),
            settingsKey: try container.decode(String.self, forKey: .settingsKey)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(host.description, forKey: .host)
        try container.encode(Hex.string(eoj.bytes), forKey: .eoj)
        try container.encode(settingsKey, forKey: .settingsKey)
    }
}

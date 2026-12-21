/// ECHONET Lite サービス（規格書 第2部 §3.2.5）
public struct ESV: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public var rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: UInt8) {
        self.rawValue = rawValue
    }

    // 要求
    public static let setI = ESV(0x60)
    public static let setC = ESV(0x61)
    public static let get = ESV(0x62)
    public static let infReq = ESV(0x63)
    public static let setGet = ESV(0x6E)

    // 応答・通知
    public static let setRes = ESV(0x71)
    public static let getRes = ESV(0x72)
    public static let inf = ESV(0x73)
    public static let infc = ESV(0x74)
    public static let infcRes = ESV(0x7A)
    public static let setGetRes = ESV(0x7E)

    // 不可応答（SNA）
    public static let setISNA = ESV(0x50)
    public static let setCSNA = ESV(0x51)
    public static let getSNA = ESV(0x52)
    public static let infSNA = ESV(0x53)
    public static let setGetSNA = ESV(0x5E)

    public var isRequest: Bool { (0x60...0x6F).contains(rawValue) }

    public var isNotAvailable: Bool { (0x50...0x5F).contains(rawValue) }

    /// SetGet 系は、プロパティの並びが Set 用と Get 用の2つある
    public var hasTwoPropertyLists: Bool {
        self == .setGet || self == .setGetRes || self == .setGetSNA
    }

    public var description: String {
        Self.names[rawValue] ?? "ESV(0x\(Hex.string([rawValue])))"
    }

    private static let names: [UInt8: String] = [
        0x60: "SetI", 0x61: "SetC", 0x62: "Get", 0x63: "INF_REQ", 0x6E: "SetGet",
        0x71: "Set_Res", 0x72: "Get_Res", 0x73: "INF", 0x74: "INFC", 0x7A: "INFC_Res", 0x7E: "SetGet_Res",
        0x50: "SetI_SNA", 0x51: "SetC_SNA", 0x52: "Get_SNA", 0x53: "INF_SNA", 0x5E: "SetGet_SNA",
    ]
}

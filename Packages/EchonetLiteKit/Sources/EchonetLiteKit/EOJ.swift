/// ECHONET オブジェクト（クラスグループ、クラス、インスタンス）
public struct EOJ: Hashable, Sendable, CustomStringConvertible {
    public var classGroup: UInt8
    public var classCode: UInt8
    public var instance: UInt8

    public init(_ classGroup: UInt8, _ classCode: UInt8, _ instance: UInt8) {
        self.classGroup = classGroup
        self.classCode = classCode
        self.instance = instance
    }

    public var bytes: [UInt8] { [classGroup, classCode, instance] }

    public var description: String { Hex.string(bytes) }

    public func isSameClass(as other: EOJ) -> Bool {
        classGroup == other.classGroup && classCode == other.classCode
    }

    /// DEOJ として `object` 宛てか。インスタンス 0x00 はそのクラスの全インスタンス宛て（規格書 第2部 §3.2.4）
    public func addresses(_ object: EOJ) -> Bool {
        isSameClass(as: object) && (instance == 0x00 || instance == object.instance)
    }

    public static let nodeProfile = EOJ(0x0E, 0xF0, 0x01)

    /// コントローラ。公式アプリも SEOJ にこれを使っていた（docs/airy-protocol.md §3）
    public static let controller = EOJ(0x05, 0xFF, 0x01)

    public static func homeAirConditioner(instance: UInt8 = 0x01) -> EOJ {
        EOJ(0x01, 0x30, instance)
    }
}

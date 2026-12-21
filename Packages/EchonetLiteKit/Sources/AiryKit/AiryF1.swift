/// 系統への操作。0xF1 の対象の系統のグループで、1バイトだけを変える
public enum AiryChannelCommand: Sendable, Hashable {
    /// 運転を ON（`0x31`）か OFF（`0x30`）にする。キープ（`0x32`）は書かない。公式アプリの「OFF／キープ」も `0x30` を書く
    case operation(on: Bool)
    /// 設定温度（℃）
    case setpoint(Int)
    /// 風量。`unknown` は書けない
    case fan(AiryFan)
    /// おすすめタイマーを ON（`0x31`）か OFF（`0x30`）にする。生活パターンは時間帯（0xF4、0xF5）に書かれるもので、このバイトではない
    case timer(on: Bool)
}

/// 0xF1（系統ごとの設定）の生バイト（docs/airy-protocol.md §3）
///
/// 7 バイトのグループが並ぶ（実機は 28 バイト = 4 グループ）。各グループは `[運転状態][設定温度][風量][?][?][?][おすすめタイマー]`。
/// 読んだバイトをそのまま持つ。書くときは、対象の1バイトだけを変えた、同じ長さのバイト列を作る。
/// parse した値から組み立て直したり、21 バイトに切り詰めたりしない（keep、知らないバイト、4つ目のグループを壊さないため）
public struct AiryF1: Sendable, Hashable {
    public static let groupLength = 7

    enum Offset {
        static let operation = 0
        static let setpoint = 1
        static let fan = 2
        static let timer = 6
    }

    /// 読んだとおりのバイト列
    public let bytes: [UInt8]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// 7 バイトそろっているグループの数。端数のバイトはどのグループにも入らず、書くときもそのまま残る
    public var groupCount: Int { bytes.count / Self.groupLength }

    /// グループ `index` の 7 バイト
    public func group(_ index: Int) -> [UInt8]? {
        guard index >= 0, index < groupCount else { return nil }
        let start = index * Self.groupLength
        return Array(bytes[start..<start + Self.groupLength])
    }

    /// 表示する系統（グループの番号）。グループ 0–2 と、4つ目以降のグループのうち全部 0 ではないもの
    ///
    /// グループ 0、1、2 が系統 A、B、C で、公式アプリは4つ目のグループを表示しなかった（observed-app）。
    /// 4つ目はこれまで常に全部 0 で、系統 D（床あったか）の枠らしい。
    /// 0 でなければその系統があると考えて表示する、というのは推測（inferred）で、確かめていない
    public var channelIndices: [Int] {
        (0..<groupCount).filter { index in
            index < 3 || group(index)!.contains { $0 != 0 }
        }
    }

    public func operation(of channel: Int) -> AiryOperation? {
        byte(Offset.operation, of: channel).map(AiryOperation.init(byte:))
    }

    public func setpoint(of channel: Int) -> Int? {
        byte(Offset.setpoint, of: channel).map(Int.init)
    }

    public func fan(of channel: Int) -> AiryFan? {
        byte(Offset.fan, of: channel).map(AiryFan.init(byte:))
    }

    public func timer(of channel: Int) -> AiryToggle? {
        byte(Offset.timer, of: channel).map(AiryToggle.init(byte:))
    }

    /// 表示する系統。室温は `roomTemperatures`（0xFA）の同じ番号のバイトから取る
    public func channels(roomTemperatures: [UInt8]?) -> [AiryChannel] {
        channelIndices.map { index in
            let room = roomTemperatures.flatMap { index < $0.count ? $0[index] : nil }
            return AiryChannel(index: index, bytes: group(index)!, roomTemperatureByte: room)
        }
    }

    /// `command` を系統 `channel` に当てた結果。変わるのは1バイトだけで、長さは変わらない。
    /// 運転状態のバイトには `0x30` か `0x31` しか書かない。ほかのグループにある `0x32`（keep）はそのまま残る
    public func applying(_ command: AiryChannelCommand, to channel: Int) throws(AiryError) -> AiryF1 {
        guard channelIndices.contains(channel) else { throw .noSuchChannel(channel) }
        let target = try Self.target(of: command)
        return replacing(target.offset, of: channel, with: target.byte)
    }

    /// `command` を系統 `channel` に当てた値になっているか（書いた後に読み直して確かめる）。
    /// 運転 ON（`0x31`）は、機器が自分で keep（`0x32`）に切り替えることがあるので、`0x32` でもよい
    func shows(_ command: AiryChannelCommand, on channel: Int) -> Bool {
        guard let target = try? Self.target(of: command), let actual = byte(target.offset, of: channel) else { return false }
        // 運転状態を書いた後に機器が keep（0x32）にするのは、ON でも OFF でもありうる（人感センサーとおすすめタイマー。
        // 公式アプリの「OFF／キープ」も 0x30 を書き、キープにするかは機器が決める）ので、書いた結果として受け入れる
        return actual == target.byte
            || (target.offset == Offset.operation && actual == AiryOperation.keep.byte)
    }

    /// `command` が変えるバイトの、グループ内オフセットと値
    private static func target(of command: AiryChannelCommand) throws(AiryError) -> (offset: Int, byte: UInt8) {
        switch command {
        case .operation(let on):
            return (Offset.operation, on ? 0x31 : 0x30)
        case .setpoint(let celsius):
            guard let byte = UInt8(exactly: celsius) else { throw .unwritableValue }
            return (Offset.setpoint, byte)
        case .fan(let fan):
            guard AiryFan.settable.contains(fan) else { throw .unwritableValue }
            return (Offset.fan, fan.byte)
        case .timer(let on):
            return (Offset.timer, on ? 0x31 : 0x30)
        }
    }

    /// 系統 `channel` の運転状態のバイトを `byte` にした結果（主電源を入れた後に系統を戻すときに使う）
    func replacingOperation(of channel: Int, with byte: UInt8) -> AiryF1 {
        precondition(byte == 0x30 || byte == 0x31, "運転状態には 0x30 か 0x31 だけを書く")
        return replacing(Offset.operation, of: channel, with: byte)
    }

    private func byte(_ offset: Int, of channel: Int) -> UInt8? {
        guard channel >= 0, channel < groupCount else { return nil }
        return bytes[channel * Self.groupLength + offset]
    }

    private func replacing(_ offset: Int, of channel: Int, with byte: UInt8) -> AiryF1 {
        var bytes = bytes
        bytes[channel * Self.groupLength + offset] = byte
        return AiryF1(bytes)
    }
}

/// 系統1つ（0xF1 のグループ1つと、0xFA の同じ番号のバイト）
public struct AiryChannel: Sendable, Hashable, Identifiable {
    /// グループの番号。0、1、2 が系統 A、B、C
    public let index: Int
    /// 0xF1 のこのグループの 7 バイト（読んだとおり）
    public let bytes: [UInt8]
    /// `FA[index]`（読んだとおり）。0xFA が読めなかったか、短ければ nil
    public let roomTemperatureByte: UInt8?

    public init(index: Int, bytes: [UInt8], roomTemperatureByte: UInt8?) {
        precondition(bytes.count == AiryF1.groupLength, "0xF1 のグループは 7 バイト")
        self.index = index
        self.bytes = bytes
        self.roomTemperatureByte = roomTemperatureByte
    }

    public var id: Int { index }

    /// 公式アプリの表示の名前（A、B、C、D）。部屋の名前は機器から取れないので、ユーザーが入れる
    public var label: String {
        index < 26 ? String(Character(Unicode.Scalar(UInt8(0x41 + index)))) : "\(index + 1)"
    }

    public var operation: AiryOperation { AiryOperation(byte: bytes[AiryF1.Offset.operation]) }

    /// 設定温度（℃）。符号なし 1 バイトで、オフセットも倍率も無い
    public var setpoint: Int { Int(bytes[AiryF1.Offset.setpoint]) }

    public var fan: AiryFan { AiryFan(byte: bytes[AiryF1.Offset.fan]) }

    /// おすすめタイマー
    public var timer: AiryToggle { AiryToggle(byte: bytes[AiryF1.Offset.timer]) }

    /// 室温（℃）。`0xFF` と `0xC8` は温度ではなく「値なし」として nil にする（docs/airy-protocol.md §4）。
    /// ベース系統の室温も、0℃ に置き換えずに FA の値をそのまま出す（CLAUDE.md。説明書との食い違いは未決）
    public var roomTemperature: Int? {
        guard let byte = roomTemperatureByte, byte != 0xFF, byte != 0xC8 else { return nil }
        return Int(byte)
    }
}

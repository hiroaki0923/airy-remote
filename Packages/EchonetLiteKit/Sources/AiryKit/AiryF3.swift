/// 0xF3 の生バイト（docs/airy-protocol.md §5）
///
/// 実機は 36 バイト。分かっているのは、系統ごとの人感連動（`F3[27..30]`。系統 A、B、C、D の順に `0x31` ON、`0x30` OFF）だけ。
/// 公式アプリで系統 B を切り替えて確かめたのは `F3[28]` で、ほかの系統は並びからの推定。
/// 読んだバイトをそのまま持ち、書くときは、対象の1バイトだけを変えた、同じ長さのバイト列を作る（0xF1 と同じ）
public struct AiryF3: Sendable, Hashable {
    static let motionSensorOffset = 27
    static let motionSensorCount = 4

    /// 読んだとおりのバイト列
    public let bytes: [UInt8]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// 系統 `channel`（0 始まり）の人感連動。その位置まで読めていなければ nil
    public func motionSensor(of channel: Int) -> AiryToggle? {
        Self.index(of: channel, in: bytes).map { AiryToggle(byte: bytes[$0]) }
    }

    /// 系統 `channel` の人感連動のバイトだけを変えたもの。その位置が無ければ nil
    public func settingMotionSensor(_ on: Bool, of channel: Int) -> AiryF3? {
        guard let index = Self.index(of: channel, in: bytes) else { return nil }
        var bytes = bytes
        bytes[index] = AiryToggle(on).byte
        return AiryF3(bytes)
    }

    private static func index(of channel: Int, in bytes: [UInt8]) -> Int? {
        guard channel >= 0, channel < motionSensorCount, bytes.count > motionSensorOffset + channel else { return nil }
        return motionSensorOffset + channel
    }
}

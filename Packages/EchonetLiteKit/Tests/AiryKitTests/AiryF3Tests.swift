import AiryKit
import EchonetLiteKit
import Testing

struct AiryF3Tests {
    /// 実機の 0xF3 と同じ長さ（36 バイト）で、人感連動のところ（`F3[27..30]`）だけを実機と同じ値にしたもの。
    /// ほかのバイトは意味が分かっていないので、見分けられる埋め草を入れてある（推測で作った値）
    static let bytes: [UInt8] = (0..<36).map { [27: 0x31, 28: 0x31, 29: 0x30, 30: 0x30][$0] ?? UInt8(0xA0 + $0) }

    @Test func readsTheMotionSensorOfEachChannel() {
        let f3 = AiryF3(Self.bytes)
        #expect((0..<4).map { f3.motionSensor(of: $0) } == [.on, .on, .off, .off])
        #expect(f3.motionSensor(of: 4) == nil)
        #expect(f3.motionSensor(of: -1) == nil)
    }

    @Test func changesOnlyTheByteOfOneChannel() throws {
        // 公式アプリで系統 B の人感連動を OFF にすると、F3[28] だけが 31 から 30 に変わった（docs/airy-protocol.md §5）
        let off = try #require(AiryF3(Self.bytes).settingMotionSensor(false, of: 1))
        #expect(differences(Self.bytes, off.bytes) == [28])
        #expect(off.bytes[28] == 0x30)
        #expect(off.settingMotionSensor(true, of: 1)?.bytes == Self.bytes)
        #expect(differences(Self.bytes, try #require(AiryF3(Self.bytes).settingMotionSensor(true, of: 2)).bytes) == [29])
    }

    @Test func aShorterValueHasNoSettingPastItsEnd() {
        let short = AiryF3(Array(Self.bytes.prefix(29)))  // 系統 B まで
        #expect(short.motionSensor(of: 1) == .on)
        #expect(short.motionSensor(of: 2) == nil)
        #expect(short.settingMotionSensor(true, of: 2) == nil)
        #expect(AiryF3([]).motionSensor(of: 0) == nil)
    }

    @Test func anUnknownValueIsKeptAsItIs() {
        var bytes = Self.bytes
        bytes[27] = 0x00
        #expect(AiryF3(bytes).motionSensor(of: 0) == .unknown(0x00))
    }

    @Test func theUnitReadsItFromF3() {
        let identity = Fixture.identity
        #expect(AiryUnit(identity: identity, properties: [0xF3: Self.bytes]).motionSensor(of: 2) == .off)
        #expect(AiryUnit(identity: identity, properties: [:]).motionSensor(of: 0) == nil)
    }
}

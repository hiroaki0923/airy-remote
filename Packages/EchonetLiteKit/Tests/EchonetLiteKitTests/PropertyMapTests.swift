import EchonetLiteKit
import Testing

/// エアリーのプロパティマップ（docs/airy-protocol.md §2）
struct PropertyMapTests {
    static let announceEPCs: Set<UInt8> = [0x80, 0x81, 0x88, 0x8F, 0xA0, 0xB0, 0xB4, 0xF0, 0xF1, 0xF9]
    static let setEPCs: Set<UInt8> = [
        0x80, 0x81, 0x87, 0x8F, 0x97, 0x99, 0xA0, 0xB0, 0xB3, 0xB4, 0xF0, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF9,
    ]
    /// 0x9E をビットマップ形式にしたもの。EDT[n] のビット b が EPC 0x80 + 0x10·b + (n−1) を表すとして手で組んだ
    ///
    /// EDT[1] = 0x8D（0x80、0xA0、0xB0、0xF0）、EDT[2] = 0x81（0x81、0xF1）、EDT[3] = 0x80（0xF2）、
    /// EDT[4] = 0x88（0xB3、0xF3）、EDT[5] = 0x88（0xB4、0xF4）、EDT[6] = 0x80（0xF5）、EDT[8] = 0x03（0x87、0x97）、
    /// EDT[10] = 0x82（0x99、0xF9）、EDT[16] = 0x01（0x8F）
    static let setMapBitmap = "11 8D 81 80 88 88 80 00 03 00 82 00 00 00 00 00 01"

    @Test func decodesTheListForm() throws {
        #expect(try PropertyMap.decode(#require(Hex.bytes("0A8081888FA0B0B4F0F1F9"))) == Self.announceEPCs)
    }

    @Test func encodesFewerThanSixteenAsAList() {
        #expect(Hex.string(PropertyMap.encode(Self.announceEPCs)) == "0A8081888FA0B0B4F0F1F9")
    }

    @Test func encodesSixteenOrMoreAsABitmap() throws {
        let edt = PropertyMap.encode(Self.setEPCs)
        #expect(edt == Hex.bytes(Self.setMapBitmap))
        #expect(try PropertyMap.decode(edt) == Self.setEPCs)
    }

    @Test func roundTripsTheGetMap() throws {
        // ログに残っていた 0x9F（ライブラリが列挙形式に直した後のもの）の EPC
        let listed = try #require(Hex.bytes(
            "8081828485868788898A8C8D8F97999A9D9E9FA0AAB0B3B4B9BABBBECDF0F1F2F3F4F5F6F7F8F9FAFBFCFDFE"
        ))
        // 2026-09-27 に実機から受け取った 0x9F の EDT（ネットワーク上のビットマップ形式のまま）
        let received = try #require(Hex.bytes("2C 8D 81 81 88 89 81 81 83 81 8B 8F 88 81 93 8A 03"))
        #expect(PropertyMap.encode(listed) == received)
        #expect(try PropertyMap.decode(received) == Set(listed))
    }

    @Test func rejectsLengthsThatDoNotMatchTheCount() {
        #expect(throws: PropertyMapError.empty) { try PropertyMap.decode([]) }
        #expect(throws: PropertyMapError.invalidLength(count: 3, length: 3)) {
            try PropertyMap.decode([0x03, 0x80, 0x81])
        }
        // 16 件以上なのに列挙形式（兄弟リポジトリのログの形）は、規格どおりの形ではない
        #expect(throws: PropertyMapError.invalidLength(count: 17, length: 18)) {
            try PropertyMap.decode(Hex.bytes("118081878F9799A0B0B3B4F0F1F2F3F4F5F9")!)
        }
    }
}

import AiryKit
import EchonetLiteKit
import Foundation
import Testing

/// 読んだ EPC の解釈（docs/airy-protocol.md §3–§6）
struct AiryUnitTests {
    static func unit(_ values: [UInt8: String]) -> AiryUnit {
        AiryUnit(identity: Fixture.identity, properties: values.mapValues { Hex.bytes($0)! })
    }

    /// 2025 年に受け取った値（0x80、0xB0、0xBE、0xFA、0xF1、0xF0）と、`Snapshot.sanitized` の 0x88、0xB4
    static let received2025: [UInt8: String] = [
        0x80: "30", 0x88: "42", 0xB0: "42", 0xB4: "3C", 0xBE: "1D", 0xF0: "30303030",
        0xF1: Hex.string(Vectors.received2025), 0xFA: Hex.string(Vectors.roomTemperatures2025),
    ]

    @Test func readsTheValuesReceivedIn2025() {
        let unit = Self.unit(Self.received2025)
        #expect(unit.power == .on)
        #expect(unit.mode == .cooling)
        #expect(unit.modeSetting == .cooling)
        #expect(unit.dehumidifyStrength == .medium)
        #expect(unit.outdoorTemperature == 29)
        #expect(unit.away == .off)
        #expect(unit.fault == false)
        #expect(unit.channels.map(\.label) == ["A", "B", "C"])
        #expect(unit.channels.map(\.roomTemperature) == [28, 28, 23])
        #expect(unit.channels.map(\.operation) == [.off, .on, .off])
    }

    @Test func powerIsTheReverseOfTheChannelOperation() {
        // 0x80 は 0x30 が ON、0xF1 の運転状態は 0x31 が on
        #expect(Self.unit([0x80: "30"]).power == .on)
        #expect(Self.unit([0x80: "31"]).power == .off)
        #expect(Self.unit([0x80: "32"]).power == .unknown(0x32))
        #expect(AiryOperation(byte: 0x30) == .off)
        #expect(AiryOperation(byte: 0x31) == .on)
    }

    @Test func outdoorTemperatureIsASignedByte() {
        #expect(Self.unit([0xBE: "1D"]).outdoorTemperature == 29)
        #expect(Self.unit([0xBE: "F6"]).outdoorTemperature == -10)
        #expect(Self.unit([0xBE: "81"]).outdoorTemperature == -127)
        #expect(Self.unit([0xBE: "7D"]).outdoorTemperature == 125)
        // 0x7E は測定不能。0x7F と 0x80 は範囲の外
        #expect(Self.unit([0xBE: "7E"]).outdoorTemperature == nil)
        #expect(Self.unit([0xBE: "7F"]).outdoorTemperature == nil)
        #expect(Self.unit([0xBE: "80"]).outdoorTemperature == nil)
        // FA[5] は外気温らしいが使わない
        #expect(Self.unit([0xFA: Hex.string(Vectors.roomTemperatures2025)]).outdoorTemperature == nil)
    }

    @Test func readsTheModesTheOfficialAppWrites() {
        #expect(Self.unit([0xB0: "43"]).modeSetting == .heating)
        #expect(Self.unit([0xB0: "44", 0xB4: "46"]).modeSetting == .dehumidify(.weak))
        #expect(Self.unit([0xB0: "44", 0xB4: "3C"]).modeSetting == .dehumidify(.medium))
        #expect(Self.unit([0xB0: "44", 0xB4: "32"]).modeSetting == .dehumidify(.strong))
        // 公式アプリの選択肢に無いもの
        #expect(Self.unit([0xB0: "44", 0xB4: "37"]).dehumidifyStrength == .other(0x37))
        #expect(Self.unit([0xB0: "44", 0xB4: "37"]).modeSetting == nil)
        #expect(Self.unit([0xB0: "44"]).modeSetting == nil)
        #expect(Self.unit([0xB0: "41"]).mode == .other(0x41))
        #expect(Self.unit([0xB0: "41"]).modeSetting == nil)
    }

    @Test func readsAwayFromTheSecondByteOfF0AndFault() {
        #expect(Self.unit([0xF0: "30313030"]).away == .on)
        #expect(Self.unit([0xF0: "30"]).away == nil)
        #expect(Self.unit([0x88: "41"]).fault == true)
        #expect(Self.unit([0x88: "40"]).fault == nil)
    }

    /// ピークカットは 0xF9（173 バイト）の 155 バイト目。`01` で ON、`00` で OFF（壁のリモコンで切り替えて見た値。docs/airy-protocol.md §5）
    @Test func readsPeakCutFromF9() {
        func f9(_ byte: UInt8, length: Int = 173) -> String {
            var bytes = [UInt8](repeating: 0, count: length)
            if length > AiryUnit.peakCutIndex { bytes[AiryUnit.peakCutIndex] = byte }
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        #expect(Self.unit([0xF9: f9(0x01)]).peakCut == true)
        #expect(Self.unit([0xF9: f9(0x00)]).peakCut == false)
        #expect(Self.unit([0xF9: f9(0x31)]).peakCut == nil)  // 知らない値
        #expect(Self.unit([0xF9: f9(0x01, length: 154)]).peakCut == nil)  // 短い
        #expect(Self.unit([:]).peakCut == nil)
    }

    @Test func whatWasNotReadIsNil() {
        let unit = Self.unit([0x80: "", 0xB0: "4242"])
        #expect(unit.properties.keys.sorted() == [0xB0])  // 空の EDT（PDC 0）は入れない
        #expect(unit.power == nil)
        #expect(unit.mode == nil)  // 長さが違う
        #expect(unit.outdoorTemperature == nil)
        #expect(unit.away == nil)
        #expect(unit.fault == nil)
        #expect(unit.f1 == nil)
        #expect(unit.channels.isEmpty)
    }

    @Test func channelsWithoutFAHaveNoRoomTemperature() {
        let unit = Self.unit([0xF1: Hex.string(Vectors.received2025)])
        #expect(unit.channels.count == 3)
        #expect(unit.channels.allSatisfy { $0.roomTemperature == nil })
    }
}

struct AiryIdentityTests {
    static let serial = Array("ABCDEFGHIJKL".utf8)  // 偽の製造番号
    static let host = IPv4Host("192.0.2.1")!

    @Test func theKeyFollowsTheSerialNumberNotTheAddress() {
        let first = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Self.serial)
        let moved = AiryIdentity(host: IPv4Host("192.0.2.7")!, eoj: .homeAirConditioner(), serialNumber: Self.serial)
        let another = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Array("ABCDEFGHIJKM".utf8))
        #expect(first.settingsKey == moved.settingsKey)
        #expect(first.settingsKey != another.settingsKey)
        #expect(first.settingsKey.hasPrefix("s"))
        #expect(first.settingsKey.count == 17)
    }

    @Test func withoutASerialNumberTheKeyFollowsTheAddress() {
        let first = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: nil)
        let moved = AiryIdentity(host: IPv4Host("192.0.2.7")!, eoj: .homeAirConditioner(), serialNumber: nil)
        #expect(first.settingsKey.hasPrefix("h"))
        #expect(first.settingsKey != moved.settingsKey)
        #expect(AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: []).settingsKey == first.settingsKey)
    }

    /// 0x8D が無ければ 0x83（ノードプロファイルの識別番号）から作る。IP が変わっても変わらず、0x8D から作ったものとは混ざらない
    @Test func withoutASerialNumberTheKeyFollowsTheIdentificationNumber() {
        let identification = [0xFE, 0x00, 0x00, 0x88] + [UInt8](repeating: 0x00, count: 12) + [0x05]  // 偽の識別番号
        let first = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: nil, identificationNumber: identification)
        let moved = AiryIdentity(host: IPv4Host("192.0.2.7")!, eoj: .homeAirConditioner(), serialNumber: [], identificationNumber: identification)
        #expect(first.settingsKey == moved.settingsKey)
        #expect(first.settingsKey.hasPrefix("n"))
        #expect(first.settingsKey.count == 17)
        #expect(first.keySource == .identificationNumber)
        #expect(first.keySurvivesAddressChange)
        // 同じバイト列でも、0x8D から作ったキーとは別
        #expect(first.settingsKey != AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: identification).settingsKey)
        // 0x8D があれば、0x83 は使わない
        let both = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Self.serial, identificationNumber: identification)
        #expect(both.settingsKey == AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Self.serial).settingsKey)
        #expect(both.keySource == .serialNumber)
    }

    /// 番号を入れていない機器（空白や 0 だけ）が何台もあると、同じキーになってしまう。それは無いものとして次に回す
    @Test func blankNumbersArePassedOver() {
        let identification = [0xFE, 0x00, 0x00, 0x88] + [UInt8](repeating: 0x00, count: 12) + [0x05]
        for blank: [UInt8] in [[], [UInt8](repeating: 0x20, count: 12), [UInt8](repeating: 0x00, count: 12), [0xFF, 0xFF]] {
            let identity = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: blank, identificationNumber: identification)
            #expect(identity.keySource == .identificationNumber, "\(blank)")
            let neither = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: blank, identificationNumber: blank)
            #expect(neither.keySource == .address, "\(blank)")
            #expect(!neither.keySurvivesAddressChange)
        }
        // ASCII の '0' だけの製造番号（偽のエアリーの既定値）は、番号として使う
        #expect(AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Array("000000000000".utf8)).keySource == .serialNumber)
    }

    @Test func tellsWhereTheKeyCameFrom() {
        #expect(AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Self.serial).keySource == .serialNumber)
        #expect(AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: nil).keySource == .address)
        #expect(AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), settingsKey: "test").keySource == .other)
        #expect(AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), settingsKey: "sXYZ").keySource == .other)
    }

    @Test func neverSpellsOutTheSerialNumber() throws {
        let identity = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(), serialNumber: Self.serial)
        let serial = String(decoding: Self.serial, as: UTF8.self)
        let encoded = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
        for text in [identity.description, identity.settingsKey, encoded, "\(identity)"] {
            #expect(!text.contains(serial))
            #expect(!text.contains(Hex.string(Self.serial)))
        }
        #expect(identity.description == "192.0.2.1 013001")
    }

    @Test func survivesARoundTripThroughJSON() throws {
        let identity = AiryIdentity(host: Self.host, eoj: .homeAirConditioner(instance: 2), serialNumber: Self.serial)
        let decoded = try JSONDecoder().decode(AiryIdentity.self, from: JSONEncoder().encode(identity))
        #expect(decoded == identity)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(AiryIdentity.self, from: Data(#"{"host":"x","eoj":"013001","settingsKey":"k"}"#.utf8))
        }
    }
}

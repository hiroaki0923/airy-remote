import EchonetLiteKit
import Testing

/// テストベクタは docs/airy-protocol.md の実機の値
struct FrameTests {
    /// 公式アプリが 2023 年に送った「系統 B を OFF」の SetC
    static let officialOffFrame = """
        10 81 00 4A  05 FF 01  01 30 01  61  01  F1 1C
        30 1C 41 30 00 00 30   30 1C 41 30 00 00 30   30 1B 41 30 00 00 30   00 00 00 00 00 00 00
        """
    /// 同じく「系統 B を ON」。違いは TID と EDT[7] だけ
    static let officialOnFrame = """
        10 81 00 4B  05 FF 01  01 30 01  61  01  F1 1C
        30 1C 41 30 00 00 30   31 1C 41 30 00 00 30   30 1B 41 30 00 00 30   00 00 00 00 00 00 00
        """

    @Test func decodesTheOfficialSetC() throws {
        let frame = try Frame(decoding: #require(Hex.bytes(Self.officialOffFrame)))
        #expect(frame.tid == 0x004A)
        #expect(frame.seoj == .controller)
        #expect(frame.deoj == .homeAirConditioner())
        #expect(frame.esv == .setC)
        #expect(frame.properties.count == 1)
        #expect(frame.properties[0].epc == 0xF1)
        #expect(frame.properties[0].edt.count == 28)
        #expect(frame.properties[0].edt[7] == 0x30)
        #expect(frame.getProperties.isEmpty)
    }

    @Test func onAndOffDifferOnlyInTIDAndGroupOneState() throws {
        let off = try Frame(decoding: #require(Hex.bytes(Self.officialOffFrame)))
        let on = try Frame(decoding: #require(Hex.bytes(Self.officialOnFrame)))
        #expect(on.tid == 0x004B)
        #expect(on.properties[0].edt[7] == 0x31)
        let differing = zip(off.properties[0].edt, on.properties[0].edt).enumerated().filter { $1.0 != $1.1 }.map(\.offset)
        #expect(differing == [7])
    }

    @Test(arguments: [officialOffFrame, officialOnFrame, "10 81 00 02 05 FF 01 01 30 01 62 01 8A 00"])
    func encodingRestoresTheBytes(_ hex: String) throws {
        let bytes = try #require(Hex.bytes(hex))
        #expect(try Frame(decoding: bytes).encoded() == bytes)
    }

    @Test func decodesAGetWithAnEmptyEDT() throws {
        let frame = try Frame(decoding: #require(Hex.bytes("10 81 00 02 05 FF 01 01 30 01 62 01 8A 00")))
        #expect(frame.esv == .get)
        #expect(frame.properties == [Property(epc: 0x8A)])
    }

    @Test func setGetHasTwoPropertyLists() throws {
        let frame = Frame(
            tid: 7, seoj: .controller, deoj: .homeAirConditioner(), esv: .setGet,
            properties: [Property(epc: 0x80, edt: [0x30])], getProperties: [Property(epc: 0xB0)]
        )
        let bytes = frame.encoded()
        #expect(Hex.string(bytes) == "1081000705FF010130016E01800130" + "01B000")
        #expect(try Frame(decoding: bytes) == frame)
    }

    @Test func rejectsMalformedFrames() throws {
        #expect(throws: FrameDecodingError.tooShort(length: 3)) {
            try Frame(decoding: [0x10, 0x81, 0x00])
        }
        #expect(throws: FrameDecodingError.unsupportedHeader(ehd1: 0x10, ehd2: 0x82)) {
            try Frame(decoding: Hex.bytes("10 82 00 02 05 FF 01 01 30 01 62 01 8A 00")!)
        }
        // OPC が 2 なのに、プロパティは1つしかない
        #expect(throws: FrameDecodingError.truncated) {
            try Frame(decoding: Hex.bytes("10 81 00 02 05 FF 01 01 30 01 62 02 8A 00")!)
        }
        // PDC が 2 なのに、EDT が 1 バイトしかない
        #expect(throws: FrameDecodingError.truncated) {
            try Frame(decoding: Hex.bytes("10 81 00 02 05 FF 01 01 30 01 61 01 80 02 30")!)
        }
        #expect(throws: FrameDecodingError.trailingBytes(count: 1)) {
            try Frame(decoding: Hex.bytes("10 81 00 02 05 FF 01 01 30 01 62 01 8A 00 FF")!)
        }
    }
}

struct HexTests {
    @Test func acceptsSpacesAndRejectsJunk() {
        #expect(Hex.bytes("10 81\n00 4a") == [0x10, 0x81, 0x00, 0x4A])
        #expect(Hex.bytes("108") == nil)
        #expect(Hex.bytes("+1") == nil)
        #expect(Hex.bytes("zz") == nil)
        #expect(Hex.string([0x0A, 0xFF], separator: " ") == "0A FF")
    }
}

struct EOJTests {
    @Test func instanceZeroAddressesEveryInstance() {
        let airy = EOJ.homeAirConditioner(instance: 1)
        #expect(EOJ(0x01, 0x30, 0x00).addresses(airy))
        #expect(EOJ(0x01, 0x30, 0x01).addresses(airy))
        #expect(!EOJ(0x01, 0x30, 0x02).addresses(airy))
        #expect(!EOJ(0x02, 0x7B, 0x01).addresses(airy))
    }
}

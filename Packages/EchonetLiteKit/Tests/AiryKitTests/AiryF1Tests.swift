@testable import AiryKit
import EchonetLiteKit
import Testing

/// 0xF1 の読み方と、1バイトだけを変える書き方（docs/airy-protocol.md §3）
struct AiryF1Tests {
    static let commands: [AiryChannelCommand] = [
        .operation(on: true), .operation(on: false), .setpoint(16), .setpoint(30),
        .fan(.auto), .fan(.low), .fan(.high), .timer(on: true), .timer(on: false),
    ]

    @Test func turningChannelBOnAndOffReproducesTheOfficialApp() throws {
        #expect(try AiryF1(Vectors.officialOff).applying(.operation(on: true), to: 1).bytes == Vectors.officialOn)
        #expect(try AiryF1(Vectors.officialOn).applying(.operation(on: false), to: 1).bytes == Vectors.officialOff)
    }

    @Test func readsTheValuesReceivedIn2025() {
        let f1 = AiryF1(Vectors.received2025)
        #expect(f1.groupCount == 4)
        #expect(f1.channelIndices == [0, 1, 2])
        let channels = f1.channels(roomTemperatures: Vectors.roomTemperatures2025)
        #expect(channels.map(\.label) == ["A", "B", "C"])
        #expect(channels.map(\.operation) == [.off, .on, .off])
        #expect(channels.map(\.setpoint) == [27, 27, 23])
        #expect(channels.map(\.fan) == [.auto, .auto, .auto])
        #expect(channels.map(\.timer) == [.off, .on, .off])
        #expect(channels.map(\.roomTemperature) == [28, 28, 23])
        #expect(channels[1].bytes == Array(Vectors.received2025[7..<14]))
    }

    @Test func readsKeep() {
        let f1 = AiryF1(Vectors.keep2025)
        #expect(f1.operation(of: 1) == .keep)
        #expect(f1.timer(of: 1) == .on)
        #expect(f1.operation(of: 0) == .off)
    }

    @Test func keepOnAnotherChannelIsSentBackAsItWas() throws {
        let patched = try AiryF1(Vectors.keep2025).applying(.setpoint(26), to: 0).bytes
        #expect(differences(Vectors.keep2025, patched) == [1])
        #expect(patched[1] == 26)
        #expect(patched[7] == 0x32)
    }

    @Test func switchingAKeepChannelWritesOnOrOffNeverKeep() throws {
        let f1 = AiryF1(Vectors.keep2025)
        #expect(try f1.applying(.operation(on: false), to: 1).bytes[7] == 0x30)
        #expect(try f1.applying(.operation(on: true), to: 1).bytes[7] == 0x31)
    }

    @Test(arguments: [Vectors.officialOff, Vectors.officialOn, Vectors.received2025, Vectors.keep2025])
    func everyCommandChangesAtMostOneByteOfItsChannel(_ bytes: [UInt8]) throws {
        let f1 = AiryF1(bytes)
        for channel in f1.channelIndices {
            for command in Self.commands {
                let patched = try f1.applying(command, to: channel).bytes
                #expect(patched.count == bytes.count)
                let changed = differences(bytes, patched)
                #expect(changed.count <= 1)
                #expect(changed.allSatisfy { $0 / AiryF1.groupLength == channel })
                // 運転状態のバイトに 0x32（keep）を新しく書くことはない
                for group in 0..<f1.groupCount where patched[group * AiryF1.groupLength] == 0x32 {
                    #expect(bytes[group * AiryF1.groupLength] == 0x32)
                }
            }
        }
    }

    /// 書いた後に読み直した 0xF1 が、書いたとおりか
    @Test func whatWasWrittenIsRecognizedWhenReadBack() throws {
        let f1 = AiryF1(Vectors.received2025)
        for channel in f1.channelIndices {
            for command in Self.commands {
                #expect(try f1.applying(command, to: channel).shows(command, on: channel))
            }
        }
        // 系統 B は ON で、設定温度 27℃
        #expect(f1.shows(.operation(on: true), on: 1))
        #expect(!f1.shows(.operation(on: false), on: 1))
        #expect(!f1.shows(.setpoint(26), on: 1))
        #expect(!f1.shows(.operation(on: true), on: 3))  // 無いグループ
        // 運転状態を書いた系統を、機器が自分で keep にするのはかまわない。ON でも OFF でも
        // （公式アプリの「OFF／キープ」も 0x30 を書き、キープにするかは機器が決めると考えられる）
        let keep = AiryF1(Vectors.keep2025)
        #expect(keep.shows(.operation(on: true), on: 1))
        #expect(keep.shows(.operation(on: false), on: 1))
        #expect(!keep.shows(.setpoint(26), on: 1))
    }

    @Test func eachCommandWritesItsOwnByte() throws {
        let f1 = AiryF1(Vectors.received2025)
        // 系統 C（グループ 2、先頭は EDT[14]）
        #expect(try f1.applying(.setpoint(24), to: 2).bytes[15] == 24)
        #expect(try f1.applying(.fan(.low), to: 2).bytes[16] == 0x31)
        #expect(try f1.applying(.fan(.high), to: 2).bytes[16] == 0x32)
        #expect(try f1.applying(.fan(.auto), to: 1).bytes == Vectors.received2025)  // もう自動なので変わらない
        #expect(try f1.applying(.timer(on: true), to: 2).bytes[20] == 0x31)
        #expect(try f1.applying(.timer(on: false), to: 1).bytes[13] == 0x30)
        #expect(try f1.applying(.operation(on: true), to: 2).bytes[14] == 0x31)
    }

    @Test func keepsUnknownValuesAsTheyAre() throws {
        // 実機で見た値ではない。2025 年の値のグループ 0 に、知らない値を入れたもの
        var bytes = Vectors.received2025
        bytes[0] = 0x33
        bytes[2] = 0x42
        bytes[6] = 0x00
        let f1 = AiryF1(bytes)
        #expect(f1.operation(of: 0) == .unknown(0x33))
        #expect(f1.fan(of: 0) == .unknown(0x42))
        #expect(f1.timer(of: 0) == .unknown(0x00))
        let patched = try f1.applying(.setpoint(20), to: 1).bytes
        #expect(Array(patched[0..<7]) == Array(bytes[0..<7]))
    }

    @Test func showsTheFourthGroupOnlyWhenItIsNotAllZero() {
        #expect(AiryF1(Vectors.received2025).channelIndices == [0, 1, 2])
        // 実機で見た値ではない（4つ目のグループはこれまで常に全部 0）。グループ 0 を4つ目に写したもの
        let filled = Array(Vectors.received2025.prefix(21) + Vectors.received2025.prefix(7))
        let f1 = AiryF1(filled)
        #expect(f1.channelIndices == [0, 1, 2, 3])
        #expect(f1.channels(roomTemperatures: Vectors.roomTemperatures2025).last?.label == "D")
        // FA[3] は 2025 年も 0xFF。室温は「値なし」
        #expect(f1.channels(roomTemperatures: Vectors.roomTemperatures2025).last?.roomTemperature == nil)
    }

    @Test func keepsTheLengthItWasReadWith() throws {
        // 21 バイトの 0xF1 は実機では見ていない（custom MRA などがこの長さで扱っている）
        let short = Array(Vectors.received2025.prefix(21))
        let f1 = AiryF1(short)
        #expect(f1.channelIndices == [0, 1, 2])
        #expect(try f1.applying(.operation(on: true), to: 0).bytes.count == 21)
        // 端数のバイトはどのグループにも入らず、そのまま残る（実機で見た長さではない）
        let odd = Vectors.received2025 + [0x12, 0x34]
        let patched = try AiryF1(odd).applying(.setpoint(22), to: 2).bytes
        #expect(patched.count == 30)
        #expect(Array(patched.suffix(2)) == [0x12, 0x34])
    }

    @Test func refusesWhatItCannotWrite() {
        let f1 = AiryF1(Vectors.received2025)
        #expect(throws: AiryError.noSuchChannel(3)) { try f1.applying(.operation(on: true), to: 3) }
        #expect(throws: AiryError.noSuchChannel(4)) { try f1.applying(.operation(on: true), to: 4) }
        #expect(throws: AiryError.noSuchChannel(-1)) { try f1.applying(.operation(on: true), to: -1) }
        #expect(throws: AiryError.unwritableValue) { try f1.applying(.fan(.unknown(0x33)), to: 0) }
        #expect(throws: AiryError.unwritableValue) { try f1.applying(.setpoint(256), to: 0) }
        #expect(throws: AiryError.unwritableValue) { try f1.applying(.setpoint(-1), to: 0) }
    }

    @Test func roomTemperatureHasNoValueForFFAndC8() {
        let group = Array(Vectors.received2025.prefix(7))
        #expect(AiryChannel(index: 0, bytes: group, roomTemperatureByte: 0x1C).roomTemperature == 28)
        #expect(AiryChannel(index: 0, bytes: group, roomTemperatureByte: 0xFF).roomTemperature == nil)
        // 0xC8 は 2023 年の FA[5] に 109 回出てきた、無効を表すらしい値
        #expect(AiryChannel(index: 0, bytes: group, roomTemperatureByte: 0xC8).roomTemperature == nil)
        #expect(AiryChannel(index: 0, bytes: group, roomTemperatureByte: nil).roomTemperature == nil)
        // 0℃ はそのまま出す（ベース系統を 0℃ に置き換えない）
        #expect(AiryChannel(index: 0, bytes: group, roomTemperatureByte: 0x00).roomTemperature == 0)
    }
}

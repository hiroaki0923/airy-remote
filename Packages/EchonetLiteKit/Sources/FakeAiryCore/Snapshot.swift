import EchonetLiteKit
import Foundation

/// 偽のエアリーが返す値。キーは EPC（2 桁の 16 進）、値は EDT（16 進）
///
/// 実機の値（製造番号の入った 0x8D や 0xF2 を含む）は `local/`（gitignore 済み）に置く。
/// 既定の `sanitized` は、状態を表す値だけを実機から取り、個体や家を特定しうる値は伏せたもの。
public struct Snapshot: Codable, Sendable, Equatable {
    public var source: String?
    public var deviceObject: [String: String]

    public init(source: String? = nil, deviceObject: [String: String]) {
        self.source = source
        self.deviceObject = deviceObject
    }

    public init(contentsOf url: URL) throws {
        self = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
    }

    /// `epc` の値を `edt` に差し替えたもの。nil なら値を消す（Get マップには残るので、その EPC の Get は Get_SNA になる）
    public func replacing(_ epc: UInt8, with edt: [UInt8]?) -> Snapshot {
        var copy = self
        copy.deviceObject[Hex.string([epc])] = edt.map { Hex.string($0) }
        return copy
    }

    /// ベースの系統を `channel`（0 始まり。nil なら無し）にしたもの。0xF2 の 2〜5 文字目（系統 A〜D の種類）のうち、
    /// その系統を `1`（ベース）に、ほかの `1` を `3`（ふつうの系統）に書き換える。0xF2 が無いか短ければ、何も変えない
    public func settingBase(_ channel: Int?) -> Snapshot {
        guard var f2 = deviceObject["F2"].flatMap({ Hex.bytes($0) }), f2.count >= 5 else { return self }
        for index in 0..<4 {
            if index == channel {
                f2[1 + index] = 0x31
            } else if f2[1 + index] == 0x31 {
                f2[1 + index] = 0x33
            }
        }
        return replacing(0xF2, with: f2)
    }

    public func deviceProperties() throws(SnapshotError) -> [UInt8: [UInt8]] {
        var properties: [UInt8: [UInt8]] = [:]
        for (key, value) in deviceObject {
            guard let epc = Hex.bytes(key), epc.count == 1 else { throw .invalidEPC(key) }
            guard let edt = Hex.bytes(value) else { throw .invalidEDT(epc: key) }
            properties[epc[0]] = edt
        }
        return properties
    }

    /// 系統1つ分の、手を入れていない時間帯: 暖房の一日中型、夜型、朝夜型、冷房の一日中型、夜型、朝夜型（docs/airy-protocol.md §5）
    private static let untouchedTimers = "00FC0F0FFF3F00000000C03F00FC0F00FF3F" + "0000000FFF3F00000000C03F00000000FF3F"

    /// 2025 年に実機から受け取った値のうち、状態を表すものだけを残した既定値
    ///
    /// - 0x81（設置場所）、0x86（メーカ異常コード）、0x9A（積算運転時間）: 伏せた
    /// - 0x8C（商品コード）、0x8D（製造番号）: 伏せた
    /// - 0x97（現在時刻）: 13:00 にした。偽のエアリーは、おすすめタイマーをこの時刻で動かす（`FakeAiry.timeOfDay` が無いとき）。
    ///   13:00 は、暖房でも冷房でも、手を入れていない時間帯（一日中型）が通常運転の時刻
    /// - 0xF4、0xF5: おすすめタイマーの時間帯。系統 A、B、C は手を入れていない値、系統 D は無いので 0（2025 年の実機の値と同じ。利用者が決めた時間帯は入っていない）
    /// - 0xF2: 先頭の 5 文字（`03310`。2〜5 文字目が系統 A〜D の種類で、`1` の系統 C がベース、`0` の系統 D は無い）だけを入れ、
    ///   ほかはゼロで埋めた（`F2[40..51]` には製造番号が入っている）
    /// - 0xF6–0xF9、0xFB、0xFC: 中身が分からないので、観測した長さのゼロで埋めた
    /// - 0xF3: 人感連動（`F3[27..30]`。系統 A と B が ON、C と D が OFF）だけを入れ、ほかはゼロで埋めた
    /// - プロパティマップは、ログに残っていた列挙形式のまま（`ObjectState` がビットマップ形式に直す）
    public static let sanitized = Snapshot(
        source: "FakeAiryCore の既定値（2025 年の実機の値から、状態を表すものだけを残した）",
        deviceObject: [
            "80": "30",
            "81": "00",
            "82": "00004A00",
            "84": "0000",
            "85": "00000000",
            "86": "03000088000000",
            "87": "00",
            "88": "42",
            "89": "000A",
            "8A": "000088",
            "8C": "000000000000000000000000",
            "8D": "303030303030303030303030",
            "8F": "42",
            "97": "0D00",
            "99": "0000",
            "9A": "0000000000",
            "9D": "0A8081888FA0B0B4F0F1F9",
            "9E": "118081878F9799A0B0B3B4F0F1F2F3F4F5F9",
            "9F": "2C8081828485868788898A8C8D8F97999A9D9E9FA0AAB0B3B4B9BABBBECDF0F1F2F3F4F5F6F7F8F9FAFBFCFDFE",
            "A0": "41",
            "AA": "40",
            "B0": "42",
            "B3": "00",
            "B4": "3C",
            "B9": "0000",
            "BA": "35",
            "BB": "1A",
            "BE": "1D",
            "CD": "03",
            "F0": "30303030",
            "F1": "301B4130000030311B41300000313017413000003000000000000000",
            "F2": "3033333130" + String(repeating: "00", count: 48),
            "F3": String(repeating: "00", count: 27) + "31313030" + String(repeating: "00", count: 5),
            "F4": untouchedTimers + untouchedTimers,
            "F5": untouchedTimers + String(repeating: "00", count: 36),
            "F6": String(repeating: "00", count: 4),
            "F7": String(repeating: "00", count: 96),
            "F8": String(repeating: "00", count: 240),
            "F9": String(repeating: "00", count: 173),
            "FA": "1C1C17FF351D06",
            "FB": String(repeating: "00", count: 240),
            "FC": String(repeating: "00", count: 150),
        ]
    )
}

extension Snapshot {
    /// ほかのメーカーの普通のエアコン（エアリーではない `0x013001`）。値は推測で作った（実機のものではない）
    ///
    /// 0x8A は架空のコード（`FF FF FE`）で、0x9F に 0xF0–0xFE が無い。エアリーを探すテストとデモで、見分けられることを確かめるのに使う
    public static let otherAirConditioner = Snapshot(
        source: "FakeAiryCore のほかのメーカーのエアコン（推測で作った値）",
        deviceObject: [
            "80": "30", "8A": "FFFFFE", "8D": "303030303030303030303030", "B0": "42", "B3": "1A", "BB": "1A",
            "9D": "06808188A0B0B3",
            "9E": "058081A0B0B3",
            "9F": "118081828384888A8D8F9D9E9FA0B0B3BABB",
        ]
    )
}

public enum SnapshotError: Error, Equatable, CustomStringConvertible {
    case invalidEPC(String)
    case invalidEDT(epc: String)
    case missingPropertyMap(epc: UInt8)
    case invalidPropertyMap(epc: UInt8)

    public var description: String {
        switch self {
        case .invalidEPC(let key): "EPC が 2 桁の 16 進ではない: \(key)"
        case .invalidEDT(let epc): "EPC \(epc) の EDT が 16 進ではない"
        case .missingPropertyMap(let epc): "プロパティマップ 0x\(Hex.string([epc])) が無い"
        case .invalidPropertyMap(let epc): "プロパティマップ 0x\(Hex.string([epc])) を読めない"
        }
    }
}

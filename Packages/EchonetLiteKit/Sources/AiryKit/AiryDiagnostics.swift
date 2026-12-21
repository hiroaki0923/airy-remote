import EchonetLiteKit

/// 快適エアリー1台から読んだ値を、人に渡せる形にしたもの（診断情報）
///
/// ほかの家の快適エアリーで表示がおかしいときに、何が返っているかを見るために使う。
/// 個体や家が分かる値は、ここに入れる前に落とす（`disclosure(of:)`）。落とした値は、このインスタンスのどこにも残らない。
public struct AiryDiagnostics: Sendable, Equatable {
    /// EPC を、どこまで出すか
    public enum Disclosure: Sendable, Equatable {
        /// 値をそのまま出す（機器の状態や型式レベルの値）
        case whole
        /// 先頭の何バイトかだけと、全体の長さを出す
        case head(Int)
        /// 長さだけを出す（中身が分かっていないか、個体や家が分かる値）
        case lengthOnly
        /// 読まない
        case unread
    }

    /// 読んだ結果
    public enum Value: Sendable, Equatable {
        case whole([UInt8])
        case head([UInt8], length: Int)
        case lengthOnly(Int)
        /// 読まなかった（`Disclosure.unread`）
        case unread
        /// 読もうとしたが、値が返らなかった（Get_SNA か無応答）
        case missing
    }

    public struct Entry: Sendable, Equatable {
        public var epc: UInt8
        public var value: Value
    }

    /// 機器オブジェクト（`0x0130xx`）
    public var eoj: EOJ
    /// 設定のキーを何から作ったか（値そのものは持たない）
    public var keySource: AiryIdentity.KeySource
    /// ノードプロファイルの 0xD6（自ノードインスタンスリスト）。読めなければ nil
    public var instanceList: [UInt8]?
    /// 機器オブジェクトの EPC。0x9F（Get プロパティマップ）に載っていたものを、EPC の順に
    public var entries: [Entry]

    /// 機器オブジェクトの EPC を、どこまで出すか。
    ///
    /// - 製造番号（0x8D）、製造年月日（0x8E）、設置場所（0x81）、積算運転時間（0x9A）、識別番号（0x83）は読まない
    /// - 商品コード（0x8C）は、そのまま出す（2026-12-21、ユーザーの決定。家ごとの型式の違いを見るのに要る）
    /// - 0xF2 は、先頭の 5 バイト（系統の種類）だけ。その先に製造番号がある
    /// - メーカー独自の EPC（0xF0〜0xFF）のうち、中身が分かっていないものは、長さだけ
    /// - ほかの標準の EPC は、機器の状態なので、そのまま
    public static func disclosure(of epc: UInt8) -> Disclosure {
        switch epc {
        case 0x81, 0x83, 0x8D, 0x8E, 0x9A:
            return .unread
        case AiryEPC.layout:
            return .head(AiryF2.headLength)
        case AiryEPC.status, AiryEPC.channels, AiryEPC.channelOptions, AiryEPC.timerSchedulesAB, AiryEPC.timerSchedulesCD,
            AiryEPC.roomTemperatures:
            return .whole
        case 0xF0...0xFF:
            return .lengthOnly
        default:
            return .whole
        }
    }

    /// 読んだ値から作る。`listed` は 0x9F に載っていた EPC、`values` は読めた値（`Disclosure.unread` の EPC が入っていても捨てる）
    public init(identity: AiryIdentity, instanceList: [UInt8]?, listed: Set<UInt8>, values: [UInt8: [UInt8]]) {
        self.eoj = identity.eoj
        self.keySource = identity.keySource
        self.instanceList = instanceList
        self.entries = listed.sorted().map { epc in
            let value: Value
            switch (Self.disclosure(of: epc), values[epc]) {
            case (.unread, _): value = .unread
            case (_, nil): value = .missing
            case (.whole, let edt?): value = .whole(edt)
            case (.head(let count), let edt?): value = .head(Array(edt.prefix(count)), length: edt.count)
            case (.lengthOnly, let edt?): value = .lengthOnly(edt.count)
            }
            return Entry(epc: epc, value: value)
        }
    }

    /// 読むべき EPC（0x9F に載っているもののうち、読まないと決めたもの以外）
    public static func readable(_ listed: Set<UInt8>) -> [UInt8] {
        listed.sorted().filter { disclosure(of: $0) != .unread }
    }
}

import EchonetLiteKit

/// AiryKit が投げるエラー。取り消されたときは、これではなく `CancellationError` がそのまま届く
public enum AiryError: Error, Sendable, Hashable, CustomStringConvertible {
    /// 応答が無い（タイムアウト。Get は1回送り直した後）。IP の誤り、機器の電源、ローカルネットワークの許可を疑う
    case noResponse
    /// 応答はあったが、快適エアリーではない（0x8A が `00 00 88` でないか、0x9F に 0xF1 と 0xFA が無い）
    case notAnAiry
    /// 書き込みを断られた（SetC_SNA）。断られた EPC を並べる。EDT のサイズの誤りでも返る（CLAUDE.md「トランザクション」）
    case rejected(epcs: [UInt8])
    /// 書き込みは受け付けられた（Set_Res）が、読み直して確かめられなかった
    case unconfirmed(epcs: [UInt8])
    /// 書き込みは受け付けられた（Set_Res）が、読み直すと書いた値になっていなかった（少し待って読み直しても同じだった）。
    /// Set_Res は受け付けたという意味でしかなく、実行したという意味ではない（docs/airy-protocol.md §7）
    case notApplied(epcs: [UInt8])
    /// 書く前に読む値が読めなかった（Get_SNA）
    case unreadable(epc: UInt8)
    /// 読めた値の形が想定と違う（0xF0 が 2 バイトに満たない、など）
    case malformed(epc: UInt8)
    /// その系統は無い（表示しない系統も含む）
    case noSuchChannel(Int)
    /// 設定温度が範囲の外。送る前に断る
    case setpointOutOfRange(Int, ClosedRange<Int>)
    /// 書けない値（知らない値、`unknown` や `other`）を書こうとした
    case unwritableValue
    /// 送れなかった。`code` は errno（取れたとき）
    case sendFailed(code: Int32?, message: String)

    public var description: String {
        switch self {
        case .noResponse: "応答がありません"
        case .notAnAiry: "快適エアリーではありません"
        case .rejected(let epcs): "書き込みを断られました（\(Self.list(epcs))）"
        case .unconfirmed(let epcs): "書き込みは受け付けられましたが、確かめられませんでした（\(Self.list(epcs))）"
        case .notApplied(let epcs): "書き込みは受け付けられましたが、読み直すと書いた値になっていません（\(Self.list(epcs))）"
        case .unreadable(let epc): "0x\(Hex.string([epc])) を読めませんでした"
        case .malformed(let epc): "0x\(Hex.string([epc])) の値の形が想定と違います"
        case .noSuchChannel(let index): "系統 \(index) はありません"
        case .setpointOutOfRange(let value, let range): "設定温度 \(value)℃ は範囲（\(range.lowerBound)–\(range.upperBound)℃）の外です"
        case .unwritableValue: "この値は書けません"
        case .sendFailed(_, let message): "送信できませんでした（\(message)）"
        }
    }

    private static func list(_ epcs: [UInt8]) -> String {
        epcs.map { "0x" + Hex.string([$0]) }.joined(separator: " ")
    }

    /// クライアントとトランスポートのエラーを、このエラーに直す。取り消しはそのまま
    static func from(_ error: any Error) -> any Error {
        switch error {
        case let error as AiryError: error
        case is CancellationError: error
        case EchonetClientError.timeout: AiryError.noResponse
        case let error as SocketError: AiryError.sendFailed(code: error.code, message: error.description)
        default: AiryError.sendFailed(code: nil, message: "\(error)")
        }
    }
}

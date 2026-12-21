/// 0xF2 の先頭の 5 バイト（docs/airy-protocol.md §5）
///
/// 0xF2 は 53 バイトで、先頭の 5 バイトは ASCII の数字（この家では `03310`）。2〜5 文字目（`F2[1..4]`）が系統 A、B、C、D の種類で、
/// `1` がベースの系統（床下の基礎を温める系統）、`3` がふつうの系統。公式アプリ（iOS 版）は、ここが `1` の系統の運転とおすすめタイマーを薄く出す
/// （2026-12-21）。`0` は系統が無いところらしい（この家の系統 D）。
/// `1` と `3` はビットのフラグらしいが（推測）、見たのはこの 3 つの値だけなので、確かめた `1` だけをベースとして扱う。1 文字目の意味は分かっていない。
///
/// **0xF2 の `F2[40..51]` には製造番号が入っている。** そこを持たないように、この型は先頭の 5 バイトしか持たない
public struct AiryF2: Sendable, Hashable {
    /// 持つ長さ。これより先は捨てる
    public static let headLength = 5
    static let base: UInt8 = 0x31

    /// 読んだ 0xF2 の先頭（5 バイトまで）
    public let head: [UInt8]

    /// `bytes` は読んだ 0xF2。全体を渡してよい（先頭だけを残す）
    public init(_ bytes: [UInt8]) {
        head = Array(bytes.prefix(Self.headLength))
    }

    /// 系統 `channel`（0 始まり）の種類の文字（`F2[1 + channel]`）。その位置まで読めていなければ nil
    public func kind(of channel: Int) -> UInt8? {
        guard channel >= 0, 1 + channel < Self.headLength, head.count > 1 + channel else { return nil }
        return head[1 + channel]
    }

    /// 系統 `channel` がベースの系統か。読めていなければ false
    public func isBase(_ channel: Int) -> Bool {
        kind(of: channel) == Self.base
    }
}

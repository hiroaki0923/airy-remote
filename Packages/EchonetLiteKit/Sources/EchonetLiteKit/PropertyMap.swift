public enum PropertyMapError: Error, Equatable, Sendable {
    case empty
    /// 先頭のプロパティ数と EDT の長さが合わない
    case invalidLength(count: Int, length: Int)
}

/// プロパティマップ（0x9D 状変アナウンス、0x9E Set、0x9F Get）のエンコードとデコード（APPENDIX 付録1）
///
/// 先頭の 1 バイトがプロパティの数。16 未満なら EPC を列挙し、16 以上なら 16 バイトのビットマップを続ける（全体で 17 バイト）。
/// ビットマップでは `EDT[n]`（n = 1…16）のビット b（0 = LSB）が EPC `0x80 + 0x10·b + (n−1)` を表す。
public enum PropertyMap {
    public static func decode(_ edt: [UInt8]) throws(PropertyMapError) -> Set<UInt8> {
        guard let first = edt.first else { throw .empty }
        let count = Int(first)
        if count < 16 {
            guard edt.count == 1 + count else { throw .invalidLength(count: count, length: edt.count) }
            return Set(edt.dropFirst())
        }
        guard edt.count == 17 else { throw .invalidLength(count: count, length: edt.count) }
        var epcs = Set<UInt8>()
        for n in 1...16 {
            for bit in 0..<8 where edt[n] & (1 << bit) != 0 {
                epcs.insert(0x80 + 0x10 * UInt8(bit) + UInt8(n - 1))
            }
        }
        return epcs
    }

    /// 16 件以上ならビットマップ形式にする。ビットマップで表せるのは 0x80–0xFF だけ
    public static func encode(_ epcs: some Sequence<UInt8>) -> [UInt8] {
        let sorted = Set(epcs).sorted()
        precondition(sorted.count <= 0xFF, "プロパティは 255 個まで")
        guard sorted.count >= 16 else { return [UInt8(sorted.count)] + sorted }
        var edt = [UInt8](repeating: 0, count: 17)
        edt[0] = UInt8(sorted.count)
        for epc in sorted {
            precondition(epc >= 0x80, "ビットマップ形式で表せるのは 0x80–0xFF だけ")
            edt[1 + Int(epc & 0x0F)] |= 1 << ((epc >> 4) - 8)
        }
        return edt
    }
}

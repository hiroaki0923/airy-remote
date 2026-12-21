/// 16 進文字列とバイト列の変換。テストベクタ、スナップショット、ログに使う
public enum Hex {
    /// `"10 81 00 4A"` のように空白が入っていてもよい。桁が奇数か、16 進以外の文字があれば nil
    public static func bytes(_ string: some StringProtocol) -> [UInt8]? {
        let digits = String(string.filter { !$0.isWhitespace })
        guard digits.count % 2 == 0, digits.allSatisfy(\.isHexDigit) else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(digits.count / 2)
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }

    /// 大文字の 16 進。`separator` を指定するとバイトごとに区切る
    public static func string(_ bytes: some Sequence<UInt8>, separator: String = "") -> String {
        bytes.map { byte in
            String(symbols[Int(byte >> 4)]) + String(symbols[Int(byte & 0x0F)])
        }.joined(separator: separator)
    }

    private static let symbols = Array("0123456789ABCDEF")
}

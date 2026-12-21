/// プロパティ1つ分（EPC と EDT）。Get の要求や Set_Res では EDT が空（PDC 0）
public struct Property: Hashable, Sendable, CustomStringConvertible {
    public var epc: UInt8
    public var edt: [UInt8]

    public init(epc: UInt8, edt: [UInt8] = []) {
        self.epc = epc
        self.edt = edt
    }

    public var description: String {
        let epc = Hex.string([epc])
        return edt.isEmpty ? epc : "\(epc)=\(Hex.string(edt))"
    }
}

public enum FrameDecodingError: Error, Equatable, Sendable {
    /// ヘッダ（12 バイト）に届かない
    case tooShort(length: Int)
    /// 電文形式1（EHD 0x10 0x81）ではない
    case unsupportedHeader(ehd1: UInt8, ehd2: UInt8)
    /// OPC の数だけプロパティが続いていない
    case truncated
    /// OPC の分を読み終えたのに、バイトが残っている
    case trailingBytes(count: Int)
}

/// ECHONET Lite の電文形式1（規格書 第2部 §3.2）
///
/// `EHD1 0x10`、`EHD2 0x81`、TID、SEOJ、DEOJ、ESV、OPC のあとに、EPC PDC EDT が OPC 回続く。
/// SetGet 系（0x6E、0x7E、0x5E）は、Set 側の OPC と並びのあとに、Get 側の OPC と並びが続く。
public struct Frame: Hashable, Sendable, CustomStringConvertible {
    public static let headerLength = 12

    public var tid: UInt16
    public var seoj: EOJ
    public var deoj: EOJ
    public var esv: ESV
    /// プロパティの並び。SetGet 系では Set 側
    public var properties: [Property]
    /// SetGet 系の Get 側。ほかの ESV では空
    public var getProperties: [Property]

    public init(
        tid: UInt16, seoj: EOJ, deoj: EOJ, esv: ESV,
        properties: [Property], getProperties: [Property] = []
    ) {
        self.tid = tid
        self.seoj = seoj
        self.deoj = deoj
        self.esv = esv
        self.properties = properties
        self.getProperties = getProperties
    }

    public init(decoding bytes: some Collection<UInt8>) throws(FrameDecodingError) {
        let bytes = Array(bytes)
        guard bytes.count >= Self.headerLength else { throw .tooShort(length: bytes.count) }
        guard bytes[0] == 0x10, bytes[1] == 0x81 else {
            throw .unsupportedHeader(ehd1: bytes[0], ehd2: bytes[1])
        }
        tid = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        seoj = EOJ(bytes[4], bytes[5], bytes[6])
        deoj = EOJ(bytes[7], bytes[8], bytes[9])
        esv = ESV(bytes[10])

        var index = 11
        properties = try Self.readProperties(bytes, at: &index)
        getProperties = esv.hasTwoPropertyLists ? try Self.readProperties(bytes, at: &index) : []
        guard index == bytes.count else { throw .trailingBytes(count: bytes.count - index) }
    }

    public func encoded() -> [UInt8] {
        var bytes: [UInt8] = [0x10, 0x81, UInt8(tid >> 8), UInt8(tid & 0xFF)]
        bytes += seoj.bytes
        bytes += deoj.bytes
        bytes.append(esv.rawValue)
        Self.append(properties, to: &bytes)
        if esv.hasTwoPropertyLists {
            Self.append(getProperties, to: &bytes)
        }
        return bytes
    }

    public var description: String {
        var text = "\(esv) TID=\(Hex.string([UInt8(tid >> 8), UInt8(tid & 0xFF)])) \(seoj)→\(deoj)"
        text += " [" + properties.map(\.description).joined(separator: " ") + "]"
        if esv.hasTwoPropertyLists {
            text += " get[" + getProperties.map(\.description).joined(separator: " ") + "]"
        }
        return text
    }

    private static func readProperties(_ bytes: [UInt8], at index: inout Int) throws(FrameDecodingError) -> [Property] {
        guard index < bytes.count else { throw .truncated }
        let count = Int(bytes[index])
        index += 1
        var properties: [Property] = []
        properties.reserveCapacity(count)
        for _ in 0..<count {
            guard index + 2 <= bytes.count else { throw .truncated }
            let epc = bytes[index]
            let pdc = Int(bytes[index + 1])
            index += 2
            guard index + pdc <= bytes.count else { throw .truncated }
            properties.append(Property(epc: epc, edt: Array(bytes[index..<index + pdc])))
            index += pdc
        }
        return properties
    }

    private static func append(_ properties: [Property], to bytes: inout [UInt8]) {
        precondition(properties.count <= 0xFF, "OPC は 255 まで")
        bytes.append(UInt8(properties.count))
        for property in properties {
            precondition(property.edt.count <= 0xFF, "PDC は 255 まで")
            bytes.append(property.epc)
            bytes.append(UInt8(property.edt.count))
            bytes += property.edt
        }
    }
}

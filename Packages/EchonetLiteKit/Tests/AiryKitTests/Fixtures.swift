import AiryKit
import EchonetLiteKit
import FakeAiryCore

/// テストベクタ。実機の値は docs/airy-protocol.md から写した。推測で作った値には、そう書いてある
enum Vectors {
    /// 公式アプリが 2023 年に送った「系統 B を OFF」の SetC（§3 テストベクタ (1)）
    static let officialOffFrame = Hex.bytes("""
        10 81 00 4A  05 FF 01  01 30 01  61  01  F1 1C
        30 1C 41 30 00 00 30   30 1C 41 30 00 00 30   30 1B 41 30 00 00 30   00 00 00 00 00 00 00
        """)!
    /// 同じく「系統 B を ON」。違いは TID と EDT[7] だけ
    static let officialOnFrame = Hex.bytes("""
        10 81 00 4B  05 FF 01  01 30 01  61  01  F1 1C
        30 1C 41 30 00 00 30   31 1C 41 30 00 00 30   30 1B 41 30 00 00 30   00 00 00 00 00 00 00
        """)!
    static let officialOff = Array(officialOffFrame.suffix(28))
    static let officialOn = Array(officialOnFrame.suffix(28))

    /// 2025 年に機器から受け取った 0xF1（§3 テストベクタ (2)）
    static let received2025 = Hex.bytes("301B4130000030 311B4130000031 30174130000030 00000000000000")!
    /// 同じく keep。グループ 1 の運転状態 EDT[7] が 0x32 で、タイマーのバイト EDT[13] は 0x31
    static let keep2025 = Hex.bytes("301B4130000030 321B4130000031 30174130000030 00000000000000")!

    /// 2025 年に受け取った 0xFA（§4）
    static let roomTemperatures2025 = Hex.bytes("1C1C17FF351D06")!
}

enum Fixture {
    static let airyHost = FakeAiryTransport.defaultDeviceHost
    static let identity = AiryIdentity(host: airyHost, eoj: .homeAirConditioner(), settingsKey: "test")

    /// 既定値（`Snapshot.sanitized`）の一部を差し替えた偽のエアリー
    static func fake(_ overrides: [String: String] = [:], options: FakeAiryOptions = .init()) throws -> FakeAiry {
        var snapshot = Snapshot.sanitized
        for (epc, edt) in overrides {
            snapshot.deviceObject[epc] = edt
        }
        return try FakeAiry(snapshot: snapshot, options: options)
    }

    /// テストでは待ち時間を短くする
    static func client(_ transport: any EchonetTransport, timeout: Duration = .milliseconds(200)) -> EchonetClient {
        EchonetClient(transport: transport, configuration: .init(timeout: timeout, minimumInterval: .zero))
    }

    static func connection(
        _ transport: any EchonetTransport, options: AiryConnection.Options = .init()
    ) -> AiryConnection {
        AiryConnection(identity: identity, client: client(transport), options: options)
    }
}

/// `FakeAiryTransport` の前に置き、送るものを落としたり、代わりに答えたりする
final class InterceptingTransport: EchonetTransport {
    enum Action: Sendable {
        /// そのまま偽のエアリーに届ける
        case pass
        /// 届けない（無応答）
        case drop
        /// 偽のエアリーには届けず、この ESV とプロパティで答える
        case reply(ESV, [Property])
    }

    let inner: FakeAiryTransport
    private let decide: @Sendable (Frame, Int) -> Action
    private let log = Attempts()

    /// `decide` は、送ろうとしたフレームと、それが何件目（0 始まり）かを受け取る
    init(_ inner: FakeAiryTransport, decide: @escaping @Sendable (Frame, Int) -> Action) {
        self.inner = inner
        self.decide = decide
    }

    var datagrams: AsyncStream<Datagram> { inner.datagrams }

    /// 送ろうとしたフレーム（落としたものも含む）
    var attempts: [Frame] {
        get async { await log.frames }
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        let frame = try Frame(decoding: bytes)
        let index = await log.append(frame)
        switch decide(frame, index) {
        case .pass:
            try await inner.send(bytes, to: endpoint)
        case .drop:
            break
        case .reply(let esv, let properties):
            let reply = Frame(tid: frame.tid, seoj: frame.deoj, deoj: frame.seoj, esv: esv, properties: properties)
            inner.deliver(Datagram(
                bytes: reply.encoded(), source: IPv4Endpoint(host: endpoint.host, port: IPv4Endpoint.echonetPort),
                destination: inner.local.host
            ))
        }
    }

    private actor Attempts {
        var frames: [Frame] = []

        func append(_ frame: Frame) -> Int {
            frames.append(frame)
            return frames.count - 1
        }
    }
}

/// 2つのバイト列で違うところの番号
func differences(_ a: [UInt8], _ b: [UInt8]) -> [Int] {
    zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
}

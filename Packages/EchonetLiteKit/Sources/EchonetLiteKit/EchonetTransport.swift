/// ECHONET Lite のデータグラムを送り、受け取る口。`EchonetClient` はこれを通してだけ通信する
///
/// 本物は `UDPTransport`（UDP ソケット）。テストとアプリのデモでは、ソケットを使わない偽物（FakeAiryCore の `FakeAiryTransport`）を差し込む。
public protocol EchonetTransport: Sendable {
    /// 受け取ったデータグラムすべて。回す側は1つにする（`AsyncStream` を複数で回すと、要素を分け合ってしまう）
    var datagrams: AsyncStream<Datagram> { get }

    /// `endpoint` へ送る。送れなければ投げる（iOS でローカルネットワークの許可が無いときなど）
    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws
}

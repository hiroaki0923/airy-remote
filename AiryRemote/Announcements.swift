import EchonetLiteKit
import OSLog

/// 機器の状変アナウンス（INF）を、マルチキャストで受ける（試しているもの。`DefaultsKey.listensForAnnouncements` が ON のときだけ）
///
/// エアリーは、壁のリモコンで系統の設定が変わるたびに、0xF1 の INF を 224.0.23.0 宛てに送る（2026-12-15 に確認。`docs/airy-protocol.md` §7）。
/// 受け取れば、次の定期の読み出し（30 秒ごと）を待たずに画面に出せる。届いた INF を取り込むのは `AppModel.take`。
/// iPhone の実機で join するには multicast entitlement が要るので、承認されるまではシミュレータでだけ使う（CLAUDE.md「iOS の制約」）
enum Announcements {
    static let log = Logger(subsystem: "jp.hiroaki.airyremote", category: "announcements")

    /// join するインターフェース。家の LAN でありうるもの（`IPv4Interface.isLAN`）すべてで、携帯と VPN は入れない。
    /// `en0` などの名前は決め打ちしない。同じアドレスが2回出てきても、join は1回にする
    static func joined(_ interfaces: [IPv4Interface]) -> [IPv4Interface] {
        var seen = Set<IPv4Host>()
        return interfaces.filter { $0.isLAN && seen.insert($0.address).inserted }
    }

    /// `transport` を、LAN のインターフェースごとに 224.0.23.0 に join させる
    ///
    /// join できたインターフェースの数を返す。join できなくても投げない。
    /// ユニキャストの読み書きはそのまま続け、壁のリモコンでの変更は定期の読み出しで拾う
    @discardableResult
    static func join(_ transport: UDPTransport, on interfaces: [IPv4Interface]) -> Int {
        var count = 0
        for interface in joined(interfaces) {
            do {
                try transport.joinMulticastGroup(interface: interface.address)
                count += 1
                log.info("joined 224.0.23.0 on \(interface.name, privacy: .public)")
            } catch {
                log.error("could not join 224.0.23.0 on \(interface.name, privacy: .public): \(error.description, privacy: .public)")
            }
        }
        return count
    }

    /// マルチキャストで届いた INF を取り込んだことを残す（EPC だけ。値は残さない）
    static func noteTaken(_ incoming: IncomingFrame) {
        guard incoming.destination?.isMulticast == true else { return }
        let epcs = incoming.frame.properties.map { String($0.epc, radix: 16, uppercase: true) }.joined(separator: " ")
        log.info("took INF \(epcs, privacy: .public) from multicast")
    }
}

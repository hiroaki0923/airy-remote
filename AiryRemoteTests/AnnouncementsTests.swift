import EchonetLiteKit
import Testing
@testable import AiryRemote

/// 状変アナウンス（INF）をマルチキャストで受けるときに、どのインターフェースで join するか。ソケットは作らない
struct AnnouncementsTests {
    private let mask = IPv4Host("255.255.255.0")!

    /// 家の LAN でありうるインターフェース（Wi-Fi と有線）でだけ join する。携帯、VPN、ループバック、止まっているものでは join しない
    @Test func joinsOnlyOnLANInterfaces() {
        let wifi = IPv4Interface(name: "en0", address: IPv4Host("192.0.2.10")!, netmask: mask, broadcast: IPv4Host("192.0.2.255")!)
        let wired = IPv4Interface(name: "en7", address: IPv4Host("198.51.100.10")!, netmask: mask, broadcast: IPv4Host("198.51.100.255")!)
        let interfaces = [
            IPv4Interface(name: "lo0", address: IPv4Host("127.0.0.1")!, netmask: IPv4Host("255.0.0.0")!, broadcast: nil, isLoopback: true),
            wifi,
            IPv4Interface(name: "pdp_ip0", address: IPv4Host("203.0.113.7")!, netmask: IPv4Host("255.255.255.255")!,
                          broadcast: nil, isPointToPoint: true),
            IPv4Interface(name: "utun4", address: IPv4Host("100.64.0.2")!, netmask: IPv4Host("255.192.0.0")!,
                          broadcast: nil, isPointToPoint: true),
            wired,
            IPv4Interface(name: "en8", address: IPv4Host("203.0.113.20")!, netmask: mask, broadcast: IPv4Host("203.0.113.255")!, isUp: false),
        ]
        #expect(Announcements.joined(interfaces) == [wifi, wired])
    }

    /// 同じアドレスが2回出てきても、join は1回にする（2回目の join は EADDRINUSE になる）
    @Test func joinsOnceForAnAddress() {
        let wifi = IPv4Interface(name: "en0", address: IPv4Host("192.0.2.10")!, netmask: mask, broadcast: IPv4Host("192.0.2.255")!)
        #expect(Announcements.joined([wifi, wifi]) == [wifi])
    }

    @Test func joinsNowhereWithoutALAN() {
        #expect(Announcements.joined([]).isEmpty)
    }
}

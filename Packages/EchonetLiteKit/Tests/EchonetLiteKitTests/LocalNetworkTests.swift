import EchonetLiteKit
import Testing

/// 聞いて回る相手の決め方（`LocalNetwork`）。アドレスはどれも文書用の範囲（192.0.2.0/24、198.51.100.0/24、203.0.113.0/24）か、プライベートの範囲
struct LocalNetworkTests {
    static func host(_ dotted: String) -> IPv4Host { IPv4Host(dotted)! }

    static func wifi(
        _ address: String, _ netmask: String, name: String = "en0", broadcast: String? = nil
    ) -> IPv4Interface {
        let address = host(address)
        let mask = host(netmask)
        let computed = IPv4Host(numericValue: address.numericValue | ~mask.numericValue)
        return IPv4Interface(name: name, address: address, netmask: mask, broadcast: broadcast.map(host) ?? computed)
    }

    @Test func aSlash24IsAskedWholeButForTheEndsAndThisDevice() {
        let sweep = LocalNetwork.sweep([Self.wifi("192.0.2.85", "255.255.255.0")])
        #expect(sweep.subnets.map(\.description) == ["192.0.2.0/24"])
        #expect(sweep.hosts.count == 253)
        #expect(sweep.hosts.first == Self.host("192.0.2.1"))
        #expect(sweep.hosts.last == Self.host("192.0.2.254"))
        #expect(!sweep.hosts.contains(Self.host("192.0.2.85")))
        #expect(!sweep.hosts.contains(Self.host("192.0.2.0")))
        #expect(!sweep.hosts.contains(Self.host("192.0.2.255")))
        #expect(sweep.hosts == sweep.hosts.sorted())
    }

    /// /16 を全部聞くと 6 万件を超える。この端末のまわりの /24 だけにする。
    /// /24 の端（.0 と .255）は /16 の中では普通のホストなので聞き、本当のネットワークアドレスとブロードキャストアドレスだけを落とす
    @Test func aWiderSubnetIsNarrowedToTheSlash24AroundThisDevice() {
        let sweep = LocalNetwork.sweep([Self.wifi("10.1.2.3", "255.255.0.0")])
        #expect(sweep.subnets.map(\.description) == ["10.1.2.0/24"])
        #expect(sweep.hosts.count == 255)
        #expect(sweep.hosts.first == Self.host("10.1.2.0"))
        #expect(sweep.hosts.last == Self.host("10.1.2.255"))
        #expect(!sweep.hosts.contains(Self.host("10.1.2.3")))
        #expect(!sweep.hosts.contains(Self.host("10.1.1.254")))
        #expect(!sweep.hosts.contains(Self.host("10.1.3.1")))

        let low = LocalNetwork.sweep([Self.wifi("10.0.0.5", "255.0.0.0")])
        #expect(low.hosts.count == 254)
        #expect(!low.hosts.contains(Self.host("10.0.0.0")), "the /8's own network address")
        #expect(low.hosts.contains(Self.host("10.0.0.255")))
        let high = LocalNetwork.sweep([Self.wifi("10.255.255.7", "255.0.0.0")])
        #expect(!high.hosts.contains(Self.host("10.255.255.255")), "the /8's own broadcast address")
        #expect(high.hosts.contains(Self.host("10.255.255.0")))
    }

    @Test func aNarrowerSubnetIsAskedAsItIs() {
        let half = LocalNetwork.sweep([Self.wifi("192.0.2.130", "255.255.255.128")])
        #expect(half.subnets.map(\.description) == ["192.0.2.128/25"])
        #expect(half.hosts.count == 125)
        #expect(half.hosts.first == Self.host("192.0.2.129"))
        #expect(half.hosts.last == Self.host("192.0.2.254"))

        let tiny = LocalNetwork.sweep([Self.wifi("192.0.2.5", "255.255.255.252")])
        #expect(tiny.subnets.map(\.description) == ["192.0.2.4/30"])
        #expect(tiny.hosts == [Self.host("192.0.2.6")])
    }

    /// /31 と /32 には、聞く相手がいないものとする（BD Bridge と同じ）
    @Test func aSlash31OrSlash32HasNobodyToAsk() {
        let pair = LocalNetwork.sweep([Self.wifi("192.0.2.84", "255.255.255.254")])
        #expect(pair.isEmpty)
        #expect(pair.subnets.isEmpty)
        let alone = LocalNetwork.sweep([Self.wifi("192.0.2.85", "255.255.255.255")])
        #expect(alone.isEmpty)
    }

    /// Mac の Wi-Fi と有線が同じサブネットにいても、同じアドレスには1回だけ聞き、どちらの自分にも聞かない。
    /// 別のサブネットは、インターフェースの順に後ろへ足す
    @Test func severalInterfacesAreAskedOnceEach() {
        let sweep = LocalNetwork.sweep([
            Self.wifi("192.0.2.85", "255.255.255.0", name: "en0"),
            Self.wifi("192.0.2.86", "255.255.255.0", name: "en1"),
            Self.wifi("198.51.100.1", "255.255.255.0", name: "bridge100"),
        ])
        #expect(sweep.subnets.map(\.description) == ["192.0.2.0/24", "198.51.100.0/24"])
        #expect(sweep.hosts.count == 252 + 253)
        #expect(Set(sweep.hosts).count == sweep.hosts.count)
        #expect(!sweep.hosts.contains(Self.host("192.0.2.85")))
        #expect(!sweep.hosts.contains(Self.host("192.0.2.86")))
        #expect(sweep.hosts.first == Self.host("192.0.2.1"))
        #expect(sweep.hosts.last == Self.host("198.51.100.254"))
    }

    /// 携帯と VPN の範囲は、そのトンネル自身のもので、家の LAN ではない
    @Test func onlyWiFiAndEthernetAreAsked() {
        let wifi = Self.wifi("192.0.2.85", "255.255.255.0")
        let others = [
            IPv4Interface(name: "lo0", address: Self.host("127.0.0.1"), netmask: Self.host("255.0.0.0"), broadcast: nil, isLoopback: true),
            IPv4Interface(name: "pdp_ip0", address: Self.host("198.51.100.7"), netmask: Self.host("255.255.255.255"),
                          broadcast: nil, isPointToPoint: true),
            IPv4Interface(name: "utun4", address: Self.host("203.0.113.9"), netmask: Self.host("255.255.255.0"),
                          broadcast: nil, isPointToPoint: true),
            // フラグが何であっても、トンネルは名前でも除く
            Self.wifi("203.0.113.10", "255.255.255.0", name: "utun5"),
            Self.wifi("203.0.113.11", "255.255.255.0", name: "ipsec0"),
            // 止まっているもの、マスクの取れないもの、リンクローカル
            IPv4Interface(name: "en2", address: Self.host("198.51.100.20"), netmask: Self.host("255.255.255.0"),
                          broadcast: Self.host("198.51.100.255"), isUp: false),
            IPv4Interface(name: "en3", address: Self.host("198.51.100.30"), netmask: nil, broadcast: Self.host("198.51.100.255")),
            Self.wifi("169.254.10.20", "255.255.0.0", name: "bridge0"),
        ]
        #expect(wifi.isLAN)
        for other in others where other.name != "en3" {
            #expect(!other.isLAN, "\(other.name)")
        }
        let sweep = LocalNetwork.sweep([wifi] + others)
        #expect(sweep == LocalNetwork.sweep([wifi]))
        #expect(LocalNetwork.sweep(others).isEmpty)
    }

    /// DHCP はそのサブネットの中で配り直すので、探し直すのはそこだけ。ほかのネットワークにいるなら、よその LAN を聞いて回らない
    @Test func aMovedDeviceIsLookedForOnlyOnTheSubnetItWasOn() {
        let wifi = Self.wifi("192.0.2.85", "255.255.255.0")
        let home = LocalNetwork.sweep(near: Self.host("192.0.2.63"), on: [wifi])
        #expect(home == LocalNetwork.sweep([wifi]))
        #expect(home.hosts.contains(Self.host("192.0.2.63")), "it may be back where it was")

        #expect(LocalNetwork.sweep(near: Self.host("198.51.100.63"), on: [wifi]).isEmpty)
        #expect(LocalNetwork.sweep(near: Self.host("192.0.2.63"), on: []).isEmpty)
        let vpn = IPv4Interface(name: "utun4", address: Self.host("192.0.2.200"), netmask: Self.host("255.255.255.0"),
                                broadcast: nil, isPointToPoint: true)
        #expect(LocalNetwork.sweep(near: Self.host("192.0.2.63"), on: [vpn]).isEmpty, "a tunnel into that range is not the LAN")

        // 広いサブネットでは、前のアドレスがこの端末のまわりの /24 の外でも、同じ LAN なのでまわりの /24 を聞く
        let wide = Self.wifi("10.1.2.3", "255.255.0.0")
        let far = LocalNetwork.sweep(near: Self.host("10.1.9.9"), on: [wide])
        #expect(far.subnets.map(\.description) == ["10.1.2.0/24"])
        #expect(!far.hosts.contains(Self.host("10.1.9.9")))
        #expect(LocalNetwork.sweep(near: Self.host("10.2.0.1"), on: [wide]).isEmpty)
    }

    /// 携帯のアドレスは家の Wi-Fi にいても変わり、VPN はつなぎ直すたびに変わる。どちらも聞いて回る相手を変えないので、ネットワークが変わったと数えない
    @Test func theSignatureIgnoresCellularAndVPN() {
        let wifi = Self.wifi("192.0.2.85", "255.255.255.0")
        let cellular = IPv4Interface(name: "pdp_ip0", address: Self.host("198.51.100.7"), netmask: Self.host("255.255.255.255"),
                                     broadcast: nil, isPointToPoint: true)
        var moved = cellular
        moved.address = Self.host("198.51.100.99")
        let vpn = IPv4Interface(name: "utun4", address: Self.host("203.0.113.9"), netmask: Self.host("255.255.255.0"),
                                broadcast: nil, isPointToPoint: true)
        var otherWiFi = wifi
        otherWiFi.address = Self.host("192.0.2.86")

        #expect(LocalNetwork.signature(of: [wifi, cellular]) == LocalNetwork.signature(of: [cellular, wifi]))
        #expect(LocalNetwork.signature(of: [wifi, cellular]) == LocalNetwork.signature(of: [wifi, moved]))
        #expect(LocalNetwork.signature(of: [wifi, cellular]) != LocalNetwork.signature(of: [cellular]), "leaving the Wi-Fi")
        #expect(LocalNetwork.signature(of: [wifi]) != LocalNetwork.signature(of: [otherWiFi]), "another address")
        #expect(LocalNetwork.signature(of: [wifi, cellular]) == LocalNetwork.signature(of: [wifi, cellular, vpn]), "a VPN coming up")
        var reconnected = vpn
        reconnected.address = Self.host("203.0.113.77")
        #expect(LocalNetwork.signature(of: [wifi, vpn]) == LocalNetwork.signature(of: [wifi, reconnected]), "a VPN reconnecting")
        var otherMask = wifi
        otherMask.netmask = Self.host("255.255.254.0")
        #expect(LocalNetwork.signature(of: [wifi]) != LocalNetwork.signature(of: [otherMask]), "another netmask")
    }

    /// 許可を確かめる接続の相手: サブネットの最初のアドレス（ふつうはルーター）、それがこの端末なら2番目
    @Test func theNeighbourIsTheFirstAddressThatIsNotThisDevice() {
        #expect(LocalNetwork.neighbour(on: Self.wifi("192.0.2.85", "255.255.255.0")) == Self.host("192.0.2.1"))
        #expect(LocalNetwork.neighbour(on: Self.wifi("192.0.2.1", "255.255.255.0")) == Self.host("192.0.2.2"))
        #expect(LocalNetwork.neighbour(on: Self.wifi("10.1.2.3", "255.255.0.0")) == Self.host("10.1.0.1"))
        #expect(LocalNetwork.neighbour(on: Self.wifi("192.0.2.5", "255.255.255.252")) == Self.host("192.0.2.6"))
        #expect(LocalNetwork.neighbour(on: Self.wifi("192.0.2.84", "255.255.255.254")) == nil)
        let vpn = IPv4Interface(name: "utun4", address: Self.host("203.0.113.9"), netmask: Self.host("255.255.255.0"),
                                broadcast: nil, isPointToPoint: true)
        #expect(LocalNetwork.neighbour(on: vpn) == nil)
    }

    @Test func subnetsAreWorkedOutFromTheMask() {
        #expect(IPv4Subnet.prefixLength(of: Self.host("255.255.255.0")) == 24)
        #expect(IPv4Subnet.prefixLength(of: Self.host("255.255.254.0")) == 23)
        #expect(IPv4Subnet.prefixLength(of: Self.host("255.255.255.255")) == 32)
        #expect(IPv4Subnet.prefixLength(of: Self.host("0.0.0.0")) == 0)
        #expect(IPv4Subnet.prefixLength(of: Self.host("255.0.255.0")) == nil, "not contiguous")

        let subnet = IPv4Subnet(containing: Self.host("192.0.2.85"), prefixLength: 26)
        #expect(subnet.description == "192.0.2.64/26")
        #expect(subnet.netmask == Self.host("255.255.255.192"))
        #expect(subnet.broadcast == Self.host("192.0.2.127"))
        #expect(subnet.contains(Self.host("192.0.2.64")))
        #expect(!subnet.contains(Self.host("192.0.2.128")))
        #expect(IPv4Subnet(containing: Self.host("192.0.2.85"), prefixLength: 0).description == "0.0.0.0/0")
    }

    @Test func addressesHaveANumericValueAndOrder() {
        #expect(Self.host("192.0.2.1").numericValue == 0xC000_0201)
        #expect(IPv4Host(numericValue: 0xC000_0201) == Self.host("192.0.2.1"))
        #expect(Self.host("192.0.2.9") < Self.host("192.0.2.10"))
        #expect([Self.host("192.0.2.10"), Self.host("192.0.2.9")].sorted().map(\.description) == ["192.0.2.9", "192.0.2.10"])
    }

    /// このマシンのインターフェースから、アドレスとマスクが読める（ループバックは 127.0.0.1/8）
    @Test func thisMachineReportsItsOwnInterfaces() throws {
        let interfaces = NetworkInterface.ipv4Interfaces()
        let loopback = try #require(interfaces.first { $0.address == Self.host("127.0.0.1") })
        #expect(loopback.isLoopback)
        #expect(loopback.isUp)
        #expect(loopback.netmask == Self.host("255.0.0.0"))
        #expect(!loopback.isLAN)
        for interface in LocalNetwork.lanInterfaces() {
            #expect(interface.netmask != nil, "\(interface.name)")
            #expect(interface.broadcast != nil, "\(interface.name)")
        }
    }
}
